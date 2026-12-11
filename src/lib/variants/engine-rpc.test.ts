import { describe, expect, it } from "vitest";
import { inputSetHash } from "./differentiation";
import { MANDATORY_RULES, engineItem, qcPayload, runDifferentiationRound } from "./engine-rpc";
import type { QcResult } from "./qc";
import type { Snapshot } from "./profile";

const ok: QcResult = { outcome: "qc_text_pass", blocking: [], warnings: [], qcCodeVersion: "cp06-qc-1" };
const P = { platform: "telegram", language: "vi", audience: "", tone: "neutral", hook: "none", cta: "none", format: "plain", emoji: "none", hashtagsMax: 0, targetLength: null, mandatory: new Set<string>(), hardLimit: 4000, sensitiveEmojiNone: false } as unknown as Snapshot;

describe("engine-rpc", () => {
  it("emits complete mandatory coverage on a pass (never an empty result list)", () => {
    const q = qcPayload(ok, 2);
    expect(q.outcome).toBe("qc_text_pass");
    expect(q.results.map((r) => r.rule_id).sort()).toEqual([...MANDATORY_RULES].sort());
  });
  it("fail rows keep reason code, drop out-of-range segment index, dedupe", () => {
    const q = qcPayload({ ...ok, outcome: "qc_fail", blocking: [{ rule: "facts", code: "x", seq: 1 }, { rule: "facts", code: "x", seq: 1 }, { rule: "meta", code: "m", seq: 9 }] }, 2);
    expect(q.outcome).toBe("qc_fail");
    expect(q.results.filter((r) => r.result === "fail")).toEqual([{ rule_id: "facts", result: "fail", reason_code: "x", segment_seq: 1 }, { rule_id: "meta", result: "fail", reason_code: "m" }]);
    expect(q.results.some((r) => r.rule_id === "facts" && r.result === "pass")).toBe(false);
  });
  it("a skipped QC is not an item", () => { expect(() => qcPayload({ ...ok, outcome: "skipped" }, 1)).toThrow(); });
  it("engineItem strips hashtags/extra keys and carries the QC version", () => {
    const it = engineItem("o1", { output_id: "o1", segments: [{ field: "body", text: "t", break_after: false, intent: "assert", claim_ids: [] }], hashtags: ["#a"], emoji_used: false }, ok);
    expect(it.qc_code_version).toBe("cp06-qc-1");
    expect(JSON.stringify(it)).not.toContain("hashtags");
  });
  // SQL parity: tests/db/99m asserts the SAME vector against contentpilot_private.cv_diff_set_hash's formula.
  it("set hash parity vector with SQL format (channel:variant:revision:sha, platform then channel)", () => {
    const h = inputSetHash([
      { channelId: "c2", platform: "telegram", variantId: "v2", revision: 2, contentSha256: "b" },
      { channelId: "c1", platform: "discord", variantId: "v1", revision: 1, contentSha256: "a" },
    ]);
    expect(h).toBe("18326157aa07a0a124f46539c5c81ac2c5155db6a3abd0e13357f65663faae64");
  });
  it("runDifferentiationRound refuses when the DB set hash differs (no verdicts sent)", async () => {
    const calls: string[] = [];
    const rpc = async (name: string) => {
      calls.push(name);
      return { input_set_hash: "0".repeat(64), candidates: [{ channel_id: "c1", platform: "telegram", variant_id: "v1", revision: 1, content_sha256: "a", rendered_text: "Một bản tin.", headline: null, snapshot_id: "s1" }] };
    };
    await expect(runDifferentiationRound({ rpc, workspaceId: "w", hubId: "h", selectionId: "s", round: 1, profileOf: async () => P })).rejects.toThrow("set_hash_mismatch");
    expect(calls).toEqual(["get_differentiation_inputs"]);
  });
  it("sends pass/fail verdicts for exactly the DB set", async () => {
    const cand = { channel_id: "c1", platform: "telegram", variant_id: "v1", revision: 1, content_sha256: "a", rendered_text: "Một bản tin.", headline: null, snapshot_id: "s1" };
    const sent: Record<string, unknown>[] = [];
    const rpc = async (name: string, args: Record<string, unknown>) => {
      if (name === "get_differentiation_inputs") return { input_set_hash: inputSetHash([{ channelId: "c1", platform: "telegram", variantId: "v1", revision: 1, contentSha256: "a" }]), candidates: [cand] };
      sent.push(args); return { result: "recorded" };
    };
    await runDifferentiationRound({ rpc, workspaceId: "w", hubId: "h", selectionId: "s", round: 1, profileOf: async () => P });
    expect(sent[0].p_verdicts).toEqual([{ channel_id: "c1", result: "pass" }]);
  });
});
