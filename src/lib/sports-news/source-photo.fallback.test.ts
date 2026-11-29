import { describe, expect, it, vi } from "vitest";
import { createImageBudget } from "./image-budget";
import { fallbackSubject, findSportsPhotoWithFallback } from "./source-photo";

vi.mock("server-only", () => ({}));

const item = { source: "x", url: "https://thethao247.vn/a-d1.html", title: "CĐV Thái Lan phản ứng mạnh vì thần đồng U17 Việt Nam", summary: "", publishedAt: 1 };
const photo = { image: "AAAA", metadata: { source: "https://commons.wikimedia.org/?curid=1", title: "File:Vietnam U17.jpg", exactMatch: false } } as never;
const none = async () => null;

describe("fallbackSubject", () => {
  it("prefers the editor subject, else the first typed entity, else null (never invented)", () => {
    expect(fallbackSubject(item.title, { photoSubject: "Vietnam national under-17" })).toBe("Vietnam national under-17");
    expect(fallbackSubject(item.title, { photoSubject: null })).toBe("vietnam");
    expect(fallbackSubject("Giá xăng tăng mạnh hôm nay", { photoSubject: null })).toBeNull();
  });
});

describe("findSportsPhotoWithFallback (shared worker/audit control flow, MOCK deps)", () => {
  it("source failure -> Wikimedia fallback under the same budget, validated", async () => {
    const budget = createImageBudget();
    const validate = vi.fn(async (p: unknown, _i: unknown, d?: { budget?: { take(): boolean } }) => { d?.budget?.take(); return p as never; });
    const out = await findSportsPhotoWithFallback(item, { photoSubject: null }, budget, undefined, { source: none as never, find: vi.fn(async () => photo) as never, validate: validate as never });
    expect(out).toBe(photo);
    expect(validate).toHaveBeenCalledOnce();
    expect(budget.used).toBe(1);
  });
  it("reports fallback_no_subject / fallback_no_result / fallback_budget_exhausted instead of staying silent", async () => {
    const reasons: string[] = [];
    const log = (o: { reason: string }) => reasons.push(o.reason);
    const generic = { ...item, title: "Giá xăng tăng mạnh" };
    expect(await findSportsPhotoWithFallback(generic, { photoSubject: null }, createImageBudget(), log, { source: none as never })).toBeNull();
    expect(await findSportsPhotoWithFallback(item, { photoSubject: null }, createImageBudget(), log, { source: none as never, find: none as never })).toBeNull();
    const spent = createImageBudget(1); spent.take();
    expect(await findSportsPhotoWithFallback(item, { photoSubject: null }, spent, log, { source: none as never })).toBeNull();
    expect(reasons).toEqual(["fallback_no_subject", "fallback_no_result", "fallback_budget_exhausted"]);
  });
  it("a fallback photo rejected by QC is never returned (no bypass)", async () => {
    const out = await findSportsPhotoWithFallback(item, { photoSubject: "vietnam" }, createImageBudget(), undefined, { source: none as never, find: (async () => photo) as never, validate: none as never });
    expect(out).toBeNull();
  });
  it("a validated source image short-circuits the fallback", async () => {
    const find = vi.fn();
    const src = { image: "B", metadata: {} } as never;
    expect(await findSportsPhotoWithFallback(item, null, createImageBudget(), undefined, { source: (async () => src) as never, find: find as never })).toBe(src);
    expect(find).not.toHaveBeenCalled();
  });
});
