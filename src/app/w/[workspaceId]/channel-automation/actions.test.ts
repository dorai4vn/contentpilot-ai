import { beforeEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({ loadWorkspace: vi.fn(), save: vi.fn() }));
vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn() }));
vi.mock("../../_lib/load", () => ({ loadWorkspace: mocks.loadWorkspace }));
vi.mock("@/lib/channel-automation/queries", () => ({ saveChannelConfig: mocks.save }));

import { saveChannelAutomationAction } from "./actions";

const id = "33333333-3333-4333-8333-333333333333";
const config = { participates: true, configured_mode: "semi", auto_persistent_opt_in: false, window_start_min: null, window_end_min: null, days_mask: 0, min_gap_minutes: 60, daily_quota: 1 };
beforeEach(() => { vi.clearAllMocks(); mocks.loadWorkspace.mockResolvedValue({}); });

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
