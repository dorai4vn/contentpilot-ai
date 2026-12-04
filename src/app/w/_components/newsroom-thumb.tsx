"use client";

import { ImageOff } from "lucide-react";
import { useState } from "react";

/**
 * 48px thumbnail (served as a 96px JPEG for sharp high-DPI) from /api/sports-news/thumb, lazy and privately revalidated.
 * Rendered ONLY for rows that have a stored asset and a post id (no request is made otherwise). If the stored asset
 * cannot be decoded/served, a distinct "Không tải được ảnh" marker replaces it — never a stock picture.
 */
export function NewsroomThumb({ postId, title }: { postId: string; title: string }) {
  const [failed, setFailed] = useState(false);
  if (failed) {
    return <div className="cp-thumb cp-thumb-empty" role="img" aria-label="Không tải được ảnh"><ImageOff size={16} aria-hidden="true" /></div>;
  }
  return (
    // eslint-disable-next-line @next/next/no-img-element -- already a server-generated JPEG; next/image would re-proxy it.
    <img className="cp-thumb" src={`/api/sports-news/thumb/${postId}`} width={48} height={48} loading="lazy" decoding="async"
      alt={`Ảnh bài: ${title}`} onError={() => setFailed(true)} />
  );
}
