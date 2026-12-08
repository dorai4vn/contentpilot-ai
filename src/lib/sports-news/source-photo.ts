import "server-only";

import type { SportsNewsItem } from "./feeds";
import { acquireSourceImage, configuredImageHosts, type AcquisitionDeps } from "./image-acquisition";
import type { ImageBudget } from "./image-budget";

/**
 * IPL: the ONLY image source is the original article (RSS media -> og:image -> lead image). There is no Wikimedia,
 * search-provider or other third-party fallback: when no article image passes the deterministic checks, the story has
 * no image and stays in review (no text-only delivery).
 */
export async function findSourceSportsPhoto(item: SportsNewsItem, budget?: ImageBudget, onOutcome?: AcquisitionDeps["onOutcome"], sourceHosts: readonly string[] = []) {
  // Custom-source hosts (customSourceImageHosts) are added to the operator's SPORTS_IMAGE_ALLOWED_HOSTS, never replace them.
  return acquireSourceImage(item, { budget, onOutcome, allowedHosts: [...configuredImageHosts(), ...sourceHosts] });
}
