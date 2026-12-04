"use client";

import { ImageOff } from "lucide-react";
import { useState } from "react";

/**
 * 96px thumbnail served by /api/sports-news/thumb (generated from the stored photo, lazy, cached).
 * Honest fallback: no stored photo, or the image failed to load, shows "Không có ảnh" — never a stock picture.
 */
export function NewsroomThumb({ postId, hasImage, title }: { postId: string | null; hasImage: boolean; title: string }) {
  const [failed, setFailed] = useState(false);
  if (!hasImage || !postId || failed) {
    return <div className="cp-thumb cp-thumb-empty" role="img" aria-label="Không có ảnh"><ImageOff size={18} aria-hidden="true" /></div>;
  }
  return (
    // eslint-disable-next-line @next/next/no-img-element -- already a 96px server-generated JPEG; next/image would re-proxy it.
    <img className="cp-thumb" src={`/api/sports-news/thumb/${postId}`} width={96} height={96} loading="lazy" decoding="async"
      alt={`Ảnh bài: ${title}`} onError={() => setFailed(true)} />
  );
}
