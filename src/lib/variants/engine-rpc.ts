import type { Item } from "./batch";
import { QC_CODE_VERSION } from "./checks";
import { evaluateRound, inputSetHash, type Candidate } from "./differentiation";
import type { Snapshot } from "./profile";
import type { QcResult } from "./qc";

/**
 * TS -> engine-role RPC contract (CP06 §4.2/§4.4). Pure builders + one injected-`rpc` runner; no network, no model, no service role.
 * The DB re-validates shape, pinned facts, rule coverage and the set hash; an engine-supplied `pass` is NOT proof of semantic truth (D-13).
 */
export const MANDATORY_RULES = ["facts", "meta", "language", "emoji", "length_hard", "profile_conformance"] as const; // = SQL cv_qc_rules(cp06-qc-1, mandatory)

export type QcRow = { rule_id: string; result: "pass" | "fail"; reason_code?: string; segment_seq?: number };

/** Complete versioned rows: every blocking issue as a fail row, every mandatory rule without one as a pass row. `skipped` is not an item. */
export function qcPayload(qc: QcResult, segmentCount: number): { outcome: "qc_text_pass" | "qc_fail"; results: QcRow[] } {
  if (qc.outcome === "skipped") throw new Error("qc_skipped_is_not_an_item");
  const results: QcRow[] = [];
  const seen = new Set<string>();
  for (const b of qc.blocking) {
    const seq = b.seq !== undefined && b.seq >= 0 && b.seq < segmentCount ? b.seq : undefined; // never send an index the DB would refuse
    const key = `${b.rule}|${seq ?? ""}|${b.code}`;
    if (seen.has(key)) continue;
    seen.add(key);
    results.push({ rule_id: b.rule, result: "fail", reason_code: b.code.slice(0, 60), ...(seq === undefined ? {} : { segment_seq: seq }) });
  }
  for (const r of MANDATORY_RULES) if (!qc.blocking.some((b) => b.rule === r)) results.push({ rule_id: r, result: "pass" });
  return { outcome: results.some((r) => r.result === "fail") ? "qc_fail" : "qc_text_pass", results };
}

export function engineItem(outputId: string, item: Item, qc: QcResult, meta: { modelId?: string; promptHash?: string } = {}) {
  return {
    output_id: outputId, model_id: meta.modelId, prompt_hash: meta.promptHash, qc_code_version: qc.qcCodeVersion || QC_CODE_VERSION,
    segments: item.segments.map((s) => ({ field: s.field, text: s.text, break_after: s.break_after, intent: s.intent, claim_ids: s.claim_ids })),
    hashtags: item.hashtags, // QC-approved tags: the DB renders them once into rendered_text/content_sha256; never dropped
    qc: qcPayload(qc, item.segments.length),
  };
}

export type Rpc = (name: string, args: Record<string, unknown>) => Promise<unknown>;
type Inputs = { input_set_hash: string; candidates: { channel_id: string; platform: string; variant_id: string; revision: number; content_sha256: string; rendered_text: string; headline: string | null; snapshot_id: string }[] };

/**
 * One differentiation round over the PINNED set read from the DB (never a caller-assembled set). Refuses (throws) when the locally computed set hash
 * differs from the DB's, so a TS/SQL drift can never produce verdicts for a different set. `warn` verdicts record as pass (warn-only band, D-4).
 */
export async function runDifferentiationRound(a: { rpc: Rpc; workspaceId: string; hubId: string; selectionId: string; round: number; profileOf: (snapshotId: string) => Promise<Snapshot> }) {
  const inputs = (await a.rpc("get_differentiation_inputs", { p_workspace_id: a.workspaceId, p_hub_id: a.hubId, p_selection_id: a.selectionId })) as Inputs;
  const candidates: Candidate[] = [];
  for (const c of inputs.candidates) {
    candidates.push({ channelId: c.channel_id, platform: c.platform, variantId: c.variant_id, revision: c.revision, contentSha256: c.content_sha256, text: c.rendered_text, headline: c.headline ?? undefined, profile: await a.profileOf(c.snapshot_id) });
  }
  const local = evaluateRound(candidates);
  if (local.inputSetHash !== inputs.input_set_hash || inputSetHash(candidates) !== inputs.input_set_hash) throw new Error("set_hash_mismatch");
  return a.rpc("record_differentiation_round", {
    p_workspace_id: a.workspaceId, p_hub_id: a.hubId, p_selection_id: a.selectionId, p_round: a.round, p_input_set_hash: local.inputSetHash,
    p_verdicts: local.verdicts.map((v) => ({ channel_id: v.channelId, result: v.result === "fail" ? "fail" : "pass" })),
  });
}

/** No valid RSS/article image: durable skipped:no_image (engine RPC). No publish handoff exists on this path. */
export const recordNoImage = (rpc: Rpc, workspaceId: string, hubId: string, selectionId: string, channelId: string) =>
  rpc("record_no_image", { p_workspace_id: workspaceId, p_hub_id: hubId, p_selection_id: selectionId, p_channel_id: channelId });

/** Write-once pin of the feed item's RSS image URL (or null = no image) to an immutable source revision; a different value later is a CP602 conflict. */
export const pinSourceRssImage = (rpc: Rpc, workspaceId: string, hubId: string, storyId: string, revision: number, rssImageUrl: string | null) =>
  rpc("pin_source_rss_image", { p_workspace_id: workspaceId, p_hub_id: hubId, p_story_id: storyId, p_revision: revision, p_rss_image_url: rssImageUrl });
