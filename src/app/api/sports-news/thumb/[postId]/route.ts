import { z } from "zod";

import { newsroomThumbnail } from "@/lib/sports-news/thumbnail";
import { createClient } from "@/lib/supabase/server";

/**
 * Newsroom thumbnail (96×96 JPEG) of the stored article photo. Acts as the signed-in user (RLS), so only workspace
 * members get bytes: anonymous callers and members of another workspace get 404 (no existence leak).
 *
 * Caching: the response is `private, no-cache` — the browser may keep it but MUST revalidate with the server before
 * reuse, so after logout (or removal from the workspace) a cached thumbnail is never shown without an authorised
 * request. Revalidation is cheap: the post's image is immutable (ETag = post id), and a matching `If-None-Match`
 * is answered with 304 after a RLS-checked read of the `has_image` flag only (the original is not read).
 */
const NO_STORE_HEADERS = { "Cache-Control": "private, no-store" } as const;

export async function GET(request: Request, { params }: RouteContext<"/api/sports-news/thumb/[postId]">) {
  const postId = z.uuid().safeParse((await params).postId);
  if (!postId.success) return new Response(null, { status: 404, headers: NO_STORE_HEADERS });
  const supabase = await createClient();
  const etag = `"thumb-${postId.data}"`;
  const headers = { "Cache-Control": "private, no-cache", Vary: "Cookie", ETag: etag, "X-Content-Type-Options": "nosniff" };

  if (request.headers.get("if-none-match") === etag) {
    const { data, error } = await supabase.from("sports_news_items").select("has_image").eq("post_id", postId.data).maybeSingle();
    if (error || !data?.has_image) return new Response(null, { status: 404, headers: NO_STORE_HEADERS });
    return new Response(null, { status: 304, headers });
  }

  const { data, error } = await supabase.from("sports_news_items").select("image_base64").eq("post_id", postId.data).maybeSingle();
  if (error || !data?.image_base64) return new Response(null, { status: 404, headers: NO_STORE_HEADERS });
  const thumb = await newsroomThumbnail(Buffer.from(data.image_base64, "base64")).catch(() => null);
  if (!thumb) return new Response(null, { status: 404, headers: NO_STORE_HEADERS });
  return new Response(thumb, { headers: { ...headers, "Content-Type": "image/jpeg" } });
}
