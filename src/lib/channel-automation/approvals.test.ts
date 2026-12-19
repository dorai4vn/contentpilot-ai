import { beforeEach, describe, expect, it, vi } from "vitest";

const db = vi.hoisted(() => ({ tables: {} as Record<string, { data: unknown; error: unknown }>, rpc: vi.fn() }));
vi.mock("server-only", () => ({}));
vi.mock("@/lib/supabase/server", () => ({
  createClient: async () => ({
    from: (t: string) => {
      const res = db.tables[t] ?? { data: [], error: null };
      const q: Record<string, unknown> = {};
      for (const m of ["select", "eq", "in", "order", "range"]) q[m] = () => q;
      q.then = (ok: (v: unknown) => unknown) => Promise.resolve(res).then(ok);
      return q;
    },
    rpc: db.rpc,
  }),
}));

import { approveBulk, approveOne, hubAutomationSummary, refusalMessage, rejectOne } from "./approvals";

const row = { id: "a1", revision: 2, channel_id: "c1", snapshot_id: "s1", content_sha256: "f".repeat(64) };
beforeEach(() => { db.tables = {}; db.rpc.mockReset(); });

describe("CP08 approvals (exact Phase 2 bindings)", () => {
  it("approveOne passes the bindings re-read from the row, not client data", async () => {
    db.tables.cp08_approvals = { data: [row], error: null };
    db.rpc.mockResolvedValue({ data: { result: "approved", self_approved: true }, error: null });
    expect(await approveOne("w", "a1")).toMatchObject({ result: "approved", selfApproved: true });
    expect(db.rpc).toHaveBeenCalledWith("cp08_approve", { p_approval_id: "a1", p_revision: 2, p_channel_id: "c1", p_snapshot_id: "s1", p_content_sha256: row.content_sha256 });
  });
  it("a row that is not readable/pending never reaches the RPC", async () => {
    db.tables.cp08_approvals = { data: [], error: null };
    expect(await approveOne("w", "a1")).toMatchObject({ result: "refused", reason: "not_pending" });
    expect(await rejectOne("w", "a1")).toMatchObject({ result: "refused" });
    expect(db.rpc).not.toHaveBeenCalled();
  });
  it("surfaces stale / QC / author refusals honestly and hides DB errors", async () => {
    db.tables.cp08_approvals = { data: [row], error: null };
    db.rpc.mockResolvedValueOnce({ data: { result: "refused", reason: "qc_required" }, error: null });
    expect(await approveOne("w", "a1")).toMatchObject({ result: "refused", reason: "qc_required" });
    db.rpc.mockResolvedValueOnce({ data: null, error: { code: "XX000", message: "secret db detail" } });
    expect(await approveOne("w", "a1")).toEqual({ approvalId: "a1", result: "failed", reason: undefined });
    expect(refusalMessage("qc_required")).toContain("QC");
    expect(refusalMessage("weird")).not.toContain("weird");
  });
  it("reject only counts a clean 'rejected' result", async () => {
    db.tables.cp08_approvals = { data: [row], error: null };
    db.rpc.mockResolvedValueOnce({ data: { result: "rejected" }, error: null });
    expect((await rejectOne("w", "a1")).result).toBe("rejected");
    db.rpc.mockResolvedValueOnce({ data: { result: "refused", reason: "not_open" }, error: null });
    expect((await rejectOne("w", "a1")).result).toBe("refused");
  });
  it("bulk sends one cp08_approve_bulk with per-item bindings; ids not on the current page are refused locally and never sent", async () => {
    db.tables.cp08_approvals = { data: [row], error: null };
    db.rpc.mockResolvedValue({ data: { result: "done", items: [{ approval_id: "a1", result: "approved", self_approved: false }] }, error: null });
    const out = await approveBulk("w", ["a1", "zz"], 1);
    expect(db.rpc).toHaveBeenCalledWith("cp08_approve_bulk", { p_items: [{ approval_id: "a1", revision: 2, channel_id: "c1", snapshot_id: "s1", content_sha256: row.content_sha256 }] });
    expect(out).toEqual([{ approvalId: "a1", result: "approved", selfApproved: false }, { approvalId: "zz", result: "refused", reason: "out_of_page" }]);
  });
  it("a stale/foreign selection (nothing on the current page) sends no RPC and is never a 0/0 success", async () => {
    db.tables.cp08_approvals = { data: [row], error: null };
    db.rpc.mockReset();
    const out = await approveBulk("w", ["p2-a", "p2-b"], 1);
    expect(db.rpc).not.toHaveBeenCalled();
    expect(out).toEqual([{ approvalId: "p2-a", result: "refused", reason: "out_of_page" }, { approvalId: "p2-b", result: "refused", reason: "out_of_page" }]);
  });
  it("hubAutomationSummary: pending count is unknown (null) for a viewer, exact for a manager", async () => {
    db.tables.cp08_approvals = { data: [], error: null, count: 3 } as never;
    expect((await hubAutomationSummary("w", "h", false)).pendingApprovals).toBeNull();
    expect((await hubAutomationSummary("w", "h", true)).pendingApprovals).toBe(3);
  });
  describe("bulk reconciliation (fail closed)", () => {
    const row2 = { ...row, id: "a2" };
    const run = async (items: unknown) => {
      db.tables.cp08_approvals = { data: [row, row2], error: null };
      db.rpc.mockResolvedValue({ data: { items }, error: null });
      return approveBulk("w", ["a1", "a2"], 1);
    };
    it("missing item => failed, not approved", async () => {
      expect(await run([{ approval_id: "a1", result: "approved" }])).toEqual([{ approvalId: "a1", result: "approved", selfApproved: false }, { approvalId: "a2", result: "failed" }]);
    });
    it("unexpected id is ignored and never counted", async () => {
      const out = await run([{ approval_id: "zz", result: "approved" }, { approval_id: "a1", result: "approved" }]);
      expect(out?.map((o) => o.approvalId)).toEqual(["a1", "a2"]);
      expect(out?.[1]).toEqual({ approvalId: "a2", result: "failed" });
    });
    it("duplicate result for an id => failed", async () => {
      const out = await run([{ approval_id: "a1", result: "approved" }, { approval_id: "a1", result: "approved" }, { approval_id: "a2", result: "approved" }]);
      expect(out?.[0]).toEqual({ approvalId: "a1", result: "failed" });
      expect(out?.[1]).toMatchObject({ approvalId: "a2", result: "approved" });
    });
    it("reordered RPC items come back in input order", async () => {
      const out = await run([{ approval_id: "a2", result: "refused", reason: "qc_required" }, { approval_id: "a1", result: "approved" }]);
      expect(out).toEqual([{ approvalId: "a1", result: "approved", selfApproved: false }, { approvalId: "a2", result: "refused", reason: "qc_required" }]);
    });
  });
});
