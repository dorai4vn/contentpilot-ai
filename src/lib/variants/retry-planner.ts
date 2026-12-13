import type { Platform } from "@/lib/content-profiles/types";
import type { Rpc } from "./engine-rpc";
import { isSupportedLanguage } from "./profile";
import { profileFromLayers } from "./result-runner";

/**
 * Isolated retry planner (design §4.3). Everything it plans comes from the DB (`get_retry_plan`): which channels may be retried, their frozen compat key,
 * the next attempt number and the latest QC reason codes. The DB re-enforces every cap (batch 2 whole-batch failures, variant 3 attempts, selection call cap,
 * never call_ambiguous, never a passing variant). No model call and no text here: feedback carries codes + segment indices + style-neutral hints only.
 */
export type RetryRow = {
  channel_id: string; snapshot_id: string; platform: string; compat_key: string; attempt: 2 | 3; reason: "regenerate" | "retry";
  layers: Parameters<typeof profileFromLayers>[0];
  outcome: string; reason_code: string | null; failures: { rule_id: string; reason_code: string | null; segment_seq: number | null }[];
};

/** Style-neutral hints per QC rule: never the rejected text, never source text, never a prose template. */
const HINTS: Record<string, string> = {
  facts: "Chỉ nêu những gì có trong các sự kiện đã cho; không thêm số liệu, tên hay kết quả mới.",
  meta: "Bỏ nội dung nói về chính quá trình viết (ghi chú, nhãn, lời giải thích ngoài bài).",
  language: "Viết hoàn toàn bằng ngôn ngữ của kênh.",
  emoji: "Tuân thủ chế độ emoji của kênh.",
  length_hard: "Rút gọn trong giới hạn độ dài tối đa của kênh.",
  profile_conformance: "Khớp các trường bắt buộc của hồ sơ nội dung (hook, CTA, độ dài).",
  differentiation: "Diễn đạt khác hẳn các kênh khác về cấu trúc câu và cách mở bài.",
};
const GENERIC = "Viết lại đúng các sự kiện đã cho, tuân thủ hồ sơ của kênh.";

export type RetryFeedback = { channelId: string; attempt: number; items: { rule: string; code: string | null; segment: number | null; hint: string }[] };

export function retryFeedback(r: RetryRow): RetryFeedback {
  const items = r.failures.map((f) => ({ rule: f.rule_id, code: f.reason_code, segment: f.segment_seq, hint: HINTS[f.rule_id] ?? GENERIC }));
  // item_invalid / missing_output / insufficient_differentiation carry no QC rows: map the outcome reason instead
  if (items.length === 0) {
    const rule = r.reason_code === "insufficient_differentiation" ? "differentiation" : "output";
    items.push({ rule, code: r.reason_code ?? r.outcome, segment: null, hint: HINTS[rule] ?? "Trả đúng một mục theo schema cho kênh này." });
  }
  return { channelId: r.channel_id, attempt: r.attempt, items };
}

/** Language of the DB-pinned snapshot; null (=> row skipped) when the layers do not resolve or the language is unsupported. */
function languageOf(r: RetryRow): string | null {
  try {
    const snap = profileFromLayers(r.layers, r.platform as Platform);
    return isSupportedLanguage(snap) ? snap.language : null;
  } catch { return null; }
}

export type PlannedGroup = { attempt: 2 | 3; reason: "regenerate" | "retry"; channelIds: string[]; batches: number };
export type RetryPlanResult = { planned: PlannedGroup[]; feedback: RetryFeedback[]; outstanding: boolean; finalized: number | null; skipped: number };

const hasCode = (e: unknown, code: string) => `${(e as { code?: unknown })?.code ?? ""} ${(e as { message?: unknown })?.message ?? ""}`.includes(code);

/**
 * One planning pass for a selection. The channel language is resolved from the DB-pinned CP05 layers of each row's frozen snapshot (never from the caller); an unresolvable or unsupported profile is skipped, never planned.
 * Finalisation (exhausted channels => skipped) runs only when nothing is left to plan, and never while a call is outstanding (DB: CP620).
 */
export async function planRetries(a: { rpc: Rpc; workspaceId: string; hubId: string; selectionId: string }): Promise<RetryPlanResult> {
  const scope = { p_workspace_id: a.workspaceId, p_hub_id: a.hubId, p_selection_id: a.selectionId };
  const rows = (await a.rpc("get_retry_plan", scope)) as RetryRow[];
  if (!Array.isArray(rows)) throw new Error("retry_plan_malformed");
  const groups = new Map<string, RetryRow[]>();
  let skipped = 0; // eligible rows we refuse to plan (bad key/attempt/pinned profile): reported so callers never read it as "nothing to retry"
  for (const r of rows) {
    if (r.compat_key == null || (r.attempt !== 2 && r.attempt !== 3)) { skipped++; continue; } // never invent a key/attempt
    if (!languageOf(r)) { skipped++; continue; } // unresolvable/unsupported pinned profile: fail closed
    const k = `${r.attempt}|${r.reason}`;
    groups.set(k, [...(groups.get(k) ?? []), r]);
  }
  const planned: PlannedGroup[] = [];
  const feedback: RetryFeedback[] = [];
  let capHit = false; // call cap reached mid-pass: later chunks are NOT planned (the DB refuses them); finalize_exhausted_channels terminalises them as budget_exhausted next pass
  for (const [, g] of [...groups].sort(([x], [y]) => (x < y ? -1 : 1))) {
    // Plan in chunks of K=10 per (platform, compat_key), sorted by channel id: each chunk is exactly one batch, so a cap with only PARTIAL headroom still
    // authorises the chunks that fit instead of the whole group being refused (CP611). The DB remains the only authority on the cap.
    const byBatch = new Map<string, RetryRow[]>();
    for (const r of [...g].sort((x, y) => (x.channel_id < y.channel_id ? -1 : 1))) byBatch.set(`${r.platform}|${r.compat_key}`, [...(byBatch.get(`${r.platform}|${r.compat_key}`) ?? []), r]);
    const done: RetryRow[] = [];
    let batches = 0;
    for (const [, rows2] of byBatch) {
      for (let i = 0; i < rows2.length && !capHit; i += 10) {
        const chunk = rows2.slice(i, i + 10);
        try {
          batches += (await a.rpc("create_generation_batches", { ...scope, p_channels: chunk.map((r) => ({ channel_id: r.channel_id, compat_key: r.compat_key, language: languageOf(r)! })), p_reason: g[0].reason, p_attempt: g[0].attempt })) as number;
          done.push(...chunk);
        } catch (e) {
          if (!hasCode(e, "CP611")) throw e;
          capHit = true;
        }
      }
    }
    if (done.length === 0) { skipped += g.length; continue; } // eligible but the cap refused everything: reported, never read as "nothing to retry"
    planned.push({ attempt: g[0].attempt, reason: g[0].reason, channelIds: done.map((r) => r.channel_id), batches });
    feedback.push(...done.map(retryFeedback));
  }
  if (planned.length > 0) return { planned, feedback, outstanding: true, finalized: null, skipped };
  try {
    return { planned, feedback, outstanding: skipped > 0, finalized: (await a.rpc("finalize_exhausted_channels", { ...scope, p_abandon: false })) as number, skipped };
  } catch (e) {
    if (hasCode(e, "CP620")) return { planned, feedback, outstanding: true, finalized: null, skipped }; // a call is still outstanding: not ready, nothing terminalised
    throw e;
  }
}
