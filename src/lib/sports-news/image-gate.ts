import "server-only";

import type { SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@/types/database";
import { readSportsPhotoWithDigest } from "./photo-snapshot";

/** FN11-B: structured skip reasons for the No Image No Publish gate (RSS sports posts only). */
export const NO_IMAGE_SKIP_CODES = ["no_image", "image_invalid", "image_evidence_missing"] as const;
export type NoImageSkipCode = (typeof NO_IMAGE_SKIP_CODES)[number];

export type RssImageGate =
  | { ok: true; image: Uint8Array<ArrayBuffer> }
  | { ok: false; code: NoImageSkipCode };

/**
 * Final pre-send image gate. Fails closed: a missing image, an unreadable row or a crop failure all yield a skip
 * code and NEVER a text-only fallback. Callers must not call a publisher when `ok` is false.
 */
export async function requireRssImage(client: SupabaseClient<Database>, postId: string, version: number, workspaceId?: string): Promise<RssImageGate> {
  let photo: Awaited<ReturnType<typeof readSportsPhotoWithDigest>>;
  try {
    photo = await readSportsPhotoWithDigest(client, postId, version);
  } catch {
    return { ok: false, code: "image_invalid" };
  }
  if (!photo || photo.image.byteLength === 0) return { ok: false, code: "no_image" };
  // FN11-B2a: the exact stored bytes about to be sent must match the database's accepted evidence (current policy,
  // this version, this workspace). An RPC error or false => no send (fail closed), never a text-only fallback.
  if (workspaceId) {
    const verdict = await client.rpc("verify_sports_image", {
      p_workspace_id: workspaceId, p_post_id: postId, p_post_version: version, p_sha256: `\\x${photo.sha256}`,
    });
    if (verdict.error || verdict.data !== true) return { ok: false, code: "image_evidence_missing" };
  }
  return { ok: true, image: photo.image };
}
