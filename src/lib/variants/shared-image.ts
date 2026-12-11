import { derivationKey, originalAcceptable, type SpecKey } from "./derive";

/** Structural subset of the FN12 types (kept local: variants import no network module; the worker step binds acquireSourceImage). */
export type NewsItem = { source: string; url: string; title: string; summary: string; publishedAt: number; imageUrl?: string };
export type AcquiredImage = { image: string; metadata: { source: string; articleUrl: string; method: string; bytes: number; sha256: string; width: number; height: number } };
export type AcquisitionOptions = Record<string, unknown> & { allowedHosts?: readonly string[] };
export type Acquire = (item: NewsItem, deps?: AcquisitionOptions) => Promise<AcquiredImage | null>;

/**
 * CP06 Shared Image Engine (owner decision 2026-12-11: Internet Search Fallback REMOVED from CP06).
 * Order: RSS image -> original article image. If neither yields a valid image the result is `no_valid_image` (durable skip, no publish handoff).
 * There is NO search provider, no query builder, no external lookup of any kind. One validated original per story, shared derivatives.
 */
export type StoryImageInput = { storyId: string; item: NewsItem };

export type ImageStage = "rss" | "article";
export type SharedImageResult =
  | { ok: true; stage: ImageStage; image: AcquiredImage }
  | { ok: false; reason: "no_valid_image" };

export const inAllowlist = (host: string, allow: readonly string[]) => allow.some((a) => a && (host === a || host.endsWith(`.${a}`)));

export type SharedImageDeps = { acquire: Acquire; acquisition?: AcquisitionOptions };

export async function resolveStoryImage(i: StoryImageInput, deps: SharedImageDeps): Promise<SharedImageResult> {
  const attempt = async (item: NewsItem) => {
    const img = await deps.acquire(item, deps.acquisition).catch(() => null);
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
  return { ok: false, reason: "no_valid_image" };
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
