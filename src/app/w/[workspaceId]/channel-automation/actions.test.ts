import { beforeEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({ loadWorkspace: vi.fn(), save: vi.fn(), inCtx: vi.fn(), stop: vi.fn(), bulk: vi.fn() }));
vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn() }));
vi.mock("../../_lib/load", () => ({ loadWorkspace: mocks.loadWorkspace }));
vi.mock("@/lib/channel-automation/queries", () => ({ saveChannelConfig: mocks.save, channelInContext: mocks.inCtx, writeStop: mocks.stop, bulkApply: mocks.bulk }));

import { bulkApplyAction, saveChannelAutomationAction, setStopAction } from "./actions";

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

describe("bulkApplyAction", () => {
  const it1 = [{ channelId: id, expectedVersion: 4 }];
  const SEMI = { configured_mode: "semi" };
  it("rejects >50 / duplicates / empty or unknown patch / bad ranges and never reaches the query layer", async () => {
    const many = Array.from({ length: 51 }, (_, i) => `00000000-0000-4000-8000-${String(i).padStart(12, "0")}`);
    const bad = async (input: object) => expect((await bulkApplyAction("w", { hubId: id, page: 1, items: it1, patch: SEMI, ...input })).ok).toBe(false);
    await bad({ items: many.map((c) => ({ channelId: c, expectedVersion: 1 })) });
    await bad({ items: [...it1, ...it1] });
    await bad({ patch: {} });
    await bad({ patch: { bogus: 1 } });
    await bad({ patch: { daily_quota: 121 } });
    await bad({ patch: { min_gap_minutes: 4 } });
    await bad({ patch: { days_mask: 128 } });
    await bad({ patch: { window_start_min: 60 } });
    await bad({ patch: { window_start_min: 600, window_end_min: 60 } });
    await bad({ patch: { participates: false, configured_mode: "semi" } });
    await bad({ page: 0 });
    expect(mocks.bulk).not.toHaveBeenCalled();
  });
  it("sends only touched keys (zero/null/clear kept) plus explicit dependent fields, page + displayed version intact", async () => {
    mocks.bulk.mockResolvedValue([{ channelId: id, result: "updated" }, { channelId: "x", result: "refused" }]);
    const r = await bulkApplyAction("w", { hubId: id, page: 2, items: it1, patch: { daily_quota: 0, window_start_min: null, window_end_min: null } });
    expect(r).toMatchObject({ ok: false, message: "Đã áp dụng 1/2 kênh." });
    expect(mocks.bulk).toHaveBeenLastCalledWith("w", id, 2, it1, { daily_quota: 0, window_start_min: null, window_end_min: null }, {});
    await bulkApplyAction("w", { hubId: id, page: 1, items: it1, patch: { participates: false } });
    expect(mocks.bulk.mock.calls.at(-1)?.[4]).toEqual({ participates: false, configured_mode: "off", auto_persistent_opt_in: false });
    await bulkApplyAction("w", { hubId: id, page: 1, items: it1, patch: SEMI });
    expect(mocks.bulk.mock.calls.at(-1)?.[4]).toEqual({ configured_mode: "semi", participates: true, auto_persistent_opt_in: false });
    await bulkApplyAction("w", { hubId: id, page: 1, items: it1, patch: { days_mask: 0 }, filters: { q: "a%b,c", platform: "telegram", mode: "bogus" } });
    expect(mocks.bulk.mock.calls.at(-1)?.[5]).toEqual({ q: "a b c", platform: "telegram", mode: undefined });
  });
  it("explicit opt-in false is kept (manager, no Auto entry); omission stays omitted; Auto itself needs no opt-in key", async () => {
    mocks.loadWorkspace.mockResolvedValue({ workspace: { id: "w", role: "member" } });
    mocks.bulk.mockResolvedValue([{ channelId: id, result: "updated" }]);
    expect((await bulkApplyAction("w", { hubId: id, page: 1, items: it1, patch: { auto_persistent_opt_in: false } })).ok).toBe(true);
    expect(mocks.bulk.mock.calls.at(-1)?.[4]).toEqual({ auto_persistent_opt_in: false });
    await bulkApplyAction("w", { hubId: id, page: 1, items: it1, patch: { daily_quota: 5 } });
    expect(mocks.bulk.mock.calls.at(-1)?.[4]).not.toHaveProperty("auto_persistent_opt_in");
    mocks.loadWorkspace.mockResolvedValue({ workspace: { id: "w", role: "owner" } });
    await bulkApplyAction("w", { hubId: id, page: 1, items: it1, patch: { configured_mode: "auto" }, autoConfirmed: true });
    expect(mocks.bulk.mock.calls.at(-1)?.[4]).not.toHaveProperty("auto_persistent_opt_in");
  });
  it("Auto entry / persistent opt-in: Owner + explicit confirmation only, refused before the RPC otherwise", async () => {
    const auto = { configured_mode: "auto" };
    mocks.loadWorkspace.mockResolvedValue({ workspace: { id: "w", role: "member" } });
    expect((await bulkApplyAction("w", { hubId: id, page: 1, items: it1, patch: auto, autoConfirmed: true })).ok).toBe(false);
    mocks.loadWorkspace.mockResolvedValue({ workspace: { id: "w", role: "owner" } });
    expect((await bulkApplyAction("w", { hubId: id, page: 1, items: it1, patch: auto })).ok).toBe(false);
    expect((await bulkApplyAction("w", { hubId: id, page: 1, items: it1, patch: { auto_persistent_opt_in: true } })).ok).toBe(false); // opt-in needs mode auto in the patch
    expect(mocks.bulk).not.toHaveBeenCalled();
    mocks.bulk.mockResolvedValue([{ channelId: id, result: "updated" }]);
    expect((await bulkApplyAction("w", { hubId: id, page: 1, items: it1, patch: { ...auto, auto_persistent_opt_in: true }, autoConfirmed: true })).ok).toBe(true);
    expect(mocks.bulk.mock.calls.at(-1)?.[4]).toEqual({ configured_mode: "auto", participates: true, auto_persistent_opt_in: true });
  });
});
