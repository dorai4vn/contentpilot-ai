import "server-only";
import { discoverCandidates } from "../sports-news/image-acquisition";
import { buildFallbackQuery, candidateRelevant, inAllowlist, type RightsVerifier, type SearchProvider, type StoryImageInput } from "../variants/shared-image";
import { validateOriginal, type ImageFacts, type Provenance } from "./process";

/**
 * CP06 isolated acquisition of the ORIGINAL bytes (no live entrypoint; FN12 `acquireSourceImage` is NOT used because it returns re-processed bytes,
 * which must never be labelled "original"). Order: RSS image -> original article image -> (only if both yield nothing) provider-neutral search.
 *  - every candidate is fully decoded (validateOriginal) BEFORE success, so corrupt/oversize/blocked RSS falls through to the article, then to search;
 *  - `fetch` is ONE createPinnedFetch instance per acquisition (shared 90 s deadline, connect-time public-IP pinning, no redirects followed there);
 *    redirects are followed here by hand (<= 3 hops) and EVERY hop must stay inside the pre-approved host policy;
 *  - one shared candidate budget (`maxFetches`) covers page + image requests of all stages;
 *  - hosts come only from configuration (`allowedHosts`, `searchAllowedHosts`), never from candidates. Empty list = nothing is fetched (fail-closed).
 * Search stays DISABLED unless a provider, an allow-list and an independent page-level rights verifier are all injected (D-2 pending; no real adapter).
 */
export type AcquireDeps = {
  fetch: typeof fetch; allowedHosts: readonly string[];
  search?: SearchProvider; searchAllowedHosts?: readonly string[]; verifyRights?: RightsVerifier;
  maxFetches?: number; now?: () => number; policyVersion?: string;
};
export type AcquiredOriginal = { stage: "rss" | "article" | "search"; data: Uint8Array; facts: ImageFacts; prov: Provenance };
export type AcquireResult = ({ ok: true } & AcquiredOriginal) | { ok: false; reason: "no_valid_image"; searched: boolean; query?: string };
const MAX_HOPS = 3, MAX_ARTICLE_CANDIDATES = 4, MAX_SEARCH_CANDIDATES = 5;

export async function acquireStoryOriginal(i: StoryImageInput, deps: AcquireDeps): Promise<AcquireResult> {
  const now = deps.now ?? Date.now, policyVersion = deps.policyVersion ?? "ipl-1.0";
  let budget = deps.maxFetches ?? 8;
  /** One bounded GET with host-policy-checked manual redirects; never throws. */
  const get = async (url: string, allow: readonly string[], kind: "image" | "html"): Promise<Uint8Array | null> => {
    let cur = url;
    for (let hop = 0; hop <= MAX_HOPS; hop++) {
      if (budget-- <= 0) return null;
      let u: URL;
      try { u = new URL(cur); } catch { return null; }
      if (u.protocol !== "https:" || u.username || u.password || !inAllowlist(u.hostname.toLowerCase(), allow)) return null;
      try {
        const res = await deps.fetch(u.href, { method: "GET", redirect: "manual", headers: { accept: kind === "image" ? "image/jpeg,image/png,image/webp" : "text/html" } });
        if (res.status >= 300 && res.status < 400) { const loc = res.headers.get("location"); if (!loc) return null; cur = new URL(loc, u).href; continue; }
        const ct = (res.headers.get("content-type") ?? "").toLowerCase();
        if (!res.ok || !(kind === "image" ? ct.startsWith("image/") : ct.startsWith("text/html"))) return null;
        return new Uint8Array(await res.arrayBuffer());
      } catch { return null; }
    }
    return null;
  };
  const tryImage = async (url: string, allow: readonly string[]) => {
    const data = await get(url, allow, "image");
    if (!data) return null;
    try { return { data, facts: await validateOriginal(data) }; } catch { return null; } // corrupt / truncated / oversize / bomb: next candidate
  };
  const done = (stage: AcquiredOriginal["stage"], url: string, r: { data: Uint8Array; facts: ImageFacts }, rights: Record<string, unknown>, relevance: Record<string, unknown>): AcquireResult =>
    ({ ok: true, stage, data: r.data, facts: r.facts, prov: { sourceKind: stage, sourceUrl: url, retrievedAt: new Date(now()).toISOString(), policyVersion, rights, relevance } });
  const allow = deps.allowedHosts;

  // 1. RSS image
  if (i.item.imageUrl) {
    const r = await tryImage(i.item.imageUrl, allow);
    if (r) return done("rss", i.item.imageUrl, r, { basis: "publisher_feed", itemUrl: i.item.url }, { basis: "feed_item", itemUrl: i.item.url });
  }
  // 2. original article image (also when the item had no RSS image)
  const html = await get(i.item.url, allow, "html");
  if (html) {
    const found = discoverCandidates(new TextDecoder().decode(html), new URL(i.item.url)).slice(0, MAX_ARTICLE_CANDIDATES);
    for (const c of found) {
      const r = await tryImage(c.url, allow);
      if (r) return done("article", c.url, r, { basis: "publisher_feed", articleUrl: i.item.url, method: c.method }, { basis: "original_article", articleUrl: i.item.url });
    }
  }
  // 3. search fallback: only now, and only when fully configured
  const query = buildFallbackQuery(i), sAllow = deps.searchAllowedHosts ?? [];
  if (!deps.search || sAllow.length === 0 || !deps.verifyRights) return { ok: false, reason: "no_valid_image", searched: false, query };
  const cands = await deps.search.search(query, MAX_SEARCH_CANDIDATES).catch(() => []);
  for (const c of cands.slice(0, MAX_SEARCH_CANDIDATES)) {
    if (budget <= 0) break;
    if (!candidateRelevant(c, i)) continue;
    const rights = await deps.verifyRights(c).catch(() => null); // independent page-level evidence, never the provider's claim
    if (!rights) continue;
    let urls: string[] = [];
    if (c.imageUrl) urls = [new URL(c.imageUrl, c.pageUrl).href];
    else { const page = await get(c.pageUrl, sAllow, "html"); if (page) urls = discoverCandidates(new TextDecoder().decode(page), new URL(c.pageUrl)).slice(0, 2).map((x) => x.url); }
    for (const url of urls) {
      const r = await tryImage(url, sAllow);
      if (r) return done("search", url, r, { basis: "verified_page", licence: rights.licence, pageUrl: rights.pageUrl, pageVerified: true },
        { basis: "keyword_date_match", query, candidatePage: c.pageUrl, candidateTitle: c.title, publishedDate: c.publishedDate ?? null, eventDate: i.eventDate });
    }
  }
  return { ok: false, reason: "no_valid_image", searched: true, query };
}
