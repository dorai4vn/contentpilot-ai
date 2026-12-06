import { describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
vi.mock("@/lib/supabase/server", () => ({ createClient: vi.fn() }));

import { hubCreateSchema, hubUpdateSchema } from "@/lib/validation/hubs";

import { toHubWriteError } from "./queries";
import { SLUG_PATTERN, slugify } from "./slug";

describe("slugify", () => {
  it.each([["Bóng đá Việt Nam", "bong-da-viet-nam"], ["  Tennis!! ", "tennis"], ["Đà Nẵng", "da-nang"], ["???", ""]])("%s -> %s", (i, o) => {
    expect(slugify(i)).toBe(o);
  });
  it("is bounded to 40 chars and always matches the database pattern", () => {
    const slug = slugify("a".repeat(30) + " " + "b".repeat(30));
    expect(slug.length).toBeLessThanOrEqual(40);
    expect(SLUG_PATTERN.test(slug)).toBe(true);
  });
});

describe("hub schemas", () => {
  it("derives the slug from the name and trims", () => {
    expect(hubCreateSchema.parse({ name: "  Tennis HUB ", description: "" })).toEqual({ name: "Tennis HUB", slug: "tennis-hub", description: null });
  });
  it("rejects blank names, invalid explicit slugs and slugless symbol-only names", () => {
    expect(hubCreateSchema.safeParse({ name: "  ", description: "" }).success).toBe(false);
    expect(hubCreateSchema.safeParse({ name: "Ok", slug: "Bad Slug!", description: "" }).success).toBe(false);
    expect(hubCreateSchema.safeParse({ name: "???", description: "" }).success).toBe(false);
    expect(hubCreateSchema.safeParse({ name: "a".repeat(101), description: "" }).success).toBe(false);
    expect(hubUpdateSchema.safeParse({ name: "x", description: "d".repeat(1001) }).success).toBe(false);
  });
});

describe("toHubWriteError", () => {
  it("maps database codes to safe categories and never exposes messages", () => {
    expect(toHubWriteError({ code: "42501" })).toBe("forbidden");
    expect(toHubWriteError({ code: "CP404" })).toBe("not_found");
    expect(toHubWriteError({ code: "23505" })).toBe("duplicate");
    expect(toHubWriteError({ code: "54000" })).toBe("limit");
    expect(toHubWriteError({ code: "XX000" })).toBe("failed");
    expect(toHubWriteError(null)).toBe("failed");
  });
});
