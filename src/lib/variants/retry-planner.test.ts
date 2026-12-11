import { describe, expect, it } from "vitest";
import { MAX_BATCH_ATTEMPTS, MAX_VARIANT_ATTEMPTS } from "./batch";
import { planRetries, retryFeedback, type RetryRow } from "./retry-planner";

const row = (o: Partial<RetryRow> = {}): RetryRow => ({ channel_id: "c1", snapshot_id: "s1", platform: "facebook", compat_key: "k".repeat(64), attempt: 2, reason: "regenerate", outcome: "qc_fail", reason_code: null, failures: [], ...o });
const fake = (plan: RetryRow[], finalize: () => unknown = () => 0) => {
  const calls: { name: string; args: Record<string, unknown> }[] = [];
  const rpc = async (name: string, args: Record<string, unknown>) => {
    calls.push({ name, args });
    if (name === "get_retry_plan") return plan;
    if (name === "create_generation_batches") return 1;
    return finalize();
  };
  return { rpc, calls };
};
const languageOf = async () => "vi";

describe("retry planner", () => {
  it("separates the limits: 2 whole-batch attempts vs 3 variant attempts", () => {
    expect(MAX_BATCH_ATTEMPTS).toBe(2);
    expect(MAX_VARIANT_ATTEMPTS).toBe(3);
  });
  it("plans only DB-listed channels, grouped by attempt+reason, with the frozen compat key", async () => {
    const f = fake([row(), row({ channel_id: "c2", reason: "retry", outcome: "item_invalid" }), row({ channel_id: "c3", attempt: 3 })]);
    const r = await planRetries({ rpc: f.rpc, workspaceId: "w", hubId: "h", selectionId: "s", languageOf });
    const creates = f.calls.filter((c) => c.name === "create_generation_batches");
    expect(creates).toHaveLength(3);
    expect(creates.map((c) => [c.args.p_attempt, c.args.p_reason])).toEqual([[2, "regenerate"], [2, "retry"], [3, "regenerate"]]);
    expect((creates[0].args.p_channels as { compat_key: string }[])[0].compat_key).toBe("k".repeat(64));
    expect(r.outstanding).toBe(true);
    expect(f.calls.some((c) => c.name === "finalize_exhausted_channels")).toBe(false); // never finalise while something was just planned
  });
  it("skips rows without a frozen compat key or with an impossible attempt (no invented plan)", async () => {
    const f = fake([row({ compat_key: null as unknown as string }), row({ attempt: 4 as unknown as 2 })]);
    const r = await planRetries({ rpc: f.rpc, workspaceId: "w", hubId: "h", selectionId: "s", languageOf });
    expect(r.planned).toEqual([]);
    expect(f.calls.map((c) => c.name)).toEqual(["get_retry_plan", "finalize_exhausted_channels"]);
  });
  it("nothing to plan => finalises exhausted channels; outstanding call (CP620) => not ready, nothing terminalised", async () => {
    expect((await planRetries({ rpc: fake([], () => 2).rpc, workspaceId: "w", hubId: "h", selectionId: "s", languageOf })).finalized).toBe(2);
    const r = await planRetries({ rpc: fake([], () => { throw Object.assign(new Error("selection_not_ready"), { code: "CP620" }); }).rpc, workspaceId: "w", hubId: "h", selectionId: "s", languageOf });
    expect(r).toMatchObject({ outstanding: true, finalized: null });
  });
  it("other finalize errors propagate", async () => {
    await expect(planRetries({ rpc: fake([], () => { throw new Error("boom"); }).rpc, workspaceId: "w", hubId: "h", selectionId: "s", languageOf })).rejects.toThrow("boom");
  });
  it("never abandons (p_abandon false) and never carries text in the feedback", async () => {
    const f = fake([]);
    await planRetries({ rpc: f.rpc, workspaceId: "w", hubId: "h", selectionId: "s", languageOf });
    expect(f.calls[1].args.p_abandon).toBe(false);
    const fb = retryFeedback(row({ failures: [{ rule_id: "facts", reason_code: "unsupported_number", segment_seq: 2 }, { rule_id: "x_unknown", reason_code: null, segment_seq: null }] }));
    expect(fb.items).toEqual([
      expect.objectContaining({ rule: "facts", code: "unsupported_number", segment: 2 }),
      expect.objectContaining({ rule: "x_unknown", segment: null }),
    ]);
    expect(Object.keys(fb.items[0]).sort()).toEqual(["code", "hint", "rule", "segment"]); // no text field exists
  });
  it("missing/invalid output and differentiation failures get an output-level hint", () => {
    expect(retryFeedback(row({ outcome: "item_invalid", reason: "retry" })).items[0]).toMatchObject({ rule: "output", code: "item_invalid" });
    expect(retryFeedback(row({ reason_code: "insufficient_differentiation" })).items[0]).toMatchObject({ rule: "differentiation" });
  });
});
