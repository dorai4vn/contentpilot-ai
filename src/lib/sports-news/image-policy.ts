/**
 * IPL (Image Pipeline Lite) policy constants + deterministic provenance rules. No model, no network, no search provider.
 *
 * IPL-1.0 evidence means ONLY: the image bytes came from the original article (RSS media/enclosure, then the article's
 * og:image, then its representative lead image) on an allowlisted HTTPS host, passed byte/MIME/signature/dimension limits,
 * deterministic logo/ad/placeholder rejects, deterministic title-vs-URL entity/age conflicts, and a full Sharp decode +
 * 1080x1080 crop. It is NOT AI/semantic validation of the pixels and NOT a copyright/licence/permission check.
 */
import { compareEntities } from "./image-entities";

/** Policy string recorded by the worker for every NEW attestation. */
export const IMAGE_POLICY_VERSION = "ipl-1.0";
/** Legacy FN11 policy (SigLIP era). Still accepted by the database for already-stored evidence; never minted by this code. */
export const LEGACY_IMAGE_POLICY_VERSION = "fn11-a3e.1";

/** Distinct, bounded reason codes stored in the skip log (must match sports_image_skips.reason_code). */
export type ImageSkipReason = "no_image" | "image_source_invalid" | "image_duplicate";

/** Age group tags such as U17 / U-19 / under 20. Returns a set of numbers. */
export function ageGroups(text: string): Set<number> {
  const out = new Set<number>();
  for (const match of text.toLowerCase().matchAll(/\b(?:u|under)[\s-]?(\d{2})\b/g)) out.add(Number(match[1]));
  return out;
}

function decodeSafe(value: string) {
  try {
    return decodeURIComponent(value);
  } catch {
    return value;
  }
}

/** Deterministic age-group / entity conflict between the article title and the candidate's URL + alt text. */
export function provenanceRejection(ctx: { title: string; hint?: string; sourceUrl: string }): "age_group_conflict" | "entity_conflict" | null {
  const hint = `${ctx.hint ?? ""} ${decodeSafe(ctx.sourceUrl.split("?")[0])}`;
  const titleAges = ageGroups(ctx.title);
  const hintAges = ageGroups(hint);
  if (titleAges.size > 0 && hintAges.size > 0 && ![...hintAges].some((age) => titleAges.has(age))) return "age_group_conflict";
  // Senior-team story vs. an explicit youth image.
  if (titleAges.size === 0 && hintAges.size > 0) return "age_group_conflict";
  return compareEntities(ctx.title, hint) === "conflict" ? "entity_conflict" : null;
}

/**
 * Maps the bounded acquisition outcomes of one article to ONE distinct skip reason when no image was accepted:
 * "no_image" when nothing was discoverable/downloadable, "image_source_invalid" when at least one candidate was found
 * but rejected by a deterministic check.
 */
export function imageSkipReason(outcomes: ReadonlyArray<{ reason: string }>): ImageSkipReason {
  const absent = new Set(["article_host_not_allowed", "page_fetch_failed", "page_not_html", "no_candidates_discovered", "fetch_failed", "http_not_ok", "candidate_budget_exhausted"]);
  return outcomes.some((o) => !absent.has(o.reason)) ? "image_source_invalid" : "no_image";
}
