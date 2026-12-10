import { derivationKey, originalAcceptable, type SpecKey } from "./derive";

/** Structural subset of the FN12 types (kept local: variants import no network module; the worker step binds acquireSourceImage). */
export type NewsItem = { source: string; url: string; title: string; summary: string; publishedAt: number; imageUrl?: string };
export type AcquiredImage = { image: string; metadata: { source: string; articleUrl: string; method: string; bytes: number; sha256: string; width: number; height: number } };
export type AcquisitionOptions = Record<string, unknown> & { allowedHosts?: readonly string[] };
export type Acquire = (item: NewsItem, deps?: AcquisitionOptions) => Promise<AcquiredImage | null>;

/**
 * CP06 simplified Shared Image Engine (pure orchestration; legacy FN12 acquireSourceImage is injected (reused unmodified), no import here).
 * Order: RSS image -> original article image -> (ONLY if both yield nothing) provider-neutral keyword+date search.
 * One validated original per story, shared derivatives (never per channel). No AI image, no LLM call, no per-channel search.
 * The search provider is injected and DISABLED by default: no real adapter exists (D-2 verification pending).
 */
export type StoryImageInput = { storyId: string; item: NewsItem; entities: readonly string[]; eventDate: string /* YYYY-MM-DD */ };
export type SearchCandidate = {
  pageUrl: string; imageUrl?: string; title: string; publishedDate?: string /* YYYY-MM-DD */;
  /** Provider-asserted reuse status; anything but "reusable" is rejected (fail-closed). */
  rights: "reusable" | "unknown" | "restricted";
};
export type SearchProvider = { search(query: string, limit: number): Promise<SearchCandidate[]> };
export const disabledSearchProvider: SearchProvider = { search: async () => [] };

export type ImageStage = "rss" | "article" | "search";
export type SharedImageResult =
  | { ok: true; stage: ImageStage; image: AcquiredImage; query?: string }
  | { ok: false; reason: "no_valid_image" | "original_too_large"; searched: boolean; query?: string };

const MAX_QUERY = 200, MAX_CANDIDATES = 5, MAX_DAYS = 3;
const fold = (s: string) => s.normalize("NFD").replace(/\p{M}/gu, "").replace(/đ/g, "d").toLowerCase();
const day = (d: string) => (/^\d{4}-\d{2}-\d{2}$/.test(d) ? Date.parse(`${d}T00:00:00Z`) : NaN);

/** Deterministic query: title + entities + event date. No model, no per-channel input. */
export function buildFallbackQuery(i: Pick<StoryImageInput, "item" | "entities" | "eventDate">): string {
  const words = new Set<string>();
  for (const w of [i.item.title, ...i.entities, i.eventDate].join(" ").split(/\s+/)) if (w) words.add(w);
  return [...words].join(" ").slice(0, MAX_QUERY).trim();
}

/** Bounded relevance: candidate must name a story entity and sit within +-3 days of the event. */
export function candidateRelevant(c: SearchCandidate, i: Pick<StoryImageInput, "entities" | "eventDate">): boolean {
  if (c.rights !== "reusable") return false;
  const t = fold(c.title);
  if (!i.entities.some((e) => e.trim() && t.includes(fold(e)))) return false;
  const a = day(c.publishedDate ?? ""), b = day(i.eventDate);
  return Number.isFinite(a) && Number.isFinite(b) && Math.abs(a - b) <= MAX_DAYS * 86_400_000;
}

const publicHost = (h: string) => /^(?:[a-z0-9-]+\.)+[a-z]{2,}$/.test(h.toLowerCase());

export type SharedImageDeps = { acquire: Acquire; acquisition?: AcquisitionOptions; search?: SearchProvider };

export async function resolveStoryImage(i: StoryImageInput, deps: SharedImageDeps): Promise<SharedImageResult> {
  const { acquire } = deps;
  // 1+2: RSS image then the original article (legacy pipeline: SSRF-safe, bounded, provenance + deterministic checks).
  const own = await acquire(i.item, deps.acquisition);
  if (own) {
    if (!originalAcceptable(own.metadata.bytes)) return { ok: false, reason: "original_too_large", searched: false };
    return { ok: true, stage: own.metadata.method === "rss_media" ? "rss" : "article", image: own };
  }
  // 3: search fallback, only after both failed.
  const query = buildFallbackQuery(i);
  const found = await (deps.search ?? disabledSearchProvider).search(query, MAX_CANDIDATES).catch(() => []);
  for (const c of found.slice(0, MAX_CANDIDATES)) {
    if (!candidateRelevant(c, i)) continue;
    let hosts: string[];
    try {
      const page = new URL(c.pageUrl);
      if (page.protocol !== "https:") continue;
      hosts = [page.hostname, ...(c.imageUrl ? [new URL(c.imageUrl, page).hostname] : [])];
    } catch { continue; }
    if (!hosts.every(publicHost)) continue; // no IP literals; DNS/private-address checks still run in the fetch
    // The STORY title is the provenance reference (cross-story images are rejected), never the candidate's own title.
    const img = await acquire({ ...i.item, url: c.pageUrl, imageUrl: c.imageUrl }, { ...deps.acquisition, allowedHosts: hosts });
    if (!img) continue;
    if (!originalAcceptable(img.metadata.bytes)) continue;
    return { ok: true, stage: "search", image: img, query };
  }
  return { ok: false, reason: "no_valid_image", searched: true, query };
}

/** Story-level cache: one original per story, derivative per (original hash, spec) built once and shared by all channels. */
export function createDerivativeCache<T>() {
  const store = new Map<string, Promise<T>>();
  return {
    async get(originalSha256: string, spec: SpecKey, build: () => Promise<T>): Promise<T> {
      const key = derivationKey(originalSha256, spec);
      let hit = store.get(key);
      if (!hit) { hit = build(); store.set(key, hit); hit.catch(() => store.delete(key)); } // concurrent channels share one build; failures are retried
      return hit;
    },
    get size() { return store.size; },
  };
}
