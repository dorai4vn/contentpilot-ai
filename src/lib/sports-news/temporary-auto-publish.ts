import { z } from "zod";

const windowSchema = z.object({
  startsAt: z.iso.datetime({ offset: true }),
  endsAt: z.iso.datetime({ offset: true }).nullish(),
  /** FN08 persistent Auto: no expiry; the database remains the authority on mode and quota. */
  persistent: z.boolean().optional(),
  workspaceId: z.uuid(),
  projectId: z.uuid(),
  destinationId: z.uuid(),
});

export const AUTO_PUBLISH_MAX_WINDOW_MS = 8 * 60 * 60 * 1000;
export const AUTO_PUBLISH_MAX_POSTS = 40;
export const AUTO_PUBLISH_MAX_PER_RUN = 3;

/** Fail closed. This pure guard is not a substitute for database authorization. */
export function permitsTemporaryAutoPublish(
  raw: unknown,
  candidate: { workspaceId: string; projectId: string; destinationId: string; kind: string; source: string; createdAt: number; publishedAt: number; testMode: boolean },
  now: number,
): boolean {
  const result = windowSchema.safeParse(raw);
  if (!result.success || !Number.isFinite(now)) return false;
  const w = result.data;
  const start = Date.parse(w.startsAt);
  const end = w.endsAt ? Date.parse(w.endsAt) : Number.POSITIVE_INFINITY;
  if (!w.endsAt && !w.persistent) return false;
  return end > start && (w.persistent === true || end - start <= AUTO_PUBLISH_MAX_WINDOW_MS) &&
    now >= start && now < end &&
    candidate.workspaceId === w.workspaceId &&
    candidate.projectId === w.projectId &&
    candidate.destinationId === w.destinationId &&
    ["telegram", "discord", "facebook"].includes(candidate.kind) && candidate.source === "rss" && !candidate.testMode &&
    Number.isFinite(candidate.createdAt) && candidate.createdAt >= start && candidate.createdAt <= now &&
    Number.isFinite(candidate.publishedAt) && candidate.publishedAt <= now;
}
