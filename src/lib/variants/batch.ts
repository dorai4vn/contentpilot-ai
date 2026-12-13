import { z } from "zod";

/** CP06 §4.1–§4.3: strict claim-linked output envelope, batch mapper and bounded regenerate caps. Pure. */

export const MAX_BATCH = 10; // D-9 (K)
export const MAX_SEGMENTS = 40;
export const MAX_SEGMENT_CHARS = 600;
export const MAX_RENDERED_CHARS = 4000;
const FIELDS = ["headline", "body", "cta"] as const;
const INTENTS = ["assert", "attribute", "question", "rhetoric", "cta"] as const;

/** Hashtag contract (SQL parity: cv_item_problem in 20261211240000): '#' + 1..59 chars, none of '#', whitespace or invisible separators. */
export const HASHTAG_RE = /^#[^#\s\u00a0\u1680\u2000-\u200f\u2028-\u202f\u205f-\u2064\u3000\ufeff]{1,59}$/u;
export const normTag = (t: string): string => t.normalize("NFC").toLowerCase();

export const segmentSchema = z.strictObject({
  field: z.enum(FIELDS), text: z.string().min(1).max(MAX_SEGMENT_CHARS), break_after: z.boolean(),
  intent: z.enum(INTENTS), claim_ids: z.array(z.string().regex(/^f_[0-9a-f]{16}$/)).max(MAX_SEGMENTS),
});
export const itemSchema = z.strictObject({
  output_id: z.string().min(1).max(8), segments: z.array(segmentSchema).min(1).max(MAX_SEGMENTS),
  hashtags: z.array(z.string().regex(HASHTAG_RE)).max(30).refine((t) => new Set(t.map(normTag)).size === t.length), emoji_used: z.boolean(),
});
export type Segment = z.infer<typeof segmentSchema>;
export type Item = z.infer<typeof itemSchema>;

/** The engine, not the model, joins segments: newline where break_after, else a space. */
export function renderText(segments: readonly Segment[]): string {
  return segments.reduce((acc, s, i) => acc + s.text + (i === segments.length - 1 ? "" : s.break_after ? "\n" : " "), "");
}

/** Final publishable text: segments, then the hashtags exactly once on their own last line (SQL cv_render_final). Length/QC/hash all see this text. */
export function renderPublishable(item: Pick<Item, "segments" | "hashtags">): string {
  return renderText(item.segments) + (item.hashtags.length ? "\n" + item.hashtags.join(" ") : "");
}

export const maxOutputTokens = (channels: number): number => Math.min(6000, 500 * channels + 200);

/** Opaque ids o1..oK assigned over SORTED channel ids (never model order). */
export function buildOutputMap(channelIds: readonly string[]): Record<string, string> {
  if (channelIds.length === 0 || channelIds.length > MAX_BATCH) throw new Error("batch_size");
  return Object.fromEntries([...channelIds].sort().map((c, i) => [`o${i + 1}`, c]));
}

export type ItemResult =
  | { kind: "ok"; channelId: string; item: Item; rendered: string }
  | { kind: "item_invalid"; channelId: string; reason: "malformed_item" }
  | { kind: "missing_output"; channelId: string };
export type BatchResult =
  | { kind: "batch_rejected"; reason: "not_json" | "envelope" | "refusal" | "truncated" | "too_many_outputs" | "duplicate_id" | "unknown_id" | "bad_item_identity"; channels: string[] }
  | { kind: "mapped"; items: ItemResult[] };

/** Envelope → identity → missing → per-item schema, in that order (§4.2). Untrusted mapping ⇒ whole batch rejected. */
export function mapBatchOutput(raw: { text: string | null; refusal?: boolean; finishReason?: string }, outputMap: Record<string, string>): BatchResult {
  const all = Object.values(outputMap).sort();
  const reject = (reason: Extract<BatchResult, { kind: "batch_rejected" }>["reason"]): BatchResult => ({ kind: "batch_rejected", reason, channels: all });
  if (raw.refusal) return reject("refusal");
  if (raw.finishReason === "length") return reject("truncated");
  let json: unknown;
  try { json = JSON.parse(raw.text ?? ""); } catch { return reject("not_json"); }
  const env = z.strictObject({ outputs: z.array(z.unknown()) }).safeParse(json);
  if (!env.success) return reject("envelope");
  if (env.data.outputs.length > Object.keys(outputMap).length) return reject("too_many_outputs");
  const ids: string[] = [];
  for (const o of env.data.outputs) {
    const id = o && typeof o === "object" && !Array.isArray(o) ? (o as Record<string, unknown>).output_id : undefined;
    if (typeof id !== "string") return reject("bad_item_identity");
    ids.push(id);
  }
  if (new Set(ids).size !== ids.length) return reject("duplicate_id");
  if (ids.some((id) => !Object.hasOwn(outputMap, id))) return reject("unknown_id");
  const items: ItemResult[] = env.data.outputs.map((o, i) => {
    const channelId = outputMap[ids[i]];
    const p = itemSchema.safeParse(o);
    if (!p.success) return { kind: "item_invalid", channelId, reason: "malformed_item" };
    const rendered = renderPublishable(p.data);
    if (rendered.length > MAX_RENDERED_CHARS || p.data.segments.filter((s) => s.field === "headline").length > 1) return { kind: "item_invalid", channelId, reason: "malformed_item" };
    return { kind: "ok", channelId, item: p.data, rendered };
  });
  const got = new Set(ids);
  for (const [id, channelId] of Object.entries(outputMap).sort()) if (!got.has(id)) items.push({ kind: "missing_output", channelId });
  return { kind: "mapped", items };
}

/** Per-selection call ceiling: 2·B + max(1, ceil(0.3·C)) (§4.3). */
export const selectionCallCap = (initialBatches: number, channels: number): number => 2 * initialBatches + Math.max(1, Math.ceil(0.3 * channels));
export const MAX_BATCH_ATTEMPTS = 2;
export const MAX_VARIANT_ATTEMPTS = 3; // 1 initial + 2 regenerations

export type RegenState = { batchAttempts: number; variantAttempt: number; selectionCalls: number; cap: number; ambiguous?: boolean };
/** Ambiguous calls are never auto-resent; exhausted caps never loop. */
export function mayRegenerate(s: RegenState): { ok: true } | { ok: false; reason: "ambiguous" | "batch_attempts" | "variant_attempts" | "selection_cap" } {
  if (s.ambiguous) return { ok: false, reason: "ambiguous" };
  if (s.batchAttempts >= MAX_BATCH_ATTEMPTS) return { ok: false, reason: "batch_attempts" };
  if (s.variantAttempt >= MAX_VARIANT_ATTEMPTS) return { ok: false, reason: "variant_attempts" };
  if (s.selectionCalls >= s.cap) return { ok: false, reason: "selection_cap" };
  return { ok: true };
}
