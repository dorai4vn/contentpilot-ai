import { beforeEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({ loadWorkspace: vi.fn(), save: vi.fn(), inCtx: vi.fn(), stop: vi.fn(), bulk: vi.fn() }));
vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn() }));
vi.mock("../../_lib/load", () => ({ loadWorkspace: mocks.loadWorkspace }));
vi.mock("@/lib/channel-automation/queries", () => ({ saveChannelConfig: mocks.save, channelInContext: mocks.inCtx, writeStop: mocks.stop, bulkLower: mocks.bulk }));

import { bulkLowerAction, saveChannelAutomationAction, setStopAction } from "./actions";

const id = "33333333-3333-4333-8333-333333333333";
const config = { participates: true, configured_mode: "semi", auto_persistent_opt_in: false, window_start_min: null, window_end_min: null, days_mask: 0, min_gap_minutes: 60, daily_quota: 1 };
beforeEach(() => { vi.clearAllMocks(); mocks.loadWorkspace.mockResolvedValue({ workspace: { id: "w" } }); mocks.inCtx.mockResolvedValue(true); });

describe("saveChannelAutomationAction", () => {
  it("re-checks the session/workspace first and never reaches the RPC with invalid input", async () => {
    const r = await saveChannelAutomationAction("w", { hubId: "bad" });
    expect(mocks.loadWorkspace).toHaveBeenCalled();
    expect(r.ok).toBe(false);
    expect(mocks.save).not.toHaveBeenCalled();
  });
  it("maps RPC outcomes to generic messages (conflict flagged, no DB detail)", async () => {
    mocks.save.mockResolvedValueOnce({ result: "conflict", version: 4 });
    const c = await saveChannelAutomationAction("w", { hubId: id, channelId: id, expectedVersion: 3, config });
    expect(c).toMatchObject({ ok: false, conflict: true });
    mocks.save.mockResolvedValueOnce({ result: "forbidden" });
    expect((await saveChannelAutomationAction("w", { hubId: id, channelId: id, expectedVersion: null, config })).message).toContain("quyền");
    mocks.save.mockResolvedValueOnce({ result: "updated", version: 5 });
    expect(await saveChannelAutomationAction("w", { hubId: id, channelId: id, expectedVersion: 4, config })).toMatchObject({ ok: true, version: 5 });
  });
});

describe("context binding", () => {
  it("refuses a channel that is not in the requested workspace+HUB and never calls the RPC", async () => {
    mocks.inCtx.mockResolvedValueOnce(false);
    const r = await saveChannelAutomationAction("w", { hubId: id, channelId: id, expectedVersion: 1, config });
    expect(r.ok).toBe(false);
    expect(mocks.inCtx).toHaveBeenCalledWith("w", id, id);
    expect(mocks.save).not.toHaveBeenCalled();
  });
});

describe("setStopAction", () => {
  const stop = { hubId: id, scopeKind: "channel", scopeId: id, expectedVersion: 1, set: true, reason: "incident" };
  it("rejects invalid input and a hub scope that is not the page HUB without reaching the RPC", async () => {
    expect((await setStopAction("w", { ...stop, scopeKind: "group" })).ok).toBe(false);
    expect((await setStopAction("w", { ...stop, scopeKind: "hub", scopeId: "44444444-4444-4444-8444-444444444444" })).ok).toBe(false);
    expect(mocks.stop).not.toHaveBeenCalled();
  });
  it("maps outcomes to generic messages (conflict/forbidden/notfound)", async () => {
    mocks.stop.mockResolvedValueOnce({ result: "conflict", version: 2 });
    expect(await setStopAction("w", stop)).toMatchObject({ ok: false, conflict: true });
    mocks.stop.mockResolvedValueOnce({ result: "forbidden" });
    expect((await setStopAction("w", { ...stop, set: false })).message).toContain("Owner");
    mocks.stop.mockResolvedValueOnce({ result: "notfound" });
    expect((await setStopAction("w", stop)).ok).toBe(false);
    mocks.stop.mockResolvedValueOnce({ result: "stopped", version: 3 });
    expect(await setStopAction("w", stop)).toMatchObject({ ok: true, version: 3 });
  });
});

describe("bulkLowerAction", () => {
  it("rejects >50 / duplicates / auto target and reports per-item outcomes", async () => {
    const many = Array.from({ length: 51 }, (_, i) => `00000000-0000-4000-8000-${String(i).padStart(12, "0")}`);
    expect((await bulkLowerAction("w", { hubId: id, page: 1, items: many.map((c) => ({ channelId: c, expectedVersion: 1 })), target: "semi" })).ok).toBe(false);
    expect((await bulkLowerAction("w", { hubId: id, page: 1, items: [{ channelId: id, expectedVersion: 1 }, { channelId: id, expectedVersion: 1 }], target: "semi" })).ok).toBe(false);
    expect((await bulkLowerAction("w", { hubId: id, page: 1, items: [{ channelId: id, expectedVersion: 1 }], target: "auto" })).ok).toBe(false);
    expect(mocks.bulk).not.toHaveBeenCalled();
    mocks.bulk.mockResolvedValueOnce([{ channelId: id, result: "updated" }, { channelId: "x", result: "refused" }]);
    const r = await bulkLowerAction("w", { hubId: id, page: 2, items: [{ channelId: id, expectedVersion: 4 }], target: "semi" });
    expect(r).toMatchObject({ ok: false, message: "Đã áp dụng 1/2 kênh." });
    expect(mocks.bulk).toHaveBeenCalledWith("w", id, 2, [{ channelId: id, expectedVersion: 4 }], "semi", {}); // page + displayed version reach the query layer
    mocks.bulk.mockResolvedValueOnce([{ channelId: id, result: "updated" }]);
    await bulkLowerAction("w", { hubId: id, page: 1, items: [{ channelId: id, expectedVersion: 1 }], target: "semi", filters: { q: "a%b,c", platform: "telegram", mode: "bogus" } });
    expect(mocks.bulk).toHaveBeenLastCalledWith("w", id, 1, [{ channelId: id, expectedVersion: 1 }], "semi", { q: "a b c", platform: "telegram", mode: undefined }); // same sanitized filters as the page
    expect((await bulkLowerAction("w", { hubId: id, page: 0, items: [{ channelId: id, expectedVersion: 1 }], target: "semi" })).ok).toBe(false);
  });
});
