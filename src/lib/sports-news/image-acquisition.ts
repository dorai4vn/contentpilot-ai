import "server-only";

import { createHash } from "node:crypto";
import { lookup } from "node:dns/promises";
import { isIP } from "node:net";
import he from "he";
import sharp from "sharp";

import type { SportsNewsItem } from "./feeds";
import { createImageBudget, type ImageBudget } from "./image-budget";
import { IMAGE_POLICY_VERSION, provenanceRejection } from "./image-policy";
import { isPrivateAddress as strictPrivateAddress } from "./source-url";
import { squareSportsPhoto } from "./square-photo";

/**
 * IPL image acquisition (Image Pipeline Lite). Order, stopping at the first accepted candidate:
 *   1. RSS media/enclosure image  — bytes are validated BEFORE the article HTML is fetched (no page request on success);
 *   2. the original article's og:image;
 *   3. the article's representative (lead) image.
 * Only the article's own allowlisted hosts are contacted: no search provider, no Wikimedia, no third-party discovery.
 * Every accepted image passed only DETERMINISTIC checks (host/HTTPS/redirect/SSRF, bytes/MIME/signature/dimensions,
 * logo/ad/placeholder rejects, title-vs-URL entity/age conflicts, full Sharp decode + 1080 crop). That is NOT AI visual
 * validation and NOT a copyright/permission check. Any failure => null (fail closed => pending review, no auto delivery).
 */

export type ImageMethod = "rss_media" | "og_image" | "lead_image";

export type ImageCandidate = { url: string; method: ImageMethod; hint?: string };

export type AcquiredImage = {
  image: string; // base64
  metadata: {
    source: string; // image URL
    articleUrl: string;
    method: ImageMethod;
    title: string;
    width: number;
    height: number;
    bytes: number;
    format: "jpeg" | "png" | "webp";
    exactMatch: false;
    /** Truthful label: deterministic source/technical checks only. There is no model score or visual QC for this policy. */
    verification: "deterministic_checks";
    policyVersion: typeof IMAGE_POLICY_VERSION;
    /** sha256 (hex) of the exact bytes returned in `image`; the database recomputes and must match before attesting. */
    sha256: string;
  };
};

/**
 * Structured, bounded diagnostic reasons. Every dropped candidate / empty discovery emits one of these so an empty
 * outcome list is never silent. Never contains bytes, headers or messages.
 */
export type AcquisitionReason =
  | "article_host_not_allowed" | "page_fetch_failed" | "page_not_html" | "no_candidates_discovered"
  | "prefilter_rejected_term" | "icon_or_vector_candidate" | "host_not_allowed" | "unsafe_url" | "fetch_failed" | "http_not_ok" | "not_image_type"
  | "too_small_bytes" | "bad_signature" | "bad_dimensions" | "extreme_aspect" | "placeholder_image" | "candidate_budget_exhausted"
  | "age_group_conflict" | "entity_conflict" | "crop_failed" | "download_or_technical_invalid";

export type ImageQcOutcome = {
  url: string; method: string; decision: "reject" | "accept"; reason: AcquisitionReason | "accepted";
};

export type AcquisitionDeps = {
  fetchImpl?: typeof fetch;
  resolveHost?: (hostname: string) => Promise<string[]>;
  allowedHosts?: readonly string[];
  /** Shared per-article candidate budget. */
  budget?: ImageBudget;
  /** Receives every non-pass candidate outcome (structured log; never contains image bytes). */
  onOutcome?: (outcome: ImageQcOutcome) => void;
};

const MAX_BYTES = 5_000_000;
const MIN_BYTES = 1000;
const MIN_SIDE = 400;
const MIN_STDEV = 2;
const MAX_SIDE = 8000;
const MAX_REDIRECTS = 3;
const MAX_HTML = 1_000_000;
const MAX_ASPECT = 3;
const TIMEOUT_MS = 8000;

/** Built-in public football news sites (article page host -> accepted image/CDN hosts). */
const DEFAULT_SOURCES: Record<string, string[]> = {
  "thanhnien.vn": ["images2.thanhnien.vn"],
  "tuoitre.vn": ["cdn.tuoitre.vn"],
  "bongda24h.vn": ["bongda24h.vn", "static.bongda24h.vn"],
  "bongda.com.vn": ["bongda.com.vn", "media.bongda.com.vn"],
  "thethao247.vn": ["thethao247.vn", "cdn.thethao247.vn"],
};

/**
 * Extra allowed public hosts (official club/league sites, public fanpage CDNs reachable without login) come from
 * SPORTS_IMAGE_ALLOWED_HOSTS, comma separated, e.g. "arsenal.com,premierleague.com". Each entry allows that host and
 * its subdomains for BOTH article pages and images. Never put private/login-only hosts here.
 */
export function configuredImageHosts(env: string | undefined = process.env.SPORTS_IMAGE_ALLOWED_HOSTS): string[] {
  return (env ?? "").split(",").map((host) => host.trim().toLowerCase())
    .filter((host) => /^(?:[a-z0-9-]+\.)+[a-z]{2,}$/.test(host));
}

/**
 * Image CDNs of well-known publishers that serve article photos from a different registrable domain than the site
 * (e.g. VnExpress -> *.vnecdn.net). Used only for owner-added custom sources of that publisher.
 */
const PUBLISHER_CDNS: Record<string, readonly string[]> = {
  "vnexpress.net": ["vnecdn.net"],
  "soha.vn": ["sohacdn.com"],
  "dantri.com.vn": ["dantricdn.com"],
  "vietnamnet.vn": ["vnncdn.net"],
  "znews.vn": ["znews-photo.zingcdn.me"],
  "24h.com.vn": ["24hstatic.com"],
};

/**
 * CP02.1: an owner/admin-added RSS source is a site the owner chose to scan, so its articles (and their images) must be
 * reachable by the image step exactly like a built-in site: the source host (without "www.") and its subdomains, plus the
 * publisher's known image CDN. All other IPL checks (HTTPS, SSRF/public IP, size, MIME, signature, dimensions) still apply.
 */
export function customSourceImageHosts(sources: readonly { url: string; custom?: true }[]): string[] {
  const hosts = new Set<string>();
  for (const source of sources) {
    if (!source.custom) continue;
    let host: string;
    try { host = new URL(source.url).hostname.toLowerCase(); } catch { continue; }
    host = host.replace(/^www\./, "");
    if (!/^(?:[a-z0-9-]+\.)+[a-z]{2,}$/.test(host)) continue;
    hosts.add(host);
    const publisher = Object.keys(PUBLISHER_CDNS).find((site) => hostMatches(host, site));
    if (publisher) for (const cdn of PUBLISHER_CDNS[publisher]) hosts.add(cdn);
  }
  return [...hosts];
}

function hostMatches(hostname: string, host: string) {
  return hostname === host || hostname.endsWith(`.${host}`);
}

function allowedImageHost(articleHost: string, imageHost: string, extra: readonly string[]) {
  const builtin = Object.keys(DEFAULT_SOURCES).find((host) => hostMatches(articleHost, host));
  // Same-publisher CDN subdomains (e.g. media.bongda.com.vn, img.thethao247.vn) are public article assets of that site.
  if (builtin && (DEFAULT_SOURCES[builtin].includes(imageHost) || hostMatches(imageHost, builtin))) return true;
  return extra.some((host) => hostMatches(imageHost, host));
}

function allowedArticleHost(hostname: string, extra: readonly string[]) {
  return Object.keys(DEFAULT_SOURCES).some((host) => hostMatches(hostname, host)) ||
    extra.some((host) => hostMatches(hostname, host));
}

/** Union of the original check and the stricter CP02.1 check (hex-mapped v4, NAT64, 6to4, Teredo, documentation, multicast...). */
export function isPrivateAddress(address: string): boolean {
  return legacyPrivateAddress(address) || strictPrivateAddress(address);
}

function legacyPrivateAddress(address: string): boolean {
  const lower = address.toLowerCase();
  if (isIP(lower) === 6) {
    if (lower === "::1" || lower === "::" || /^f[cd]/.test(lower) || /^fe[89ab]/.test(lower)) return true;
    const mapped = /^::ffff:(\d+\.\d+\.\d+\.\d+)$/.exec(lower);
    return mapped ? legacyPrivateAddress(mapped[1]) : false;
  }
  const parts = lower.split(".").map(Number);
  if (parts.length !== 4 || parts.some((part) => !Number.isInteger(part) || part < 0 || part > 255)) return true;
  const [a, b] = parts;
  return a === 0 || a === 10 || a === 127 || (a === 100 && b >= 64 && b <= 127) || (a === 169 && b === 254) ||
    (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168) || (a === 192 && b === 0) || (a === 198 && (b === 18 || b === 19)) ||
    a >= 224;
}

async function defaultResolve(hostname: string) {
  return (await lookup(hostname, { all: true })).map((entry) => entry.address);
}

/** Validates scheme/port/credentials/IP-literal and that every resolved address is public. Throws on failure. */
async function assertSafeUrl(url: URL, resolveHost: (hostname: string) => Promise<string[]>) {
  if (url.protocol !== "https:" || url.port || url.username || url.password || isIP(url.hostname.replace(/^\[|\]$/g, "")) ||
      url.hostname === "localhost" || url.hostname.endsWith(".local") || url.hostname.endsWith(".internal")) {
    throw new Error("unsafe_url");
  }
  const addresses = await resolveHost(url.hostname);
  if (addresses.length === 0 || addresses.some(isPrivateAddress)) throw new Error("unsafe_address");
}

/** GET with manual, bounded redirects; every hop re-validated (SSRF) and re-checked against the host policy. */
async function safeGet(
  start: URL, deps: Required<Pick<AcquisitionDeps, "fetchImpl" | "resolveHost">>, hostOk: (host: string) => boolean,
  accept: string,
): Promise<Response> {
  let url = start;
  for (let hop = 0; hop <= MAX_REDIRECTS; hop += 1) {
    if (!hostOk(url.hostname)) throw new Error("host_not_allowed");
    await assertSafeUrl(url, deps.resolveHost);
    const response = await deps.fetchImpl(url, {
      redirect: "manual", signal: AbortSignal.timeout(TIMEOUT_MS), headers: { accept, "user-agent": "ContentPilotAI/1.0" },
    });
    if (response.status >= 300 && response.status < 400) {
      const location = response.headers.get("location");
      await response.body?.cancel().catch(() => undefined);
      if (!location) throw new Error("bad_redirect");
      url = new URL(location, url);
      continue;
    }
    return response;
  }
  throw new Error("too_many_redirects");
}

async function readBounded(response: Response, limit: number): Promise<Uint8Array | null> {
  const declared = Number(response.headers.get("content-length") ?? 0);
  if (declared > limit || !response.body) return null;
  const reader = response.body.getReader();
  const chunks: Uint8Array[] = [];
  let size = 0;
  try {
    for (;;) {
      const next = await reader.read();
      if (next.done) break;
      size += next.value.length;
      if (size > limit) {
        await reader.cancel();
        return null;
      }
      chunks.push(next.value);
    }
  } finally {
    reader.releaseLock();
  }
  return Buffer.concat(chunks);
}

function signature(bytes: Uint8Array): "jpeg" | "png" | "webp" | null {
  if (bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) return "jpeg";
  if (bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e && bytes[3] === 0x47) return "png";
  const ascii = (from: number, to: number) => Buffer.from(bytes.slice(from, to)).toString("latin1");
  return ascii(0, 4) === "RIFF" && ascii(8, 12) === "WEBP" ? "webp" : null;
}

/** URL/alt-text heuristics that reject obvious non-photo or non-football candidates. Not a visual check. */
const REJECT_TERMS = [
  "logo", "icon", "avatar", "sprite", "placeholder", "default", "favicon", "banner", "ads", "advert", "badge", "crest",
  "flag", "emoji", "watermark", "thumbnail-small", "basketball", "nba", "tennis", "painting", "artwork", "canvas",
  "street", "skyline", "cityscape", "building", "museum", "mural", "cartoon", "illustration",
];

function safeDecode(value: string) {
  try {
    return decodeURIComponent(value);
  } catch {
    return value;
  }
}

export function rejectCandidateReason(candidate: ImageCandidate): string | null {
  const text = `${safeDecode(candidate.url.split("?")[0]).toLowerCase()} ${(candidate.hint ?? "").toLowerCase()}`;
  const tokens: string[] = text.match(/[a-z0-9]+/g) ?? [];
  const hit = REJECT_TERMS.find((term) => tokens.includes(term) || (term.length > 4 && text.includes(term)));
  return hit ? `rejected_term:${hit}` : null;
}

function attr(tag: string, name: string) {
  const match = new RegExp(`\\b${name}\\s*=\\s*(?:"([^"]*)"|'([^']*)')`, "i").exec(tag);
  const value = match?.[1] ?? match?.[2];
  return value === undefined ? undefined : he.decode(value);
}

function metaContent(html: string, key: "og:image" | "og:image:secure_url") {
  for (const tag of html.match(/<meta\b[^>]*>/gi) ?? []) {
    const name = (attr(tag, "property") ?? attr(tag, "name"))?.toLowerCase();
    if (name === key) return attr(tag, "content");
  }
  return undefined;
}

function leadImage(html: string): { url: string; hint?: string } | null {
  const body = /<(?:article|main)\b[\s\S]*/i.exec(html)?.[0] ?? html;
  for (const tag of body.match(/<img\b[^>]*>/gi) ?? []) {
    const src = attr(tag, "src") ?? attr(tag, "data-src");
    if (src && !src.startsWith("data:")) return { url: src, hint: attr(tag, "alt") };
  }
  return null;
}

/** Page candidates from a fetched article, in priority order: og:image then the representative (lead) image. Pure. */
export function discoverCandidates(html: string, articleUrl: URL, dropped?: ImageQcOutcome[]): ImageCandidate[] {
  const raw: ImageCandidate[] = [];
  const og = metaContent(html, "og:image:secure_url") ?? metaContent(html, "og:image");
  if (og) raw.push({ url: og, method: "og_image" });
  const lead = leadImage(html);
  if (lead) raw.push({ url: lead.url, method: "lead_image", hint: lead.hint });
  return resolveCandidates(raw, articleUrl, dropped);
}

function resolveCandidates(raw: ImageCandidate[], articleUrl: URL, dropped?: ImageQcOutcome[]): ImageCandidate[] {
  const seen = new Set<string>();
  const out: ImageCandidate[] = [];
  for (const candidate of raw) {
    try {
      const resolved = new URL(candidate.url, articleUrl);
      resolved.hash = "";
      // Icons/vector/animated assets (e.g. live.svg) are never photos: drop before any download.
      if (/\.(?:svg|gif|ico)$/i.test(resolved.pathname)) { dropped?.push({ url: resolved.href.slice(0, 300), method: candidate.method, decision: "reject", reason: "icon_or_vector_candidate" }); continue; }
      if (seen.has(resolved.href)) continue;
      seen.add(resolved.href);
      out.push({ ...candidate, url: resolved.href });
    } catch {
      // Skip unparsable URLs.
    }
  }
  return out;
}

async function downloadCandidate(
  candidate: ImageCandidate, articleUrl: URL, title: string,
  deps: Required<Pick<AcquisitionDeps, "fetchImpl" | "resolveHost">>, extra: readonly string[], onOutcome?: AcquisitionDeps["onOutcome"],
): Promise<AcquiredImage | null> {
  const log = (reason: ImageQcOutcome["reason"]) => {
    onOutcome?.({ url: candidate.url.slice(0, 300), method: candidate.method, decision: "reject", reason });
    return null;
  };
  if (rejectCandidateReason(candidate)) return log("prefilter_rejected_term");
  const url = new URL(candidate.url);
  const hostOk = (host: string) => allowedImageHost(articleUrl.hostname, host, extra);
  let response: Response;
  try {
    response = await safeGet(url, deps, hostOk, "image/jpeg,image/png,image/webp");
  } catch (error) {
    const message = error instanceof Error ? error.message : "";
    return log(message === "host_not_allowed" ? "host_not_allowed" : message === "unsafe_url" || message === "unsafe_address" ? "unsafe_url" : "fetch_failed");
  }
  if (!response.ok) return log("http_not_ok");
  if (!/^image\/(?:jpeg|png|webp)(?:;|$)/i.test(response.headers.get("content-type") ?? "")) return log("not_image_type");
  const bytes = await readBounded(response, MAX_BYTES);
  if (!bytes || bytes.length < MIN_BYTES) return log("too_small_bytes");
  const format = signature(bytes);
  if (!format) return log("bad_signature");
  const info = await sharp(bytes, { limitInputPixels: MAX_SIDE * MAX_SIDE }).metadata().catch(() => null);
  if (!info?.width || !info.height || info.format !== format) return log("bad_dimensions");
  if (info.width < MIN_SIDE || info.height < MIN_SIDE || info.width > MAX_SIDE || info.height > MAX_SIDE) return log("bad_dimensions");
  if (Math.max(info.width, info.height) / Math.min(info.width, info.height) > MAX_ASPECT) return log("extreme_aspect");
  const conflict = provenanceRejection({ title, hint: candidate.hint, sourceUrl: url.href });
  if (conflict) return log(conflict);
  // Full decode + the exact 1080x1080 delivery crop: proves the image can be sent (never a text-only fallback later).
  try {
    await squareSportsPhoto(Buffer.from(bytes));
  } catch {
    return log("crop_failed");
  }
  // A flat single-colour frame is a placeholder, not a photo (deterministic pixel statistics).
  const stats = await sharp(bytes, { limitInputPixels: MAX_SIDE * MAX_SIDE }).stats().catch(() => null);
  if (!stats || stats.channels.slice(0, 3).every((channel) => channel.stdev < MIN_STDEV)) return log("placeholder_image");
  return {
    image: Buffer.from(bytes).toString("base64"),
    metadata: {
      source: url.href, articleUrl: articleUrl.href, method: candidate.method, title, width: info.width, height: info.height,
      bytes: bytes.length, format, exactMatch: false, verification: "deterministic_checks", policyVersion: IMAGE_POLICY_VERSION,
      sha256: createHash("sha256").update(bytes).digest("hex"),
    },
  };
}

/**
 * Finds the first acceptable image for an RSS article: RSS media (validated before any page fetch) -> og:image -> lead
 * image. Fail-closed: any problem yields null. A non-null result passed the deterministic IPL checks only.
 */
export async function acquireSourceImage(item: SportsNewsItem & { imageUrl?: string }, deps: AcquisitionDeps = {}) {
  const extra = deps.allowedHosts ?? configuredImageHosts();
  const resolved = { fetchImpl: deps.fetchImpl ?? fetch, resolveHost: deps.resolveHost ?? defaultResolve };
  const budget = deps.budget ?? createImageBudget();
  const note = (url: string, method: string, reason: AcquisitionReason) =>
    deps.onOutcome?.({ url: url.slice(0, 300), method, decision: "reject", reason });
  try {
    const articleUrl = new URL(item.url);
    if (articleUrl.protocol !== "https:" || !allowedArticleHost(articleUrl.hostname, extra)) {
      note(item.url, "article", "article_host_not_allowed");
      return null;
    }
    const attempt = async (candidates: ImageCandidate[]) => {
      for (const candidate of candidates) {
        if (!budget.take()) {
          note(candidate.url, candidate.method, "candidate_budget_exhausted");
          return { done: true as const, image: null };
        }
        try {
          const acquired = await downloadCandidate(candidate, articleUrl, item.title, resolved, extra, deps.onOutcome);
          if (acquired) return { done: true as const, image: acquired };
        } catch {
          note(candidate.url, candidate.method, "fetch_failed"); // bounded substitution: try the next candidate
        }
      }
      return { done: false as const, image: null };
    };

    // 1. RSS media/enclosure: validated on its bytes BEFORE the article HTML is requested.
    const dropped: ImageQcOutcome[] = [];
    if (item.imageUrl) {
      const rss = resolveCandidates([{ url: item.imageUrl, method: "rss_media" }], articleUrl, dropped);
      for (const d of dropped) deps.onOutcome?.(d);
      const first = await attempt(rss);
      if (first.image) return first.image;
      if (first.done) return null;
    }

    // 2./3. Article page: og:image, then the representative image.
    let candidates: ImageCandidate[] = [];
    const pageDropped: ImageQcOutcome[] = [];
    try {
      const page = await safeGet(articleUrl, resolved, (host) => allowedArticleHost(host, extra), "text/html");
      if (page.ok && /text\/html/i.test(page.headers.get("content-type") ?? "")) {
        const body = await readBounded(page, MAX_HTML);
        if (body) candidates = discoverCandidates(new TextDecoder().decode(body), articleUrl, pageDropped);
        else note(item.url, "article", "page_fetch_failed");
      } else {
        note(item.url, "article", page.ok ? "page_not_html" : "page_fetch_failed");
        await page.body?.cancel().catch(() => undefined);
      }
    } catch {
      note(item.url, "article", "page_fetch_failed");
    }
    for (const d of pageDropped) deps.onOutcome?.(d);
    if (candidates.length === 0) note(item.url, "article", "no_candidates_discovered");
    // The RSS URL was already tried above; never download the same URL twice.
    const rssUrl = item.imageUrl ? resolveCandidates([{ url: item.imageUrl, method: "rss_media" }], articleUrl)[0]?.url : undefined;
    const second = await attempt(candidates.filter((candidate) => candidate.url !== rssUrl));
    return second.image;
  } catch {
    return null;
  }
}
