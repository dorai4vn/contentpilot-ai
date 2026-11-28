import "server-only";
import type { SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@/types/database";
import { createHash } from "node:crypto";
import { squareSportsPhoto } from "./square-photo";

/** One read of the stored bytes: the square crop to send AND the sha256 (hex) of the exact stored bytes it came from. */
export async function readSportsPhotoWithDigest(client: SupabaseClient<Database>, postId: string, version: number) {
  const result = version === 1
    ? await client.from("sports_news_items").select("image_base64").eq("post_id", postId).maybeSingle()
    : await client.from("sports_news_revision_photos").select("image_base64")
      .eq("post_id", postId).eq("post_version", version).maybeSingle();
  if (result.error) throw new Error("sports_news_image_read_failed");
  const stored = result.data?.image_base64;
  if (!stored) return null;
  const raw = Buffer.from(stored, "base64");
  return { image: await squareSportsPhoto(raw), sha256: createHash("sha256").update(raw).digest("hex") };
}

export async function readSportsPhoto(client: SupabaseClient<Database>, postId: string, version: number) {
  return (await readSportsPhotoWithDigest(client, postId, version))?.image ?? null;
}
