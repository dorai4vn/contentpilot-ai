import type { Claim, Fact, Stage } from "./claims";
import { STAGES } from "./claims";
import type { Segment } from "./batch";

/**
 * CP06 §2.3 deterministic claim-to-text checks C1–C11 for Vietnamese football copy. Lexical/structural, NOT semantic proof and NOT
 * fact-checking (§2.3.5): style is free, factual segments are claim-linked. Detector lists below are DETECTORS (versioned data under
 * QC_CODE_VERSION), seeded small and unverified (design Appendix B); they never constrain how the AI writes.
 */
export const QC_CODE_VERSION = "cp06-qc-1";

export type Entity = { id: string; kind: "team" | "person" | "competition"; aliases: string[] };
export type CheckContext = {
  entities: readonly Entity[];
  /** Selection-pinned facts only (§3.1). */
  facts: ReadonlyMap<string, Fact>;
  conflicts: ReadonlySet<string>;
  /** Source outlet names of the pinned revisions (valid attribution parties). */
  outlets: readonly string[];
  leadFactId: string | null;
  /** Alternative lead set: the post must express at least one of these (used by the runner: any pinned non-conflicting fact). */
  leadFactIds?: readonly string[];
};
export type Violation = { seq: number; code: string; claimId?: string };

export const fold = (s: string): string =>
  s.normalize("NFKC").replace(/[\u0000-\u001f\u007f​-‍⁠﻿]/g, "").normalize("NFD").replace(/\p{M}/gu, "").replace(/đ/g, "d").replace(/Đ/g, "D").toLowerCase();
const norm = (s: string) => s.normalize("NFKC").replace(/[\u0000-\u001f\u007f​-‍⁠﻿]/g, "");

// ---- detector lists (folded, no diacritics) ----
const EVENT_VERB = /\b(ghi ban|thang|thua|hoa|ky hop dong|ky|gia nhap|dam phan|thuong luong|roi|tro lai|chan thuong|treo gio|bo nhiem|sa thai|nhan the|danh bai|vuot qua|ha guc|ra mat|chia tay|dong y|hoan tat)\b/;
/** Event verbs that need a predicate able to support them (link-laundering guard). Detector, not semantics. */
const TRANSFER_EVENT = /\b(ky hop dong|gia nhap|dam phan|thuong luong|chia tay|hoan tat|dong y|ra mat|bo nhiem|sa thai)\b/;
const MATCH_EVENT = /\b(ghi ban|danh bai|vuot qua|ha guc|thua|nhan the)\b/;
const TRANSFER_PRED = new Set(["transfer_status", "transfer_fee", "contract_length", "appointment"]);
const MATCH_PRED = new Set(["match_result", "availability"]);
const REPORT_VERB = /\b(cho biet|xac nhan|tiet lo|thong bao|noi rang|tuyen bo|phat bieu|khang dinh)\b/;
const ATTRIB_CUE = /(?<!tiep )\btheo\b(?! doi)|\b(nguon tin|tin don)\b|\b(cho biet|xac nhan|tiet lo|thong bao)\b/;
const ANON_CUE = /\b(nguon tin|tin don|nghe noi)\b/;
const DEFINITIVE = /\b(chinh thuc|chac chan|da gia nhap|da ky|ky xong|hoan tat|khong con nghi ngo|da xong)\b/;
const NOT_YET_OFFICIAL = /\bchua (co )?(thong bao |xac nhan |cong bo )?chinh thuc\b/;
const HEDGE = /\b(tin don|nguon tin|nghe noi|co the|du kien|chua xac nhan|duoc cho la|dang dam phan|dang thuong luong|cho biet|tiet lo|noi rang)\b|(?<!tiep )\btheo\b(?! doi)|\bchua (co )?(thong bao|xac nhan|chinh thuc)/;
const HEDGE_ON_STATED = /\b(tin don|nghe noi|chua xac nhan|duoc cho la|co the la)\b/;
const NEGATION = /\b(khong|chua|phu nhan|bac bo)\s+(co\s+)?((\w+\s+){0,1}(ghi ban|thang|thua|ky|gia nhap|dam phan|roi|chan thuong|bi treo gio|tro lai))\b|\b(phu nhan|bac bo)\b/;
const CAUSAL = /\b(vi the|vi vay|boi vi|keo theo|dan den|nguyen nhan|nho do|sau khi)\b/;
const SUPERLATIVE = /\b(nhat mua|lan dau|ky luc|chua tung|lich su|nhat the gioi|nhat tat ca)\b/;
const PERSONA = /\b(minh vua xem|minh da xem|toi vua xem|truc tiep tai san|co mat tai san|ca san|cdv|nguoi ham mo (da|deu)|fan (da|deu))\b/;
const WINNER = /\b(thang|danh bai|vuot qua|ha guc|ha)\b/;
const LOSER = /\bthua\b/;
const DRAW = /\bhoa\b/;
const STAGE_CUES: [Stage, RegExp][] = [
  ["completed", /\b(da gia nhap|da ky|ky xong|hoan tat|chinh thuc (gia nhap|ra mat|ky)|ra mat)\b/],
  ["medical", /\bkiem tra y te\b/],
  ["agreed", /\b(dong y|thoa thuan|nhat tri)\b/],
  ["talks", /\b(dam phan|thuong luong)\b/],
  ["interest", /\b(quan tam|theo doi)\b/],
];
const UNIT_MAP: Record<string, string> = { euro: "eur", eur: "eur", "€": "eur", usd: "usd", "$": "usd", "do la": "usd", gbp: "gbp", "£": "gbp", bang: "gbp", dong: "vnd", vnd: "vnd", thang: "months", tuan: "weeks", ngay: "days", nam: "years", phut: "minutes", ban: "goals" };
const MULT: Record<string, number> = { ty: 1e9, bn: 1e9, trieu: 1e6, m: 1e6, nghin: 1e3, ngan: 1e3, k: 1e3 };
const WORDNUM: Record<string, number> = { mot: 1, hai: 2, ba: 3, bon: 4, nam: 5, sau: 6, bay: 7, tam: 8, chin: 9, muoi: 10 };

// ---- parsing helpers ----
const GROUPED = /^\d{1,3}(?:[.,]\d{3})+$/;
const toNum = (raw: string) => Number(GROUPED.test(raw) ? raw.replace(/[.,]/g, "") : raw.replace(",", "."));

type Literal = { value: number; unit: string | null; index: number };
/** Format normalization only (no conversion/rounding): "50 triệu euro" = "€50m" = "năm mươi triệu euro". */
/** Number words are rewritten only when followed by a unit/multiplier, so "hai bên" never becomes 2. Idempotent; mentions and literals must be indexed on THIS text. */
export function rewriteNumberWords(folded: string): string {
  const unitAlt = [...Object.keys(UNIT_MAP), ...Object.keys(MULT)].filter((k) => /^\w[\w ]*$/.test(k)).join("|");
  const words = Object.keys(WORDNUM).join("|");
  return folded.replace(new RegExp(`\\b(${words})(?:\\s+muoi(?:\\s+(${words}))?)?(?=\\s+(?:${unitAlt})\\b)`, "g"), (m, a: string, b?: string) => {
    if (!/muoi/.test(m) || a === "muoi") return String(WORDNUM[a]);
    return String(WORDNUM[a] * 10 + (b ? WORDNUM[b] : 0));
  });
}
export function parseLiterals(folded: string): Literal[] {
  const text = rewriteNumberWords(folded);
  const out: Literal[] = [];
  const re = new RegExp(`([€$£])?\\s*(\\d+(?:[.,]\\d+)*)\\s*(ty|bn|trieu|nghin|ngan|k|m)?(?![a-z])\\s*(euro|eur|usd|do la|gbp|bang|dong|vnd|thang|tuan|ngay|nam|phut|ban|[€$£])?`, "g");
  for (const m of text.matchAll(re)) {
    const unitKey = m[4] ?? m[1] ?? null;
    out.push({ value: toNum(m[2]) * (m[3] ? MULT[m[3]] : 1), unit: unitKey ? UNIT_MAP[unitKey] ?? null : null, index: m.index! });
  }
  return out;
}

type Mention = { id: string; start: number; end: number };
function mentions(folded: string, entities: readonly Entity[]): Mention[] {
  const out: Mention[] = [];
  for (const e of entities) for (const a of e.aliases) {
    const f = fold(a).trim();
    if (f.length < 2) continue;
    for (const m of folded.matchAll(new RegExp(`(?<![a-z0-9])${f.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}(?![a-z0-9])`, "g"))) out.push({ id: e.id, start: m.index!, end: m.index! + f.length });
  }
  // overlapping aliases of one entity ("FC Alpha" / "Alpha"): keep the longest span only
  const kept = out.filter((m) => !out.some((o) => o !== m && o.start <= m.start && o.end >= m.end && (o.end - o.start > m.end - m.start)));
  return kept.sort((a, b) => a.start - b.start);
}
const claimEntities = (c: Claim) => [c.subject, c.object, c.speaker].filter((x): x is string => !!x);
const stageRank = (s?: Stage) => (s ? STAGES.indexOf(s) : -1);
const hasQuestion = (t: string) => /\?\s*$/.test(t.trim());
const TAG_Q = /\b(dung khong|phai khong|co phai khong|nhi)\s*\?\s*$/;

/** Is this segment factual-bearing (§2.3.2)? Non-factual rhetoric needs no link and is never failed for being creative. */
export function isFactualBearing(raw: string, folded: string, ms: readonly Mention[]): boolean {
  if (/\d/.test(folded) || parseLiterals(folded).length) return true;
  if (ms.length >= 2 || (ms.length >= 1 && EVENT_VERB.test(folded))) return true;
  // unknown/lower-case subject + event assertion without known mentions is not rhetoric
  if (TRANSFER_EVENT.test(folded) || MATCH_EVENT.test(folded)) return true;
  if (/["“«„]/.test(raw) || REPORT_VERB.test(folded) || ATTRIB_CUE.test(folded) || DEFINITIVE.test(folded) || CAUSAL.test(folded) || SUPERLATIVE.test(folded) || PERSONA.test(folded)) return true;
  return false;
}

const UNKNOWN_NAME = /\p{Lu}\p{Ll}+(?:\s+\p{Lu}\p{Ll}+)+/gu;

export function checkSegment(seg: Segment, seq: number, ctx: CheckContext, paragraphHedged: boolean, attributionCovered = false): Violation[] {
  const v: Violation[] = [];
  const add = (code: string, claimId?: string) => v.push({ seq, code, claimId });
  const raw = norm(seg.text);
  const folded = fold(raw);
  const ms = mentions(folded, ctx.entities);
  const factual = isFactualBearing(raw, folded, ms);

  // C11 link integrity (links are validated even on rhetoric)
  const linked: Fact[] = [];
  for (const id of seg.claim_ids) {
    const f = ctx.facts.get(id);
    if (!f) { add("claim_not_in_selection", id); continue; }
    if (ctx.conflicts.has(id)) { add("claim_conflict", id); continue; }
    linked.push(f);
  }
  if (!factual) return v;
  if (seg.claim_ids.length === 0) { add("claim_link_missing"); return v; }
  if (linked.length === 0) return v;
  const claims = linked.map((f) => f.claim);
  const claimEnts = new Set(claims.flatMap(claimEntities));

  // C11b predicate must support the asserted event (a correct id is not a licence for another event)
  const unqEarly = fold(raw.replace(/["“«„][^"”»“]*["”»]/gu, " "));
  // the supporting claim must itself involve a named entity: another linked claim cannot lend its predicate (mixed-link laundering)
  const supports = (set: Set<string>) => claims.some((c) => set.has(c.predicate) && (ms.length === 0 || ms.some((m) => claimEntities(c).includes(m.id))));
  if ((TRANSFER_EVENT.test(unqEarly) && !supports(TRANSFER_PRED)) || (MATCH_EVENT.test(unqEarly) && !supports(MATCH_PRED))) add("predicate_unsupported");

  // C1 entity / alias
  for (const m of ms) if (!claimEnts.has(m.id)) { add("entity_unknown"); break; }
  const outletsF = ctx.outlets.map(fold);
  for (const cand of raw.match(UNKNOWN_NAME) ?? []) {
    const c = fold(cand);
    const known = ctx.entities.some((e) => e.aliases.some((a) => { const f = fold(a); return c === f || c.includes(f) || f.includes(c); })) || outletsF.some((o) => c === o || c.includes(o) || o.includes(c));
    if (!known) { add("entity_unknown"); break; }
  }

  // quoted text is judged by C5 only; the rest of the checks run on the unquoted remainder
  const quotes = [...raw.matchAll(/["“«„]([^"”»“]+)["”»]/gu)].map((m) => m[1]);
  const unquotedRaw = raw.replace(/["“«„][^"”»“]*["”»]/gu, " ");
  const unq = fold(unquotedRaw);

  // C5 quote / speaker
  const quoteClaims = claims.filter((c) => c.predicate === "quote");
  const nq = (s: string) => fold(s).replace(/\s+/g, " ").trim();
  for (const q of quotes) {
    const hit = quoteClaims.find((c) => c.text && nq(c.text) === nq(q));
    if (!hit) { add("quote_mismatch"); continue; }
    // a claim entity named in the segment but the quote's speaker is not named ⇒ wrong speaker
    // the quote's speaker must be named in this segment (a pronoun or a neighbouring segment is not enough); another entity named instead = wrong speaker
    if (!hit.speaker || ms.every((m) => m.id !== hit.speaker)) add(ms.length ? "quote_speaker_mismatch" : "quote_speaker_missing");
  }

  // C6 attribution
  const attribNames = [...unquotedRaw.matchAll(/\btheo\s+((?:\p{Lu}[\p{L}]*\s*){1,4})/gu)].map((m) => m[1].trim())
    .concat([...unquotedRaw.matchAll(/((?:\p{Lu}[\p{L}]*\s+){1,4})(?:xác nhận|cho biết|tiết lộ|thông báo)/gu)].map((m) => m[1].trim()));
  const okParties = [...outletsF, ...claims.map((c) => c.attributedTo).filter((x): x is string => !!x).map(fold)];
  for (const n of attribNames) {
    const f = fold(n);
    if (!okParties.some((p) => p === f || p.includes(f) || f.includes(p))) { add("attribution_fabricated"); break; }
  }
  if (ANON_CUE.test(unq) && claims.every((c) => c.modality === "stated")) add("attribution_fabricated");

  // C2 numbers/units + C3 attachment
  // one coordinate system (quotes removed, number words rewritten) for mentions, literals and scores
  const unqN = rewriteNumberWords(unq);
  const msU = mentions(unqN, ctx.entities);
  const lits = parseLiterals(unqN.replace(/\d+\s*[-–:]\s*\d+/g, (m) => " ".repeat(m.length)));
  const valued = claims.filter((c) => c.value !== undefined && c.predicate !== "match_result");
  for (const l of lits) {
    const same = valued.filter((c) => Number(c.value) === l.value);
    const exact = same.filter((c) => c.unit === l.unit || (l.unit === null && (c.unit === undefined || c.unit === "goals")));
    if (exact.length === 0 && same.length && l.unit === null) { add("unit_missing"); continue; }
    if (exact.length === 0) {
      add(same.length ? "unit_mismatch" : "value_not_in_claims"); // same number, other unit ⇒ unit_mismatch; no conversion ever
      continue;
    }
    const before = msU.filter((m) => m.end <= l.index).at(-1) ?? msU.find((m) => m.start >= l.index);
    const owners = new Set(exact.flatMap(claimEntities));
    if (!before) { if (exact.some((c) => claimEntities(c).length > 1) && new Set(exact.map((c) => c.subject)).size > 1) add("value_attachment_ambiguous"); continue; }
    if (!owners.has(before.id)) add("value_subject_mismatch");
  }

  // C4 score direction
  const scoreRe = /(\d+)\s*[-–:]\s*(\d+)/g;
  const mr = claims.filter((c) => c.predicate === "match_result");
  for (const s of unqN.matchAll(scoreRe)) {
    const a = Number(s[1]), b = Number(s[2]), i = s.index!;
    if (!mr.length) { add("value_not_in_claims"); continue; }
    // "A x-y B" or "A … B x-y" (both teams before the score, in order); anything else is unverifiable
    const prior = msU.filter((m) => m.end <= i && claimEnts.has(m.id));
    const lastTwo = prior.length >= 2 && prior.at(-1)!.id !== prior.at(-2)!.id ? prior.slice(-2) : null;
    const after = msU.find((m) => m.start >= i + s[0].length);
    const left = after ? msU.filter((m) => m.end <= i).at(-1) : lastTwo?.[0];
    const right = after ?? lastTwo?.[1];
    if (!left || !right || left.id === right.id) {
      if (msU.length >= 2) add("direction_unverifiable");
      else {
        // no grounded direction: the pair must at least exist in a claim, and a directed claim with a lone/zero entity is ambiguous
        const known = mr.some((c) => { const [h, aw] = (c.value ?? "").split("-").map(Number); return (h === a && aw === b) || (h === b && aw === a); });
        if (!known) add("value_not_in_claims");
        else if (a !== b) add("direction_unverifiable");
      }
      continue;
    }
    const ok = mr.some((c) => {
      const [h, aw] = (c.value ?? "").split("-").map(Number);
      return c.directed !== false && ((c.subject === left.id && c.object === right.id && h === a && aw === b) || (c.object === left.id && c.subject === right.id && aw === a && h === b));
    });
    if (!ok) add("score_direction_mismatch");
  }
  if (mr.length && WINNER.test(unq) || LOSER.test(unq) || DRAW.test(unq)) {
    for (const c of mr) {
      if (c.directed === false && (WINNER.test(unq) || LOSER.test(unq))) { add("score_direction_mismatch"); break; }
      const [h, aw] = (c.value ?? "").split("-").map(Number);
      const first = msU.find((m) => claimEnts.has(m.id));
      if (!first || !Number.isFinite(h)) continue;
      const firstGoals = first.id === c.subject ? h : aw, other = first.id === c.subject ? aw : h;
      if ((WINNER.test(unq) && !(firstGoals > other)) || (LOSER.test(unq) && !(firstGoals < other)) || (DRAW.test(unq) && h !== aw)) { add("score_direction_mismatch"); break; }
    }
  }

  // C7 negation
  const negText = NEGATION.test(unq) && !NOT_YET_OFFICIAL.test(unq);
  const negClaim = claims.some((c) => c.polarity === "negated");
  if (negText !== negClaim && (negText || claims.every((c) => c.polarity === "negated"))) add("negation_mismatch");

  // C8 certainty (question/conditional is non-assertive; tag questions are assertions)
  const isQ = hasQuestion(raw) && !TAG_Q.test(unq);
  const nonStated = claims.filter((c) => c.modality !== "stated");
  if (!isQ) {
    // a claim the source attributes to a named party keeps that party: in this segment or an earlier one linked to the same claim
    if (!attributionCovered && nonStated.some((c) => c.attributedTo) && !nonStated.filter((c) => c.attributedTo).some((c) => unq.includes(fold(c.attributedTo!)))) add("attribution_missing");
    const notYet = NOT_YET_OFFICIAL.test(unq);
    const definitive = DEFINITIVE.test(unq.replace(NOT_YET_OFFICIAL, " "));
    const hedged = HEDGE.test(unq) || notYet || paragraphHedged || /\bneu\b/.test(unq);
    const head = seg.field === "headline";
    if (nonStated.length && definitive) add(head ? "headline_certainty_inflated" : "certainty_inflated");
    else if (nonStated.length && !hedged) add(head ? "headline_uncertainty_lost" : "uncertainty_lost");
    else if (HEDGE_ON_STATED.test(unq) && claims.every((c) => c.modality === "stated")) add("certainty_deflated");
    const claimStage = Math.max(...claims.map((c) => stageRank(c.stage)));
    const textStage = Math.max(-1, ...STAGE_CUES.filter(([, re]) => re.test(unq.replace(NOT_YET_OFFICIAL, " "))).map(([s]) => stageRank(s)));
    if (claimStage >= 0 && textStage > claimStage && !v.some((x) => x.code.endsWith("certainty_inflated"))) add(head ? "headline_certainty_inflated" : "certainty_inflated");
  } else {
    // a question carrying a definitive completed-stage assertion is still an assertion
    const ds = DEFINITIVE.test(unq.replace(NOT_YET_OFFICIAL, " "));
    const qs = Math.max(-1, ...STAGE_CUES.filter(([, re]) => re.test(unq)).map(([st]) => stageRank(st)));
    const cs = Math.max(...claims.map((c) => stageRank(c.stage)));
    if ((ds && nonStated.length) || (cs >= 0 && qs > cs)) add("certainty_inflated");
    // C9 questions: entities/values already checked above; presupposition beyond the claim
    if (/\bkhi nao\b.*\b(ra mat|gia nhap|ky|chinh thuc)\b/.test(unq) && claims.every((c) => stageRank(c.stage) < stageRank("completed") && c.stage !== undefined)) add("presupposition_unsupported");
    if (/\bvi sao\b.*\b(phan boi|gian doi|lua doi|tham o|bo roi)\b/.test(unq)) add("unsupported_relation");
  }

  // C10 relation / scoped superlative (cue outside quotes needs a claim that supports it; none of the closed predicates does)
  if (CAUSAL.test(unq)) add("unsupported_relation");
  if (SUPERLATIVE.test(unq)) add("unsupported_superlative");
  return v;
}

export type PostSegment = Segment;
/** Runs C1–C11 per segment (headline judged in its own scope) plus the post-level lead-claim rule. */
export function checkPost(segments: readonly Segment[], ctx: CheckContext): Violation[] {
  const out: Violation[] = [];
  // paragraph hedge is scoped to the claims the hedging segment is linked to; questions never hedge anything
  let hedgedIds = new Set<string>();
  let attributedIds = new Set<string>();
  segments.forEach((s, i) => {
    const folded = fold(norm(s.text));
    const head = s.field === "headline";
    const covered = s.claim_ids.length > 0 && s.claim_ids.every((c) => hedgedIds.has(c));
    const attrCovered = s.claim_ids.length > 0 && s.claim_ids.every((c) => attributedIds.has(c));
    out.push(...checkSegment(s, i, ctx, head ? false : covered, head ? false : attrCovered));
    if (head) { hedgedIds = new Set(); attributedIds = new Set(); }
    else if (s.intent !== "question" && !hasQuestion(s.text)) {
      for (const c of s.claim_ids) {
        const a = ctx.facts.get(c)?.claim.attributedTo;
        if (a && folded.includes(fold(a))) attributedIds.add(c);
      }
    }
    if (head) { /* reset above */ }
    else if ((HEDGE.test(folded) || NOT_YET_OFFICIAL.test(folded)) && !hasQuestion(s.text)) s.claim_ids.forEach((c) => hedgedIds.add(c));
    if (s.break_after) { hedgedIds = new Set(); attributedIds = new Set(); }
  });
  const leads = ctx.leadFactIds ?? (ctx.leadFactId ? [ctx.leadFactId] : []);
  if (leads.length) {
    const firstBody = segments.find((s) => s.field === "body");
    const lead = [...segments.filter((s) => s.field === "headline"), ...(firstBody ? [firstBody] : [])];
    // the lead claim must be carried by a segment that is actually factual (not an id parked on rhetoric)
    const expressed = lead.some((s) => {
      const raw = norm(s.text), f = fold(raw);
      if (s.intent === "rhetoric" || !isFactualBearing(raw, f, mentions(f, ctx.entities))) return false;
      return leads.some((id) => {
        if (!s.claim_ids.includes(id)) return false;
        // the lead claim must be expressed by what the segment says (its subject/object named, or its value present), not just carry the id
        const c = ctx.facts.get(id)?.claim;
        if (!c) return false;
        const named = mentions(f, ctx.entities).some((m) => m.id === c.subject || m.id === c.object);
        const valued = c.value !== undefined && parseLiterals(f).some((l) => l.value === Number(c.value));
        return named || valued;
      });
    });
    if (!expressed) out.push({ seq: 0, code: "lead_claim_missing" });
  }
  return out;
}
