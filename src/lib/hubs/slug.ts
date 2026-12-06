/** Pure helpers for HUB slugs (mirrors the database check: ^[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?$). */
export const SLUG_PATTERN = /^[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?$/;

/** Lower-case ASCII slug from a (Vietnamese) name; "" when nothing usable remains. */
export function slugify(name: string): string {
  return name
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .replace(/đ/gi, "d")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 40)
    .replace(/-+$/g, "");
}
