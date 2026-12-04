import { z } from "zod";

import { newsroomThumbnail } from "@/lib/sports-news/thumbnail";
import { createClient } from "@/lib/supabase/server";

/**
 * Newsroom thumbnail (96×96 JPEG) of the stored article photo. Acts as the signed-in user (RLS), so only workspace
 * members get bytes. The browser requests it lazily per visible row and caches it; nothing external is fetched.
 */
export async function GET(_request: Request, { params }: RouteContext<"/api/sports-news/thumb/[postId]">) {
  const postId = z.uuid().safeParse((await params).postId);
  if (!postId.success) return new Response(null, { status: 404 });
  const supabase = await createClient();
  const { data, error } = await supabase.from("sports_news_items").select("image_base64").eq("post_id", postId.data).maybeSingle();
  if (error || !data?.image_base64) return new Response(null, { status: 404 });
  const thumb = await newsroomThumbnail(Buffer.from(data.image_base64, "base64")).catch(() => null);
  if (!thumb) return new Response(null, { status: 404 });
  return new Response(thumb, {
    headers: {
      "Content-Type": "image/jpeg",
      "Cache-Control": "private, max-age=86400",
      "X-Content-Type-Options": "nosniff",
    },
  });
}
