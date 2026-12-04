import "server-only";

import sharp from "sharp";

export const NEWSROOM_THUMB_SIZE = 96;

/** Small JPEG (≈2–4 KB) from the stored original. The original never leaves the server. */
export async function newsroomThumbnail(image: Buffer): Promise<Uint8Array<ArrayBuffer>> {
  const jpeg = await sharp(image, { limitInputPixels: 40_000_000, failOn: "error" })
    .rotate()
    .resize(NEWSROOM_THUMB_SIZE, NEWSROOM_THUMB_SIZE, { fit: "cover", position: sharp.strategy.attention })
    .jpeg({ quality: 70, mozjpeg: false })
    .toBuffer();
  return Uint8Array.from(jpeg);
}
