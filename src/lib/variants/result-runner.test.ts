import { describe, expect, it } from "vitest";
import { runGenerationResult } from "./result-runner";
import { claims, facts, id, registryRow } from "./fixtures";

const U = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
const [WS, HUB, BATCH, TOK, SEL, STORY_ID, C1, C2, S1, S2, PROF] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11].map(U);
const layer = { scope: "hub", profile_id: PROF, revision: 1, rules_hash: "h", rules: { schema: 1, fields: { language: { value: "vi", mandatory: false, enabled: true } } } };
const inputs = (over: Record<string, unknown> = {}) => ({
  batch_id: BATCH, selection_id: SEL, story_id: STORY_ID, platform: "telegram", qc_code_version: "cp06-qc-1",
  outputs: [{ output_id: "o1", channel_id: C1, snapshot_id: S1 }, { output_id: "o2", channel_id: C2, snapshot_id: S2 }],
  registries: [registryRow],
  facts: facts.map((f) => ({ fact_id: f.factId, claim_sha256: f.claimSha256, conflict: f.claim === claims.denied, claim: f.claim })),
  profiles: [{ snapshot_id: S1, platform: "telegram", layers: [layer] }, { snapshot_id: S2, platform: "telegram", layers: [layer] }],
  ...over,
});
const out = (output_id: string, text: string, claim_ids: string[]) => ({ output_id, segments: [{ field: "body", text, break_after: false, intent: "assert", claim_ids }], hashtags: [], emoji_used: false });
const env = (...o: unknown[]) => ({ text: JSON.stringify({ outputs: o }) });
const GOOD = "FC Alpha thắng Beta United 2-1 trong trận đấu tối qua.";

function run(response: { text: string | null; refusal?: boolean }, inp: unknown = inputs(), usage: number | null = 1234) {
  const calls: { name: string; args: Record<string, unknown> }[] = [];
  const rpc = async (name: string, args: Record<string, unknown>) => { calls.push({ name, args }); return name === "get_settled_result" ? null : name === "get_generation_inputs" ? inp : { result: "settled" }; };
  return { calls, done: runGenerationResult({ rpc, workspaceId: WS, hubId: HUB, batchId: BATCH, claimToken: TOK, usage, response }) };
}
const result = (calls: { name: string; args: Record<string, unknown> }[]) => calls.find((c) => c.name === "record_generation_result")!.args;
type Item = { output_id: string; kind?: string; qc?: { outcome: string; results: { rule_id: string; result: string; reason_code?: string }[] } };

describe("runGenerationResult", () => {
  it("valid output: real parser + QC pass, settles with the claim token and usage; reads only via the scoped RPC", async () => {
    const { calls, done } = run(env(out("o1", GOOD, [id("result")])));
    await done;
    expect(calls.map((c) => c.name)).toEqual(["get_settled_result", "get_generation_inputs", "record_generation_result"]);
    expect(calls[1].args).toEqual({ p_workspace_id: WS, p_hub_id: HUB, p_batch_id: BATCH, p_claim_token: TOK });
    const a = result(calls);
    expect([a.p_claim_token, a.p_usage, a.p_batch_id]).toEqual([TOK, 1234, BATCH]);
    expect(a.p_response_hash).toMatch(/^[0-9a-f]{64}$/);
    const items = (a.p_result as { items: Item[] }).items;
    expect(items).toHaveLength(1); // o2 missing: no row, the DB records `incomplete`
    expect(items[0].qc?.outcome).toBe("qc_text_pass");
    expect(items[0].qc?.results.map((r) => r.rule_id).sort()).toEqual(["facts", "emoji", "language", "length_hard", "meta", "profile_conformance"].sort());
  });

  it("actual QC failure (wrong score) is still settled, as qc_fail with a facts fail row", async () => {
    const { calls, done } = run(env(out("o1", "FC Alpha thắng Beta United 5-0 trong trận đấu tối qua.", [id("result")])), inputs(), null);
    await done;
    const a = result(calls);
    expect(a.p_usage).toBeNull(); // unknown usage is passed as unknown, never 0
    const it = (a.p_result as { items: Item[] }).items[0];
    expect(it.qc?.outcome).toBe("qc_fail");
    expect(it.qc?.results.some((r) => r.rule_id === "facts" && r.result === "fail")).toBe(true);
  });

  it("model-forged claim id (not pinned) and a pinned CONFLICTING fact are QC failures, never passes", async () => {
    const { calls, done } = run(env(out("o1", GOOD, ["f_0000000000000000"]), out("o2", "Văn Huy không chuyển sang Gamma City.", [id("denied")])));
    await done;
    const items = (result(calls).p_result as { items: Item[] }).items;
    expect(items.every((i) => i.qc?.outcome === "qc_fail")).toBe(true);
  });

  it("invalid item -> item_invalid row; unknown output id -> whole batch rejected (no items); refusal/not JSON -> batch_rejected", async () => {
    let r = run(env(out("o1", GOOD, [id("result")]), { output_id: "o2", segments: [] }));
    await r.done;
    expect(result(r.calls).p_result).toEqual({ kind: "mapped", items: [expect.objectContaining({ output_id: "o1" }), { output_id: "o2", kind: "item_invalid" }] });
    for (const resp of [env(out("o9", GOOD, [id("result")])), { text: null, refusal: true }, { text: "not json" }]) {
      r = run(resp);
      await r.done;
      expect(result(r.calls).p_result).toEqual({ kind: "batch_rejected" });
      expect(result(r.calls).p_usage).toBe(1234); // usage incurred is always settled
    }
  });

  it("unusable pinned read AFTER a successful engine read: usage is settled as batch_rejected (never stranded in sent), then it throws", async () => {
    const bad = [inputs({ batch_id: U(99) }), inputs({ outputs: [{ output_id: "o1", channel_id: C1, snapshot_id: S1 }, { output_id: "o2", channel_id: C1, snapshot_id: S1 }] }),
      inputs({ qc_code_version: "other" }), { nope: true }];
    for (const inp of bad) {
      const r = run(env(out("o1", GOOD, [id("result")])), inp);
      await expect(r.done).rejects.toThrow(/_settled$/);
      expect(r.calls.map((c) => c.name)).toEqual(["get_settled_result", "get_generation_inputs", "record_generation_result"]);
      expect(result(r.calls).p_result).toEqual({ kind: "batch_rejected" });
      expect(result(r.calls).p_usage).toBe(1234);
    }
  });

  it("a failed engine read (claim mismatch / DB refusal) settles nothing", async () => {
    const calls: string[] = [];
    const rpc = async (name: string) => { calls.push(name); if (name === "get_settled_result") return null; throw new Error("claim_mismatch"); };
    await expect(runGenerationResult({ rpc, workspaceId: WS, hubId: HUB, batchId: BATCH, claimToken: TOK, usage: 1, response: env() })).rejects.toThrow("claim_mismatch");
    expect(calls).toEqual(["get_settled_result", "get_generation_inputs"]);
  });

  it("exact retry is deterministic: same response + usage give the identical settle payload and response hash (DB replays; no model call here)", async () => {
    const r1 = run(env(out("o1", GOOD, [id("result")]))); await r1.done;
    const r2 = run(env(out("o1", GOOD, [id("result")]))); await r2.done;
    expect(result(r2.calls)).toEqual(result(r1.calls));
    const r3 = run(env(out("o1", GOOD + " ", [id("result")]))); await r3.done;
    expect(result(r3.calls).p_response_hash).not.toBe(result(r1.calls).p_response_hash); // changed response => different identity => DB CP614
  });

  it("a channel whose snapshot is not in the pinned profiles fails closed (item_invalid, no QC verdict invented)", async () => {
    const { calls, done } = run(env(out("o1", GOOD, [id("result")])), inputs({ profiles: [] }));
    await done;
    expect((result(calls).p_result as { items: Item[] }).items).toEqual([{ output_id: "o1", kind: "item_invalid" }]);
  });

  it("settled batch: stored replay is returned WITHOUT reading inputs, running QC or settling; changed identity errors propagate (fail closed)", async () => {
    const calls: string[] = [];
    const stored = { result: "settled", kind: "mapped", revisions: 1, replayed: true };
    const rpc = async (name: string) => { calls.push(name); return stored; };
    // qc_version mismatch would normally batch_reject: replay must not depend on current code
    expect(await runGenerationResult({ rpc, workspaceId: WS, hubId: HUB, batchId: BATCH, claimToken: TOK, usage: 1, response: env(out("o1", GOOD, [id("result")])) })).toEqual(stored);
    expect(calls).toEqual(["get_settled_result"]);
    const conflict = async () => { throw Object.assign(new Error("response_conflict"), { code: "CP614" }); };
    await expect(runGenerationResult({ rpc: conflict, workspaceId: WS, hubId: HUB, batchId: BATCH, claimToken: TOK, usage: 2, response: env() })).rejects.toThrow("response_conflict");
  });

  it("D-13: no / ambiguous / malformed pinned registry settles batch_rejected (usage still settled, no QC, no names invented from claims)", async () => {
    for (const registries of [[], [registryRow, { ...registryRow, id: U(99) }], [{ ...registryRow, entities: [] }]]) {
      const { calls, done } = run(env(out("o1", GOOD, [id("result")])), inputs({ registries }));
      await expect(done).rejects.toThrow("registry_unresolved_settled");
      expect(result(calls).p_result).toEqual({ kind: "batch_rejected" });
      expect(result(calls).p_usage).toBe(1234);
    }
  });

  it("D-13: entities come from the registry, not from claims: a pinned claim naming an entity absent from the registry is rejected (batch_rejected), never qc_text_pass", async () => {
    const reg = { ...registryRow, entities: registryRow.entities.filter((e) => e.id !== "beta") };
    const { calls, done } = run(env(out("o1", GOOD, [id("result")])), inputs({ registries: [reg] }));
    await expect(done).rejects.toThrow("pinned_fact_invalid_settled");
    expect(result(calls).p_result).toEqual({ kind: "batch_rejected" });
  });

  it("pinned fact whose subject is not a registry entity, or whose hash does not match its claim, settles batch_rejected and throws", async () => {
    const bad = (mut: (f: ReturnType<typeof inputs>["facts"][number]) => void) => { const inp = inputs(); mut(inp.facts[0]); return inp; };
    for (const inp of [
      bad((f) => { f.claim = { ...f.claim, subject: "ghost" }; }),
      bad((f) => { f.claim_sha256 = "0".repeat(64); }),
    ]) {
      const r = run(env(out("o1", GOOD, [id("result")])), inp);
      await expect(r.done).rejects.toThrow(/pinned_fact_invalid_settled$/);
      expect((result(r.calls).p_result as { kind: string }).kind).toBe("batch_rejected");
    }
  });

  it("lead: a post that links a pinned fact only on a rhetoric segment (no news expressed) fails with lead_claim_missing; expressing a pinned fact passes", async () => {
    const rhetoric = { output_id: "o1", segments: [{ field: "body", text: "Cuối tuần này sẽ rất hấp dẫn!", break_after: false, intent: "rhetoric", claim_ids: [id("result")] }], hashtags: [], emoji_used: false };
    const { calls, done } = run(env(rhetoric, out("o2", GOOD, [id("result")])));
    await done;
    const items = (result(calls).p_result as { items: (Item & { qc?: { results: { rule_id: string; result: string; reason_code?: string }[] } })[] }).items;
    expect(items[0].qc?.outcome).toBe("qc_fail");
    expect(items[0].qc?.results.some((r) => r.rule_id === "facts" && r.reason_code === "lead_claim_missing")).toBe(true);
    expect(items[1].qc?.outcome).toBe("qc_text_pass");
  });

  it("sensitive topic (isolated list on the output text): any emoji is a blocking emoji failure with the system_rule reason, whatever the profile says", async () => {
    const { calls, done } = run(env(out("o1", "FC Alpha thắng Beta United 2-1 sau khi cầu thủ qua đời 😢.", [id("result")])));
    await done;
    const it = (result(calls).p_result as { items: (Item & { qc?: { results: { rule_id: string; reason_code?: string }[] } })[] }).items[0];
    expect(it.qc?.outcome).toBe("qc_fail");
    expect(it.qc?.results.some((r) => r.rule_id === "emoji" && r.reason_code === "system_rule:sensitive_topic_no_emoji")).toBe(true);
  });
});
