import { boundSource, claimSha256, sha256, sourceContentSha256, type Claim, type Modality, type SourceRevision, type Unit } from "./claims";
import { fold, parseLiterals, type Entity } from "./checks";

/**
 * CP06 step 1 — conservative deterministic source-side claim extraction (design §2.2, §9 step 1). Pure: no I/O, no model.
 * Only a few closed sentence patterns are understood; EVERYTHING else returns an explicit `skip` (never an invented fact).
 * Lexical limit: patterns match folded Vietnamese cues, not meaning. Negation, hedges, questions and conditionals in a sentence
 * the extractor would otherwise parse are skipped (fail closed) rather than encoded, so the model-side QC never sees a guessed claim.
 */

export type EvidenceField = "title" | "summary";
/** Immutable pointer into ONE pinned source revision: field + [start,end) over the BOUNDED field text + hash of that exact span. */
export type EvidenceSpan = {
  sourceUrl: string; revision: number; contentSha256: string;
  field: EvidenceField; start: number; end: number; spanSha256: string;
};
export type SkipReason = "no_supported_pattern" | "ambiguous_entities" | "polarity_or_modality" | "ambiguous_score" | "question" | "missing_value" | "conflicting_clauses";
export type Extracted =
  | { kind: "claim"; claim: Claim; evidence: EvidenceSpan }
  | { kind: "skip"; reason: SkipReason; field: EvidenceField; start: number; end: number };

const WIN = /\b(thang|danh bai|vuot qua|ha guc)\b/;
const LOSE = /\bthua\b/;
const DRAW = /\bhoa\b/;
const NEG = /\b(khong|chua|phu nhan|bac bo|neu)\b/;
// "chưa xác nhận / chưa chính thức" is explicit uncertainty (hedge), not a negated event
const NOT_OFFICIAL = /\bchua (co )?(xac nhan|thong bao|chinh thuc|cong bo)\b/g;
const HEDGE = /\b(co the|du kien|duoc cho la|nhieu kha nang)\b/;
const RUMOUR = /\b(tin don|nghe noi|nguon tin)\b/;
const ATTR_ANY = /\b(theo|cho biet|tiet lo|xac nhan|thong bao|noi rang|tuyen bo)\b/;
const COMPLETED = /\b(da ky|da gia nhap|hoan tat|chinh thuc|ky xong|da dong y|da thoa thuan)\b/;
const FEE_CUE = /\b(phi|gia tri|muc gia|tri gia)\b/;
const MONEY = new Set(["eur", "usd", "gbp", "vnd"]);
const TALKS = /\b(dam phan|thuong luong)\b/;
const REGEX_ESC = /[.*+?^${}()|[\]\\]/g;

function mentionsIn(text: string, entities: readonly Entity[]): { id: string; kind: Entity["kind"]; start: number; end: number }[] {
  // matched on the RAW (bounded) text, case-sensitive, so offsets are literal offsets; diacritics must match exactly
  const all: { id: string; kind: Entity["kind"]; start: number; end: number }[] = [];
  for (const e of entities) for (const a of e.aliases) {
    if (a.trim().length < 2) continue;
    for (const m of text.matchAll(new RegExp(`(?<![\\p{L}\\p{N}])${a.trim().replace(REGEX_ESC, "\\$&")}(?![\\p{L}\\p{N}])`, "gu"))) all.push({ id: e.id, kind: e.kind, start: m.index!, end: m.index! + m[0].length });
  }
  const kept = all.filter((m) => !all.some((o) => o !== m && o.id === m.id && o.start <= m.start && o.end >= m.end && o.end - o.start > m.end - m.start));
  return kept.sort((a, b) => a.start - b.start);
}

/** Splits a bounded field into sentences with literal offsets (terminators . ! ? … and newlines; no abbreviation handling, so a mid-sentence "." only makes a shorter span, which then skips). */
export function sentences(text: string): { start: number; end: number }[] {
  const out: { start: number; end: number }[] = [];
  let start = 0;
  for (const m of text.matchAll(/[.!?…]+(?=\s|$)|\n+/g)) {
    const end = m.index! + (m[0].startsWith("\n") ? 0 : m[0].length);
    out.push({ start, end });
    start = m.index! + m[0].length;
  }
  out.push({ start, end: text.length });
  return out.filter((s) => text.slice(s.start, s.end).trim().length > 0).map((s) => {
    const t = text.slice(s.start, s.end);
    const lead = t.length - t.trimStart().length;
    return { start: s.start + lead, end: s.start + lead + t.trim().length };
  });
}

type Parsed = { claims: Claim[] } | { skip: SkipReason };

/**
 * One sentence → its claims (usually one; a talks+fee sentence gives two), or a skip reason. `text` is the exact span text.
 * "Theo <named outlet>, …" gives modality reported (attributedTo = the outlet); rumour cues need a named outlet; hedge cues give hedged.
 * Negation, denial, conditionals, completed-stage wording, unknown/unnamed attribution and repeated or ambiguous aliases all skip.
 */
export function extractSentence(text: string, entities: readonly Entity[], outlets: readonly string[] = []): Parsed {
  if (/\?\s*$/.test(text)) return { skip: "question" };
  let body = text, attributedTo: string | undefined;
  const pre = /^Theo\s+([^,]{2,60}),\s*/.exec(text);
  if (pre) {
    attributedTo = outlets.find((o) => o === pre[1].trim());
    if (!attributedTo) return { skip: "polarity_or_modality" };
    body = text.slice(pre[0].length);
  }
  const raw = fold(body);
  const uncertain = new RegExp(NOT_OFFICIAL.source).test(raw);
  const f = raw.replace(NOT_OFFICIAL, " ");
  if (ATTR_ANY.test(f) || NEG.test(f)) return { skip: "polarity_or_modality" };
  const rumour = RUMOUR.test(f);
  if (rumour && !attributedTo) return { skip: "polarity_or_modality" };
  const modality: Modality = rumour ? "rumour" : HEDGE.test(f) || uncertain ? "hedged" : attributedTo ? "reported" : "stated";
  const attr = attributedTo ? { attributedTo } : {};

  const ms = mentionsIn(body, entities);
  const ids = [...new Set(ms.map((m) => m.id))];
  // an entity written twice, or two entities sharing/overlapping one written alias, cannot be bound to a role: fail closed
  if (ms.length !== ids.length || ms.some((a, i) => ms.some((b, j) => i < j && a.start < b.end && b.start < a.end))) return { skip: "ambiguous_entities" };
  // score is read on the RAW body so its offsets compare with the raw mention offsets (folding can change string length)
  const score = [...body.matchAll(/(?<!\d)(\d{1,2})\s*[-–:]\s*(\d{1,2})(?!\d)/g)];
  const hasDigits = /\d/.test(f);

  if (score.length > 1 || (score.length === 1 && body.replace(score[0][0], "").match(/\d/))) return { skip: "ambiguous_score" };
  if (score.length === 1) {
    const teams = ms.filter((m) => m.kind === "team");
    if (ids.length !== 2 || teams.length !== ms.length) return { skip: "ambiguous_entities" };
    if (modality === "hedged" || modality === "rumour") return { skip: "polarity_or_modality" };
    // directed pattern only: "A <verb> B x-y" with the score AFTER both teams, so home/away order is the written order
    if (!(teams[1].end <= score[0].index!)) return { skip: "ambiguous_score" };
    const verb = fold(body.slice(teams[0].end, teams[1].start));
    const [a, b] = [Number(score[0][1]), Number(score[0][2])];
    const win = WIN.test(verb), lose = LOSE.test(verb), draw = DRAW.test(verb);
    if (Number(win) + Number(lose) + Number(draw) !== 1) return { skip: "no_supported_pattern" };
    // the written verb must agree with the written score, else the sentence contradicts itself: skip, never pick a side
    if ((win && !(a > b)) || (lose && !(a < b)) || (draw && a !== b)) return { skip: "ambiguous_score" };
    return { claims: [{ subject: teams[0].id, predicate: "match_result", object: teams[1].id, value: `${a}-${b}`, unit: "goals", polarity: "affirmed", modality, directed: true, ...attr }] };
  }

  const person = ms.find((m) => m.kind === "person");
  const team = ms.filter((m) => m.kind === "team");
  const talks = TALKS.test(f), fee = FEE_CUE.test(f);
  if ((talks || fee) && ids.length === 2 && person && team.length === 1) {
    // negotiation wording together with a completed-stage cue is two stages in one sentence: not encoded
    if (COMPLETED.test(f)) return { skip: talks ? "conflicting_clauses" : "no_supported_pattern" };
    const claims: Claim[] = [];
    if (talks) claims.push({ subject: person.id, predicate: "transfer_status", object: team[0].id, stage: "talks", polarity: "affirmed", modality, ...attr });
    if (hasDigits || fee) {
      const lits = parseLiterals(f);
      const l = lits[0];
      if (!fee || lits.length !== 1 || !l.unit || !MONEY.has(l.unit) || !Number.isInteger(l.value) || l.value <= 0) return { skip: "missing_value" };
      claims.push({ subject: person.id, predicate: "transfer_fee", object: team[0].id, value: String(l.value), unit: l.unit as Unit, polarity: "affirmed", modality, ...attr });
    }
    return { claims };
  }
  const inj = f.match(/\b(nghi|vang mat)\s+(\d{1,3})\s+(ngay|tuan|thang)\b/);
  if (inj && /\bchan thuong\b/.test(f) && ids.length === 1 && person) {
    const unit = ({ ngay: "days", tuan: "weeks", thang: "months" } as Record<string, Unit>)[inj[3]];
    return { claims: [{ subject: person.id, predicate: "injury_duration", value: String(Number(inj[2])), unit, polarity: "affirmed", modality, ...attr }] };
  }
  return { skip: "no_supported_pattern" };
}

const fieldText = (s: { title: string; summary: string }, f: EvidenceField) => (f === "title" ? s.title : s.summary);

/**
 * Extracts claims from the BOUNDED title/summary of one pinned revision. Deterministic: same input ⇒ same claims, same order.
 * Sentences with no entity and no digit are pure prose and are not reported as skips; everything else unsupported is.
 */
export function extractClaims(source: SourceRevision, entities: readonly Entity[], outlets: readonly string[] = []): Extracted[] {
  // fail closed: a revision whose content hash is not the documented canonical hash of its own bounded text yields nothing
  if (sourceContentSha256(source) !== source.contentSha256) return [];
  const bounded = boundSource(source);
  const out: Extracted[] = [];
  for (const field of ["title", "summary"] as const) {
    const text = fieldText(bounded, field);
    for (const { start, end } of sentences(text)) {
      const span = text.slice(start, end);
      const parsed = extractSentence(span, entities, outlets);
      if ("claims" in parsed) {
        for (const claim of parsed.claims) out.push({ kind: "claim", claim, evidence: { sourceUrl: source.sourceUrl, revision: source.revision, contentSha256: source.contentSha256, field, start, end, spanSha256: sha256(span) } });
      } else if (mentionsIn(span, entities).length || /\d/.test(span)) {
        out.push({ kind: "skip", reason: parsed.skip, field, start, end });
      }
    }
  }
  return out;
}

export type EvidenceError = "source_mismatch" | "span_out_of_range" | "span_hash_mismatch" | "span_not_sentence" | "claim_not_supported_by_span";

/**
 * Validates that (claim, evidence) is exactly what the pinned source says: the source's own content hash is the canonical hash of its
 * bounded text (not trusted as supplied), same url/revision/hash, span in range, span hash matches the bytes, the span is EXACTLY one
 * whole sentence (a suffix cannot drop "Theo …" or a negation), and re-extracting that sentence yields the same claim.
 */
export function validateEvidence(source: SourceRevision, claim: Claim, ev: EvidenceSpan, entities: readonly Entity[], outlets: readonly string[] = []): { ok: true } | { ok: false; error: EvidenceError } {
  if (sourceContentSha256(source) !== source.contentSha256 || ev.sourceUrl !== source.sourceUrl || ev.revision !== source.revision || ev.contentSha256 !== source.contentSha256) return { ok: false, error: "source_mismatch" };
  const text = fieldText(boundSource(source), ev.field);
  if (!Number.isInteger(ev.start) || !Number.isInteger(ev.end) || ev.start < 0 || ev.end > text.length || ev.start >= ev.end) return { ok: false, error: "span_out_of_range" };
  const span = text.slice(ev.start, ev.end);
  if (sha256(span) !== ev.spanSha256) return { ok: false, error: "span_hash_mismatch" };
  if (!sentences(text).some((s) => s.start === ev.start && s.end === ev.end)) return { ok: false, error: "span_not_sentence" };
  const parsed = extractSentence(span, entities, outlets);
  const want = claimSha256(claim);
  if (!("claims" in parsed) || !parsed.claims.some((c) => claimSha256(c) === want)) return { ok: false, error: "claim_not_supported_by_span" };
  return { ok: true };
}
