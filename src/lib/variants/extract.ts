import { boundSource, claimSha256, sha256, type Claim, type SourceRevision, type Unit } from "./claims";
import { fold, type Entity } from "./checks";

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
export type SkipReason = "no_supported_pattern" | "ambiguous_entities" | "polarity_or_modality" | "ambiguous_score" | "question" | "missing_value";
export type Extracted =
  | { kind: "claim"; claim: Claim; evidence: EvidenceSpan }
  | { kind: "skip"; reason: SkipReason; field: EvidenceField; start: number; end: number };

const WIN = /\b(thang|danh bai|vuot qua|ha guc)\b/;
const LOSE = /\bthua\b/;
const DRAW = /\bhoa\b/;
const BLOCK = /\b(khong|chua|phu nhan|bac bo|neu|co the|du kien|tin don|nghe noi|duoc cho la|nguon tin|theo)\b/;
const TALKS = /\b(dam phan|thuong luong)\b/;
const REGEX_ESC = /[.*+?^${}()|[\]\\]/g;

function mentionsIn(text: string, entities: readonly Entity[]): { id: string; kind: Entity["kind"]; start: number; end: number }[] {
  // matched on the RAW (bounded) text, case-sensitive, so offsets are literal offsets; diacritics must match exactly
  const all: { id: string; kind: Entity["kind"]; start: number; end: number }[] = [];
  for (const e of entities) for (const a of e.aliases) {
    if (a.trim().length < 2) continue;
    for (const m of text.matchAll(new RegExp(`(?<![\\p{L}\\p{N}])${a.trim().replace(REGEX_ESC, "\\$&")}(?![\\p{L}\\p{N}])`, "gu"))) all.push({ id: e.id, kind: e.kind, start: m.index!, end: m.index! + m[0].length });
  }
  const kept = all.filter((m) => !all.some((o) => o !== m && o.start <= m.start && o.end >= m.end && o.end - o.start > m.end - m.start));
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

type Parsed = { claim: Claim } | { skip: SkipReason };

/** One sentence → at most one claim, or a skip reason. `text` is the exact span text. */
export function extractSentence(text: string, entities: readonly Entity[]): Parsed {
  const folded = fold(text);
  if (/\?\s*$/.test(text)) return { skip: "question" };
  const ms = mentionsIn(text, entities);
  const ids = [...new Set(ms.map((m) => m.id))];
  const score = [...folded.matchAll(/(?<!\d)(\d{1,2})\s*[-–:]\s*(\d{1,2})(?!\d)/g)];
  const hasDigits = /\d/.test(folded);

  if (score.length > 1 || (score.length === 1 && hasDigits && folded.replace(score[0][0], "").match(/\d/))) return { skip: "ambiguous_score" };
  if (score.length === 1) {
    const teams = ms.filter((m) => m.kind === "team");
    if (ids.length !== 2 || teams.length !== ms.length || teams[0].id === teams[1].id) return { skip: "ambiguous_entities" };
    if (BLOCK.test(folded)) return { skip: "polarity_or_modality" };
    // directed pattern only: "A <verb> B x-y" with the score AFTER both teams, so home/away order is the written order
    if (!(teams[1].end <= score[0].index!)) return { skip: "ambiguous_score" };
    const verb = folded.slice(teams[0].end, teams[1].start);
    const [a, b] = [Number(score[0][1]), Number(score[0][2])];
    const win = WIN.test(verb), lose = LOSE.test(verb), draw = DRAW.test(verb);
    if (Number(win) + Number(lose) + Number(draw) !== 1) return { skip: "no_supported_pattern" };
    // the written verb must agree with the written score, else the sentence contradicts itself: skip, never pick a side
    if ((win && !(a > b)) || (lose && !(a < b)) || (draw && a !== b)) return { skip: "ambiguous_score" };
    return { claim: { subject: teams[0].id, predicate: "match_result", object: teams[1].id, value: `${a}-${b}`, unit: "goals", polarity: "affirmed", modality: "stated", directed: true } };
  }

  const person = ms.find((m) => m.kind === "person");
  const team = ms.filter((m) => m.kind === "team");
  if (TALKS.test(folded) && ids.length === 2 && person && team.length === 1) {
    if (hasDigits || /\b(khong|chua|phu nhan|bac bo|neu|co the|du kien|nghe noi|duoc cho la)\b/.test(folded)) return { skip: "polarity_or_modality" };
    // "Theo <outlet>, …" / "<tin don|nguon tin>": an attribution we cannot bind to a known party is skipped, not guessed
    if (/\b(tin don|nguon tin|theo)\b/.test(folded)) return { skip: "polarity_or_modality" };
    return { claim: { subject: person.id, predicate: "transfer_status", object: team[0].id, stage: "talks", polarity: "affirmed", modality: "stated" } };
  }
  const inj = folded.match(/\b(nghi|vang mat)\s+(\d{1,3})\s+(ngay|tuan|thang)\b/);
  if (inj && /\bchan thuong\b/.test(folded) && ids.length === 1 && person) {
    if (BLOCK.test(folded)) return { skip: "polarity_or_modality" };
    const unit = ({ ngay: "days", tuan: "weeks", thang: "months" } as Record<string, Unit>)[inj[3]];
    return { claim: { subject: person.id, predicate: "injury_duration", value: String(Number(inj[2])), unit, polarity: "affirmed", modality: "stated" } };
  }
  return { skip: "no_supported_pattern" };
}

const fieldText = (s: { title: string; summary: string }, f: EvidenceField) => (f === "title" ? s.title : s.summary);

/**
 * Extracts claims from the BOUNDED title/summary of one pinned revision. Deterministic: same input ⇒ same claims, same order.
 * Sentences with no entity and no digit are pure prose and are not reported as skips; everything else unsupported is.
 */
export function extractClaims(source: SourceRevision, entities: readonly Entity[]): Extracted[] {
  const bounded = boundSource(source);
  const out: Extracted[] = [];
  for (const field of ["title", "summary"] as const) {
    const text = fieldText(bounded, field);
    for (const { start, end } of sentences(text)) {
      const span = text.slice(start, end);
      const parsed = extractSentence(span, entities);
      if ("claim" in parsed) {
        out.push({ kind: "claim", claim: parsed.claim, evidence: { sourceUrl: source.sourceUrl, revision: source.revision, contentSha256: source.contentSha256, field, start, end, spanSha256: sha256(span) } });
      } else if (mentionsIn(span, entities).length || /\d/.test(span)) {
        out.push({ kind: "skip", reason: parsed.skip, field, start, end });
      }
    }
  }
  return out;
}

export type EvidenceError = "source_mismatch" | "span_out_of_range" | "span_hash_mismatch" | "claim_not_supported_by_span";

/**
 * Validates that (claim, evidence) is exactly what the pinned source says: same url/revision/content hash, span in range, span hash
 * matches the bytes, and re-extracting THAT span yields the same claim (wrong evidence, changed polarity/modality/value all fail).
 */
export function validateEvidence(source: SourceRevision, claim: Claim, ev: EvidenceSpan, entities: readonly Entity[]): { ok: true } | { ok: false; error: EvidenceError } {
  if (ev.sourceUrl !== source.sourceUrl || ev.revision !== source.revision || ev.contentSha256 !== source.contentSha256) return { ok: false, error: "source_mismatch" };
  const text = fieldText(boundSource(source), ev.field);
  if (!Number.isInteger(ev.start) || !Number.isInteger(ev.end) || ev.start < 0 || ev.end > text.length || ev.start >= ev.end) return { ok: false, error: "span_out_of_range" };
  const span = text.slice(ev.start, ev.end);
  if (sha256(span) !== ev.spanSha256) return { ok: false, error: "span_hash_mismatch" };
  const parsed = extractSentence(span, entities);
  if (!("claim" in parsed) || claimSha256(parsed.claim) !== claimSha256(claim)) return { ok: false, error: "claim_not_supported_by_span" };
  return { ok: true };
}
