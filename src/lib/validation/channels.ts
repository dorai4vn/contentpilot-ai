import { z } from "zod";

import { uuidSchema } from "@/lib/validation/content";

export const PLATFORMS = ["telegram", "discord", "facebook"] as const;
export const platformSchema = z.enum(PLATFORMS);
export type Platform = z.infer<typeof platformSchema>;

/** Same target shapes as the existing publisher adapters and the database CHECK. */
export const TARGET_PATTERNS: Record<Platform, RegExp> = {
  telegram: /^-100[0-9]{5,18}$/,
  discord: /^[0-9]{5,25}$/,
  facebook: /^[0-9]{5,25}$/,
};

const nameSchema = z.string().trim().min(1, { message: "Vui lòng nhập tên." }).max(100, { message: "Tên tối đa 100 ký tự." });

export const channelCreateSchema = z
  .object({ platform: platformSchema, name: nameSchema, targetRef: z.string().trim().max(40) })
  .superRefine((v, ctx) => {
    if (!TARGET_PATTERNS[v.platform].test(v.targetRef)) {
      ctx.addIssue({ code: "custom", path: ["targetRef"], message: v.platform === "telegram"
        ? "ID kênh Telegram dạng -100… (chỉ số)." : "ID chỉ gồm chữ số (5–25 ký tự)." });
    }
  });

export const channelRenameSchema = z.object({ name: nameSchema });

/** The pasted secret. Bounded and whitespace-free; it is never echoed back, logged or put in a URL. */
export const credentialTokenSchema = z.string().trim().min(10, { message: "Token không hợp lệ." }).max(512, { message: "Token không hợp lệ." })
  .regex(/^[\x21-\x7e]+$/, { message: "Token không hợp lệ." });

export const groupCreateSchema = z.object({
  name: nameSchema,
  platform: z.union([platformSchema, z.literal("")]).transform((v) => (v === "" ? null : v)),
  brand: z.string().trim().max(100).transform((v) => (v === "" ? null : v)),
});

export const BULK_LIMIT = 100;
export const bulkIdsSchema = z.array(uuidSchema).min(1, { message: "Chưa chọn kênh nào." }).max(BULK_LIMIT, { message: `Tối đa ${BULK_LIMIT} kênh mỗi lần.` });

export const PAGE_SIZE = 20;
/** Multi-channel cap of enabled channels per HUB (Owner): the database hard cap is 1000. */
export const fanoutCapSchema = z.coerce.number({ message: "Nhập một số nguyên." }).int({ message: "Nhập một số nguyên." })
  .min(1, { message: "Giới hạn tối thiểu là 1 kênh." }).max(1000, { message: "Giới hạn tối đa là 1000 kênh." });
export const MAX_PAGE = 500;
export const pageSchema = z.coerce.number().int().min(1).max(MAX_PAGE).catch(1);

/** Facebook Connect (FB2): Page ids ticked in the picker; unique, at most 100. */
export const facebookPageIdsSchema = z.array(z.string().regex(/^[0-9]{5,25}$/, { message: "Page không hợp lệ." }))
  .min(1, { message: "Chưa chọn Page nào." }).max(100, { message: "Tối đa 100 Page mỗi lần." })
  .refine((ids) => new Set(ids).size === ids.length, { message: "Page bị chọn trùng." });
