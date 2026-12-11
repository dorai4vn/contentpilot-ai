import "server-only";
import { discoverCandidates } from "../sports-news/image-acquisition";
import { inAllowlist, type StoryImageInput } from "../variants/shared-image";
import { validateOriginal, type ImageFacts, type Provenance } from "./process";

/**
 * CP06 isolated acquisition of the ORIGINAL bytes (no live entrypoint; FN12 `acquireSourceImage` is NOT used because it returns re-processed bytes,
 * which must never be labelled "original"). Order: RSS image -> original article image. No search fallback (owner decision 2026-12-11); neither valid => no_valid_image.
 *  - every candidate is fully decoded (validateOriginal) BEFORE success, so corrupt/oversize/blocked RSS falls through to the article;
 *  - `fetch` is ONE createPinnedFetch instance per acquisition (shared 90 s deadline, connect-time public-IP pinning, no redirects followed there);
 *    redirects are followed here by hand (<= 3 hops) and EVERY hop must stay inside the pre-approved host policy;
 *  - one shared candidate budget (`maxFetches`) covers page + image requests of all stages;
 *  - hosts come only from configuration (`allowedHosts`), never from candidates. Empty list = nothing is fetched (fail-closed).
 */
export type AcquireDeps = {
  fetch: typeof fetch; allowedHosts: readonly string[];
  maxFetches?: number; now?: () => number; policyVersion?: string;
};
export type AcquiredOriginal = { stage: "rss" | "article"; data: Uint8Array; facts: ImageFacts; prov: Provenance };
export type AcquireResult = ({ ok: true } & AcquiredOriginal) | { ok: false; reason: "no_valid_image" | "transient_error" };
const MAX_HOPS = 3, MAX_ARTICLE_CANDIDATES = 4;

export async function acquireStoryOriginal(i: StoryImageInput, deps: AcquireDeps): Promise<AcquireResult> {
  const now = deps.now ?? Date.now, policyVersion = deps.policyVersion ?? "ipl-1.0";
  let budget = deps.maxFetches ?? 8;
  let transient = false; // a network error / 5xx / 408 / 429 / exhausted budget happened: "no image" is then NOT confirmed (must not become a durable skip)
  /** One bounded GET with host-policy-checked manual redirects; never throws. */
  const get = async (url: string, allow: readonly string[], kind: "image" | "html"): Promise<{ data: Uint8Array; url: string } | null> => {
    let cur = url;
    for (let hop = 0; hop <= MAX_HOPS; hop++) {
      if (budget-- <= 0) { transient = true; return null; }
      let u: URL;
      try { u = new URL(cur); } catch { return null; }
      if (u.protocol !== "https:" || u.username || u.password || !inAllowlist(u.hostname.toLowerCase(), allow)) return null;
      try {
        const res = await deps.fetch(u.href, { method: "GET", redirect: "manual", headers: { accept: kind === "image" ? "image/jpeg,image/png,image/webp" : "text/html" } });
        if (res.status >= 300 && res.status < 400) { const loc = res.headers.get("location"); if (!loc) return null; cur = new URL(loc, u).href; continue; }
        const ct = (res.headers.get("content-type") ?? "").toLowerCase();
        if (res.status >= 500 || res.status === 408 || res.status === 429) transient = true;
        if (!res.ok || !(kind === "image" ? ct.startsWith("image/") : ct.startsWith("text/html"))) return null;
        return { data: new Uint8Array(await res.arrayBuffer()), url: u.href }; // url = FINAL (post-redirect) address, already host-policy checked
      } catch { transient = true; return null; }
    }
    return null;
  };
  const tryImage = async (url: string, allow: readonly string[]) => {
    const got = await get(url, allow, "image");
    if (!got) return null;
    try { return { data: got.data, url: got.url, facts: await validateOriginal(got.data) }; } catch { return null; } // corrupt / truncated / oversize / bomb: next candidate
  };
  const done = (stage: AcquiredOriginal["stage"], url: string, r: { data: Uint8Array; facts: ImageFacts }, rights: Record<string, unknown>, relevance: Record<string, unknown>): AcquireResult =>
    ({ ok: true, stage, data: r.data, facts: r.facts, prov: { sourceKind: stage, sourceUrl: url, retrievedAt: new Date(now()).toISOString(), policyVersion, rights, relevance } });
  const allow = deps.allowedHosts;

  // 1. RSS image
  if (i.item.imageUrl) {
    const r = await tryImage(i.item.imageUrl, allow);
    if (r) return done("rss", r.url, r, { basis: "publisher_feed", itemUrl: i.item.url }, { basis: "feed_item", itemUrl: i.item.url });
  }
  // 2. original article image (also when the item had no RSS image)
  const html = await get(i.item.url, allow, "html");
  if (html) {
    const found = discoverCandidates(new TextDecoder().decode(html.data), new URL(html.url)).slice(0, MAX_ARTICLE_CANDIDATES);
    for (const c of found) {
      const r = await tryImage(c.url, allow);
      if (r) return done("article", r.url, r, { basis: "publisher_feed", articleUrl: i.item.url, method: c.method }, { basis: "original_article", articleUrl: i.item.url });
    }
  }
  return { ok: false, reason: transient ? "transient_error" : "no_valid_image" };
}
