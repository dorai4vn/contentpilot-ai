import { beforeEach, describe, expect, it, vi } from "vitest";

const m = vi.hoisted(() => ({ load: vi.fn(), one: vi.fn(), rej: vi.fn(), bulk: vi.fn(), reval: vi.fn() }));
vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: m.reval }));
vi.mock("../../_lib/load", () => ({ loadWorkspace: m.load }));
vi.mock("@/lib/channel-automation/approvals", async (orig) => ({ ...(await orig<object>()), approveOne: m.one, rejectOne: m.rej, approveBulk: m.bulk }));

import { approveCp08BulkAction, decideCp08Action } from "./cp08-actions";

const WS = "22222222-2222-4222-8222-222222222222";
const A = "44444444-4444-4444-8444-444444444444";
beforeEach(() => { vi.clearAllMocks(); m.load.mockResolvedValue({ workspace: { id: WS } }); });

describe("CP08 approval Server Actions", () => {
  it("checks session/workspace first and rejects invalid ids/decisions without touching the DB layer", async () => {
    expect((await decideCp08Action(WS, "nope", "approve")).ok).toBe(false);
    expect((await decideCp08Action(WS, A, "publish" as never)).ok).toBe(false);
    expect(m.load).toHaveBeenCalledTimes(2);
    expect(m.one).not.toHaveBeenCalled();
    expect(m.rej).not.toHaveBeenCalled();
  });
  it("uses the loaded (authorized) workspace id, not a client-supplied one; revalidates only on success", async () => {
    m.one.mockResolvedValue({ approvalId: A, result: "approved" });
    expect((await decideCp08Action(WS, A, "approve")).ok).toBe(true);
    expect(m.one).toHaveBeenCalledWith(WS, A);
    expect(m.reval).toHaveBeenCalledTimes(1);
    m.rej.mockResolvedValue({ approvalId: A, result: "refused", reason: "not_pending" });
    expect((await decideCp08Action(WS, A, "reject")).ok).toBe(false);
    expect(m.reval).toHaveBeenCalledTimes(1);
  });
  it("failure message is generic (no raw error)", async () => {
    m.one.mockResolvedValue({ approvalId: A, result: "failed" });
    const s = await decideCp08Action(WS, A, "approve");
    expect(s.ok).toBe(false);
    expect(s.message).toBe("Không thể xử lý. Vui lòng thử lại.");
  });
  it("bulk validates 1..50 unique uuids and reports per-item outcomes", async () => {
    for (const bad of [[], ["x"], [A, A], Array.from({ length: 51 }, (_, i) => `00000000-0000-4000-8000-${String(i).padStart(12, "0")}`), "a"]) expect((await approveCp08BulkAction(WS, bad, 1)).ok).toBe(false);
    expect(m.bulk).not.toHaveBeenCalled();
    m.bulk.mockResolvedValueOnce([{ approvalId: A, result: "failed" }]);
    const s = await approveCp08BulkAction(WS, [A], 1);
    expect(m.bulk).toHaveBeenCalledWith(WS, [A], 1);
    expect((await approveCp08BulkAction(WS, [A], 0)).ok).toBe(false); // invalid page context
    expect(s).toMatchObject({ ok: false, message: "Đã duyệt 0/1 yêu cầu." });
    m.bulk.mockResolvedValueOnce(null);
    expect((await approveCp08BulkAction(WS, [A], 1)).message).toBe("Không thể duyệt hàng loạt. Vui lòng thử lại.");
  });
});
