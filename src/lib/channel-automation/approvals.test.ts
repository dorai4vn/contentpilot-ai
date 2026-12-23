import { beforeEach, describe, expect, it, vi } from "vitest";

type Row = Record<string, unknown>;
type Table = { data: Row[]; error: unknown; count?: number };
const db = vi.hoisted(() => ({ tables: {} as Record<string, Table>, queried: [] as string[], rpc: vi.fn() }));
vi.mock("server-only", () => ({}));
vi.mock("@/lib/supabase/server", () => ({
  // Minimal PostgREST-like builder: eq/in filter rows (when the fixture has the column), order sorts, range slices, maybeSingle -> one row | null, head count -> { count }.
  createClient: async () => ({
    from: (t: string) => {
      db.queried.push(t);
      const res: Table = db.tables[t] ?? { data: [], error: null };
      let rows = [...res.data];
      const q: Record<string, unknown> = {};
      q.select = () => q;
      q.eq = (c: string, v: unknown) => { rows = rows.filter((r) => !(c in r) || r[c] === v); return q; };
      q.in = (c: string, vs: unknown[]) => { rows = rows.filter((r) => !(c in r) || vs.includes(r[c])); return q; };
      q.order = (c: string) => { rows.sort((x, y) => String(x[c] ?? "").localeCompare(String(y[c] ?? ""))); return q; };
      q.range = (from: number, to: number) => { rows = rows.slice(from, to + 1); return q; };
      q.maybeSingle = () => Promise.resolve({ data: rows[0] ?? null, error: res.error });
      q.then = (ok: (v: unknown) => unknown) => Promise.resolve({ data: rows, error: res.error, count: res.count ?? rows.length }).then(ok);
      return q;
    },
    rpc: db.rpc,
  }),
}));

import { approveBulk, approveOne, hubAutomationSummary, listPendingApprovals, refusalMessage, rejectOne } from "./approvals";

describe("CP08 exact-revision review", () => {
  const ap = { id: "a1", hub_id: "h1", variant_id: "v1", channel_id: "c1", platform: "telegram", revision: 2, created_at: "2026-01-01" };
  it("binds the preview to hub + variant + revision and never exposes the hash", async () => {
    db.tables.cp08_approvals = { data: [ap], error: null };
    db.tables.social_channels = { data: [{ id: "c1", name: "Kênh A" }], error: null };
    db.tables.cv_variant_revisions = { data: [
      { hub_id: "h1", variant_id: "v1", revision: 1, rendered_text: "old" },
      { hub_id: "h1", variant_id: "v1", revision: 2, rendered_text: "exact" },
      { hub_id: "h2", variant_id: "v1", revision: 2, rendered_text: "other hub" },
    ], error: null };
    const { items } = await listPendingApprovals("w", 1);
    expect(items[0].preview).toBe("exact");
    expect(JSON.stringify(items)).not.toContain("sha");
  });
  it("an unreadable revision yields null, not a guessed text", async () => {
    db.tables.cp08_approvals = { data: [ap], error: null };
    db.tables.cv_variant_revisions = { data: [], error: { code: "42501" } };
    expect((await listPendingApprovals("w", 1)).items[0].preview).toBeNull();
  });
});

const row = { id: "a1", hub_id: "h1", variant_id: "v1", revision: 2, channel_id: "c1", snapshot_id: "s1", content_sha256: "f".repeat(64) };
const readableRev = { data: [{ hub_id: "h1", variant_id: "v1", revision: 2, rendered_text: "exact" }], error: null };
beforeEach(() => { db.tables = { cv_variant_revisions: readableRev }; db.queried = []; db.rpc.mockReset(); });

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
  it("unreadable exact revision: approve is refused without RPC, reject still works", async () => {
    db.tables.cp08_approvals = { data: [row], error: null };
    db.tables.cv_variant_revisions = { data: [], error: { code: "42501" } };
    expect(await approveOne("w", "a1")).toMatchObject({ result: "refused", reason: "unreadable_revision" });
    expect(db.rpc).not.toHaveBeenCalled();
    db.rpc.mockResolvedValueOnce({ data: { result: "rejected" }, error: null });
    expect((await rejectOne("w", "a1")).result).toBe("rejected");
  });
  it("bulk mixed rows: unreadable one is refused locally, readable one is sent", async () => {
    db.tables.cp08_approvals = { data: [row, { ...row, id: "a2", variant_id: "v2" }], error: null };
    db.rpc.mockResolvedValue({ data: { items: [{ approval_id: "a1", result: "approved" }] }, error: null });
    const out = await approveBulk("w", ["a1", "a2"], 1);
    expect(out).toEqual([{ approvalId: "a1", result: "approved", selfApproved: false }, { approvalId: "a2", result: "refused", reason: "unreadable_revision" }]);
    expect((db.rpc.mock.calls[0][1] as { p_items: { approval_id: string }[] }).p_items.map((i) => i.approval_id)).toEqual(["a1"]);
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
  it("hubAutomationSummary: viewer never queries manager-only approvals (unknown, not 0); manager gets the real count", async () => {
    db.tables.cp08_approvals = { data: [], error: null, count: 3 };
    db.tables.cp08_stops = { data: [{ active: true }], error: null };
    const viewer = await hubAutomationSummary("w", "h", false);
    expect(viewer.pendingApprovals).toBeNull();
    expect(viewer.hubStopped).toBe(true);
    expect(db.queried).not.toContain("cp08_approvals");
    expect((await hubAutomationSummary("w", "h", true)).pendingApprovals).toBe(3);
    expect(db.queried).toContain("cp08_approvals");
  });
  it("hubAutomationSummary: no stop row => hubStopped unknown (null)", async () => {
    expect((await hubAutomationSummary("w", "h", true)).hubStopped).toBeNull();
  });
  it("bulk page binding uses real order/range: a page-1 id is refused on page 2, a page-2 id is sent", async () => {
    const many = Array.from({ length: 60 }, (_, i) => ({ ...row, id: `a${String(i).padStart(2, "0")}`, created_at: "2026-01-01" }));
    db.tables.cp08_approvals = { data: many, error: null };
    db.rpc.mockResolvedValue({ data: { items: [{ approval_id: "a55", result: "approved" }] }, error: null });
    const out = await approveBulk("w", ["a00", "a55"], 2);
    expect(out).toEqual([{ approvalId: "a00", result: "refused", reason: "out_of_page" }, { approvalId: "a55", result: "approved", selfApproved: false }]);
    expect((db.rpc.mock.calls[0][1] as { p_items: { approval_id: string }[] }).p_items.map((i) => i.approval_id)).toEqual(["a55"]);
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
