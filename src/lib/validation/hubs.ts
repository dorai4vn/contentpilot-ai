import { z } from "zod";

import { SLUG_PATTERN, slugify } from "@/lib/hubs/slug";

export const hubNameSchema = z
  .string()
  .trim()
  .min(1, { message: "Vui lòng nhập tên HUB." })
  .max(100, { message: "Tên HUB tối đa 100 ký tự." });

export const hubDescriptionSchema = z
  .string()
  .trim()
  .max(1000, { message: "Mô tả tối đa 1000 ký tự." })
  .transform((v) => (v === "" ? null : v));

/** Slug is optional on input: derived from the name, then validated against the database pattern. */
export const hubCreateSchema = z
  .object({
    name: hubNameSchema,
    slug: z.string().trim().toLowerCase().max(40).optional(),
    description: hubDescriptionSchema,
  })
  .transform((v, ctx) => {
    const slug = v.slug ? v.slug : slugify(v.name);
    if (!SLUG_PATTERN.test(slug)) {
      ctx.addIssue({ code: "custom", message: "Mã HUB chỉ gồm a–z, 0–9 và dấu gạch ngang (tối đa 40 ký tự).", path: ["slug"] });
      return z.NEVER;
    }
    return { name: v.name, slug, description: v.description };
  });

export const hubUpdateSchema = z.object({ name: hubNameSchema, description: hubDescriptionSchema });
