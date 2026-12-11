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
  pageUrl: string; imageUrl?: string; title: string; description?: string; publishedDate?: string /* YYYY-MM-DD */;
};
export type SearchProvider = { search(query: string, limit: number): Promise<SearchCandidate[]> };
export const disabledSearchProvider: SearchProvider = { search: async () => [] };
/** Independent page-level rights check (fetches the PAGE, not the provider's claim). Absent verifier = nothing is reusable (fail-closed). */
export type RightsEvidence = { licence: string; pageUrl: string };
export type RightsVerifier = (c: SearchCandidate) => Promise<RightsEvidence | null>;

export type ImageStage = "rss" | "article" | "search";
export type SharedImageResult =
  | { ok: true; stage: ImageStage; image: AcquiredImage; query?: string; rights?: RightsEvidence }
  | { ok: false; reason: "no_valid_image"; searched: boolean; query?: string };

const MAX_QUERY = 200, MAX_CANDIDATES = 5, MAX_DAYS = 3, DEFAULT_BUDGET_MS = 90_000;
const fold = (s: string) => s.normalize("NFD").replace(/\p{M}/gu, "").replace(/đ/g, "d").toLowerCase();
const day = (d: string) => (/^\d{4}-\d{2}-\d{2}$/.test(d) ? Date.parse(`${d}T00:00:00Z`) : NaN);
const mentions = (text: string, entity: string) => {
  const e = fold(entity).trim();
  return e.length > 0 && new RegExp(`(^|[^a-z0-9])${e.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}($|[^a-z0-9])`).test(fold(text));
};

/** Deterministic query, bounded at a word boundary: entities + event date first (never truncated away), then title words, then summary context. */
export function buildFallbackQuery(i: Pick<StoryImageInput, "item" | "entities" | "eventDate">): string {
  const seen = new Set<string>(), out: string[] = [];
  const add = (src: string, min: number) => {
    for (const w of src.split(/\s+/)) {
      const k = fold(w);
      if (w.length >= min && !seen.has(k)) { seen.add(k); out.push(w); }
    }
  };
  add([...i.entities, i.eventDate].join(" "), 1);
  add(i.item.title, 1);
  add(i.item.summary, 4);
  let q = "";
  for (const w of out) { if ((q ? q.length + 1 : 0) + w.length > MAX_QUERY) break; q = q ? `${q} ${w}` : w; }
  return q;
}

/** Bounded relevance (deterministic, weak by nature): >=min(2, n) story entities as whole words in title/description AND a date within +-3 days. Ambiguity = reject. */
export function candidateRelevant(c: SearchCandidate, i: Pick<StoryImageInput, "entities" | "eventDate">): boolean {
  const ents = i.entities.filter((e) => e.trim());
  if (ents.length === 0) return false;
  const text = `${c.title} ${c.description ?? ""}`;
  if (ents.filter((e) => mentions(text, e)).length < Math.min(2, ents.length)) return false;
  const a = day(c.publishedDate ?? ""), b = day(i.eventDate);
  return Number.isFinite(a) && Number.isFinite(b) && Math.abs(a - b) <= MAX_DAYS * 86_400_000;
}

export const inAllowlist = (host: string, allow: readonly string[]) => allow.some((a) => a && (host === a || host.endsWith(`.${a}`)));

export type SharedImageDeps = {
  acquire: Acquire; acquisition?: AcquisitionOptions; search?: SearchProvider;
  /** PRE-APPROVED search hosts (configuration, never derived from candidates). Empty = search can never fetch anything. */
  searchAllowedHosts?: readonly string[]; verifyRights?: RightsVerifier;
  now?: () => number; budgetMs?: number;
};

export async function resolveStoryImage(i: StoryImageInput, deps: SharedImageDeps): Promise<SharedImageResult> {
  const now = deps.now ?? Date.now, deadline = now() + (deps.budgetMs ?? DEFAULT_BUDGET_MS);
  const attempt = async (item: NewsItem, opts: AcquisitionOptions | undefined = deps.acquisition) => {
    const img = await deps.acquire(item, opts).catch(() => null);
    return img && originalAcceptable(img.metadata.bytes) ? img : null; // invalid / oversize / error all fall through to the next stage
  };
  // 1: RSS image (legacy FN12 pipeline: SSRF-safe, bounded, provenance + deterministic checks). It also tries the article when there is no RSS image.
  const first = await attempt(i.item);
  if (first) return { ok: true, stage: first.metadata.method === "rss_media" ? "rss" : "article", image: first };
  // 2: the article itself when the RSS image was present but unusable (oversize/invalid); a no-RSS item was already article-scanned in step 1.
  if (i.item.imageUrl) {
    const art = await attempt({ ...i.item, imageUrl: undefined });
    if (art) return { ok: true, stage: "article", image: art };
  }
  // 3: search fallback, only after both failed. Disabled unless a provider, a configured allow-list and a rights verifier are all injected.
  const query = buildFallbackQuery(i);
  const allow = deps.searchAllowedHosts ?? [];
  if (!deps.search || allow.length === 0 || !deps.verifyRights) return { ok: false, reason: "no_valid_image", searched: false, query };
  const found = await deps.search.search(query, MAX_CANDIDATES).catch(() => []);
  for (const c of found.slice(0, MAX_CANDIDATES)) {
    if (now() >= deadline) break;
    if (!candidateRelevant(c, i)) continue;
    let hosts: string[];
    try {
      const page = new URL(c.pageUrl), img = c.imageUrl ? new URL(c.imageUrl, page) : null;
      if (page.protocol !== "https:" || (img && img.protocol !== "https:") || page.username || page.password) continue;
      hosts = [page.hostname, ...(img ? [img.hostname] : [])];
    } catch { continue; }
    if (!hosts.every((h) => inAllowlist(h.toLowerCase(), allow))) continue; // allow-list is the gate; connect-time DNS/redirect guard is the legacy fetcher's
    const rights = await deps.verifyRights(c).catch(() => null);
    if (!rights) continue;
    // The STORY title is the provenance reference (cross-story images are rejected), never the candidate's own title.
    const img = await attempt({ ...i.item, url: c.pageUrl, imageUrl: c.imageUrl }, { ...deps.acquisition, allowedHosts: allow });
    if (img) return { ok: true, stage: "search", image: img, query, rights };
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
