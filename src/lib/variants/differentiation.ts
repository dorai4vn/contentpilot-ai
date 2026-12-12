import { effectiveHash, lengthBucket, type Snapshot } from "./profile";
import { fold } from "./checks";
import { sha256 } from "./claims";

/** CP06 §4.4: set-based, order-independent differentiation. Pure function of a SET of candidates; arrival order never matters. */
export const FLOORS = { jaccard: 0.95 } as const;
export const BAND = { frameEquality: 0.34, jaccard: 0.8 } as const; // warn-only until D-4 calibration

const STOP = new Set("va la cua cho voi cac nhung mot nay do da se co khong duoc trong tren duoi ve tu den ma thi nhu khi sau truoc vi the nhung hay hoac nen cung con dang".split(" "));
const words = (t: string) => fold(t).replace(/[^a-z0-9\s]/g, " ").split(/\s+/).filter(Boolean);
const contentSet = (t: string) => new Set(words(t).filter((w) => !STOP.has(w)));

export function jaccard(a: string, b: string): number {
  const A = contentSet(a), B = contentSet(b);
  if (!A.size && !B.size) return 1;
  let inter = 0;
  for (const w of A) if (B.has(w)) inter++;
  return inter / (A.size + B.size - inter);
}

/** Sentence skeleton: stopwords kept, numbers -> N, entity aliases -> E, other content words -> W. */
export function frames(text: string, aliases: readonly string[] = []): string[] {
  const al = new Set(aliases.map(fold));
  return text.split(/(?<=[.!?…])\s+|\n+/u).map((s) => words(s).map((w) => (STOP.has(w) ? w : /^\d+$/.test(w) ? "N" : al.has(w) ? "E" : "W")).join(" ")).filter(Boolean);
}
export const frameHash = (text: string, aliases: readonly string[] = []): string => sha256(frames(text, aliases).join("|"));

export function profileDistance(a: Snapshot, b: Snapshot): number {
  return (["hook", "cta", "tone", "audience", "format", "language", "emoji"] as const).filter((k) => a[k] !== b[k]).length + (lengthBucket(a.targetLength) !== lengthBucket(b.targetLength) ? 1 : 0);
}
export const meaningfullyDifferent = (a: Snapshot, b: Snapshot): boolean => profileDistance(a, b) >= 1 && effectiveHash(a) !== effectiveHash(b);

export type Candidate = { channelId: string; platform: string; variantId: string; revision: number; contentSha256: string; text: string; headline?: string; profile: Snapshot };
export type Verdict = { channelId: string; reference?: string; result: "pass" | "fail" | "warn"; code?: "insufficient_differentiation" | "differentiation_band" };

/**
 * Hash of the CURRENT candidate set: EXACT parity with SQL contentpilot_private.cv_diff_set_hash (sha256 hex of
 * `channel:variant:revision:content_sha256` joined by `|`, ordered by platform then channel id; plain code-unit order, ASCII ids).
 */
const cmp = (a: string, b: string): number => (a < b ? -1 : a > b ? 1 : 0);
export const inputSetHash = (cs: readonly Pick<Candidate, "channelId" | "platform" | "variantId" | "revision" | "contentSha256">[]): string =>
  sha256([...cs].sort((a, b) => cmp(a.platform, b.platform) || cmp(a.channelId, b.channelId)).map((c) => `${c.channelId}:${c.variantId}:${c.revision}:${c.contentSha256}`).join("|"));

export function evaluateRound(candidates: readonly Candidate[], aliases: readonly string[] = []): { inputSetHash: string; verdicts: Verdict[] } {
  const cs = [...candidates].sort((a, b) => cmp(a.platform, b.platform) || cmp(a.channelId, b.channelId));
  const verdicts = new Map<string, Verdict>(cs.map((c) => [c.channelId, { channelId: c.channelId, result: "pass" }]));
  for (let j = 1; j < cs.length; j++) for (let i = 0; i < j; i++) {
    const ref = cs[i], cur = cs[j];
    if (!meaningfullyDifferent(ref.profile, cur.profile)) continue; // profile_identical ⇒ exempt
    const v = verdicts.get(cur.channelId)!;
    const same = frameHash(ref.text, aliases) === frameHash(cur.text, aliases) || jaccard(ref.text, cur.text) >= FLOORS.jaccard
      || (!!ref.headline && !!cur.headline && words(ref.headline).join(" ") === words(cur.headline).join(" "));
    if (same) { verdicts.set(cur.channelId, { channelId: cur.channelId, reference: ref.channelId, result: "fail", code: "insufficient_differentiation" }); continue; }
    if (v.result === "pass") {
      const fr = frames(ref.text, aliases), fc = frames(cur.text, aliases);
      const eq = fc.length ? fc.filter((f) => fr.includes(f)).length / fc.length : 0;
      if (eq > BAND.frameEquality || jaccard(ref.text, cur.text) > BAND.jaccard) verdicts.set(cur.channelId, { channelId: cur.channelId, reference: ref.channelId, result: "warn", code: "differentiation_band" });
    }
  }
  return { inputSetHash: inputSetHash(cs), verdicts: cs.map((c) => verdicts.get(c.channelId)!) };
}

export type ChannelState = "qc_text_pass" | "qc_fail" | "skipped" | "incomplete" | "pending";
/** A round runs only when every channel is terminal; ambiguous/incomplete channels are excluded, not waited for. */
export const roundReady = (states: readonly { state: ChannelState; attemptsExhausted?: boolean }[]): boolean =>
  states.every((s) => s.state === "qc_text_pass" || s.state === "skipped" || s.state === "incomplete" || (s.state === "qc_fail" && s.attemptsExhausted === true));
