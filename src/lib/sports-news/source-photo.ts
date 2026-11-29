import "server-only";

import type { SportsNewsItem } from "./feeds";
import { acquireSourceImage, type AcquisitionDeps, type ImageQcOutcome } from "./image-acquisition";
import type { ImageBudget } from "./image-budget";
import { validateImageRelevance, type ValidateDeps } from "./image-relevance";
import { findSportsPostPhoto } from "./licensed-photo";
import { personLikeNames, teamsIn } from "./image-entities";

/** Source-article image (FN11-A1) that already passed the local relevance validation (FN11-A2). */
export async function findSourceSportsPhoto(item: SportsNewsItem, budget?: ImageBudget, onOutcome?: AcquisitionDeps["onOutcome"]) {
  return acquireSourceImage(item, { budget, onOutcome });
}

type FallbackPhoto = NonNullable<Awaited<ReturnType<typeof findSportsPostPhoto>>>;

/**
 * FN11-A2: a Wikimedia (or any other non-article) photo can NEVER bypass validation. It must pass the same local
 * hybrid check, with the Commons file title as the corroborating hint. Fails closed: returns null when it does not.
 */
export async function validateFallbackPhoto(
  photo: FallbackPhoto | null, item: Pick<SportsNewsItem, "title" | "url">, deps?: ValidateDeps & { budget?: ImageBudget; onOutcome?: AcquisitionDeps["onOutcome"] },
): Promise<(FallbackPhoto & { metadata: FallbackPhoto["metadata"] & { visualQc: "local_pass" } }) | null> {
  if (!photo) return null;
  const note = (reason: ImageQcOutcome["reason"]) =>
    deps?.onOutcome?.({ url: photo.metadata.source.slice(0, 300), method: "wikimedia", decision: "reject", reason });
  if (deps?.budget && !deps.budget.take()) { note("fallback_budget_exhausted"); return null; } // combined cap incl. Wikimedia
  const verdict = await validateImageRelevance(
    Buffer.from(photo.image, "base64"),
    { title: item.title, method: "wikimedia", hint: photo.metadata.title, sourceUrl: photo.metadata.source }, deps,
  );
  if (!verdict.ok) { note(verdict.reason); return null; }
  return { ...photo, metadata: { ...photo.metadata, visualQc: "local_pass" as const } };
}

type FallbackDraft = { photoSubject?: string | null; matchPhoto?: { opponent: string; playedOn: string } | null; photoNeedsAction?: boolean };

/**
 * FN11-D5c: subject for the non-article fallback. Prefers the editor's `photoSubject`; when the editor returned null
 * (e.g. youth/national-team stories) falls back to the first TYPED entity in the title (known team, else a
 * person-like name). Never invents a subject: no entity => no fallback (reported as fallback_no_subject).
 */
export function fallbackSubject(title: string, draft: FallbackDraft | null | undefined): string | null {
  const given = draft?.photoSubject?.trim();
  if (given) return given;
  return [...teamsIn(title)][0] ?? personLikeNames(title)[0] ?? null;
}

/**
 * Shared by the worker and the audit so both follow ONE control flow: source-article candidates first, then the
 * Wikimedia fallback under the SAME combined candidate/time budget and the SAME binary relevance QC. Every skipped or
 * rejected step is reported through `onOutcome` (bounded, no bytes) so an empty candidate list is never silent.
 */
export async function findSportsPhotoWithFallback(
  item: SportsNewsItem, draft: FallbackDraft | null | undefined, budget: ImageBudget, onOutcome?: AcquisitionDeps["onOutcome"],
  deps: { source?: typeof findSourceSportsPhoto; find?: typeof findSportsPostPhoto; validate?: typeof validateFallbackPhoto } = {},
) {
  const source = deps.source ?? findSourceSportsPhoto, find = deps.find ?? findSportsPostPhoto, validate = deps.validate ?? validateFallbackPhoto;
  const fromSource = await source(item, budget, onOutcome);
  if (fromSource) return fromSource;
  const note = (reason: "fallback_no_subject" | "fallback_no_result" | "fallback_budget_exhausted") =>
    onOutcome?.({ url: item.url.slice(0, 300), method: "wikimedia", decision: "reject", reason });
  const subject = fallbackSubject(item.title, draft);
  if (!subject) { note("fallback_no_subject"); return null; }
  if (budget.exhausted) { note("fallback_budget_exhausted"); return null; }
  const found = await find(subject, draft?.matchPhoto ?? undefined, draft?.photoNeedsAction);
  if (!found) { note("fallback_no_result"); return null; }
  return validate(found, item, { budget, onOutcome });
}
