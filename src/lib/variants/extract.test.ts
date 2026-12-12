import { describe, expect, it } from "vitest";

import { buildFacts, claimSha256, factId, pinSelection, sha256, sourceContentSha256, type SourceRevision } from "./claims";
import { extractClaims, validateEvidence, type Extracted } from "./extract";
import { entities, STORY } from "./fixtures";

const OUT = ["Báo Mẫu"];
const src = (title: string, summary = "", o: Partial<SourceRevision> = {}): SourceRevision => ({ sourceUrl: "https://example.test/a", revision: 1, contentSha256: sourceContentSha256({ title, summary }), title, summary, ...o });
const claimsOf = (r: Extracted[]) => r.flatMap((x) => (x.kind === "claim" ? [x] : []));
const skips = (r: Extracted[]) => r.flatMap((x) => (x.kind === "skip" ? [x.reason] : []));

describe("source-side claim extraction (conservative, fail closed)", () => {
  it("extracts a directed result from the title with an exact span", () => {
    const s = src("FC Alpha thắng Beta United 2-1.");
    const [x] = claimsOf(extractClaims(s, entities));
    expect(x.claim).toMatchObject({ subject: "alpha", object: "beta", predicate: "match_result", value: "2-1", directed: true, modality: "stated", polarity: "affirmed" });
    expect(s.title.slice(x.evidence.start, x.evidence.end)).toBe("FC Alpha thắng Beta United 2-1.");
    expect(validateEvidence(s, x.claim, x.evidence, entities)).toEqual({ ok: true });
  });
  it("extracts injury duration and stated talks from the summary", () => {
    const r = claimsOf(extractClaims(src("Tin nhanh", "Văn Huy nghỉ 3 tuần vì chấn thương. Nam Quang đàm phán với Gamma City."), entities));
    expect(r.map((x) => x.claim.predicate)).toEqual(["injury_duration", "transfer_status"]);
    expect(r[0].claim).toMatchObject({ value: "3", unit: "weeks" });
    expect(r.every((x) => x.evidence.field === "summary")).toBe(true);
  });
  it("is deterministic: same input, same claims, spans and fact ids", () => {
    const s = src("FC Alpha thắng Beta United 2-1.");
    const a = extractClaims(s, entities), b = extractClaims(s, entities);
    expect(b).toEqual(a);
    const c = claimsOf(a)[0].claim;
    expect(factId(STORY, c)).toBe(factId(STORY, { ...c }));
  });
  it("unsupported, hedged, negated, questioned or contradictory sentences are explicit skips, never facts", () => {
    const cases: [string, string][] = [
      ["Theo Báo Lạ, FC Alpha thắng Beta United 2-1.", "polarity_or_modality"], // unknown outlet
      ["Báo Mẫu cho biết FC Alpha thắng Beta United 2-1.", "polarity_or_modality"], // attribution not in "Theo <outlet>," form
      ["FC Alpha không thắng Beta United 2-1.", "polarity_or_modality"],
      ["FC Alpha thắng Beta United 1-2.", "ambiguous_score"], // verb contradicts score
      ["FC Alpha và Beta United 2-1.", "no_supported_pattern"],
      ["2-1 giữa FC Alpha và Beta United.", "ambiguous_score"], // score before teams: no direction
      ["FC Alpha thắng 2-1.", "ambiguous_entities"],
      ["FC Alpha thắng Beta United 2-1 và 3-0.", "ambiguous_score"],
      ["Nam Quang có đàm phán với Gamma City không?", "question"],
      ["Nam Quang đàm phán với Gamma City, tin đồn.", "polarity_or_modality"], // rumour without a named source
      ["Tin đồn Nam Quang đến Gamma City bị bác bỏ.", "polarity_or_modality"],
      ["Theo Báo Mẫu, Nam Quang đàm phán với Gamma City rồi đã ký hợp đồng.", "conflicting_clauses"],
      ["Theo Báo Mẫu, Nam Quang đàm phán với Gamma City, phí 20 triệu và 30 triệu euro.", "missing_value"],
      ["Theo Báo Mẫu, Nam Quang đàm phán với Gamma City, phí cao.", "missing_value"],
      ["Theo Báo Mẫu, Nam Quang đàm phán với Gamma City và Gamma City.", "ambiguous_entities"], // repeated mention
      ["Nam Quang đã ký hợp đồng với Gamma City.", "no_supported_pattern"],
      ["Văn Huy nghỉ 3 tuần.", "no_supported_pattern"], // injury needs the explicit word
      ["Theo Báo Mẫu, FC Alpha có thể thắng Beta United 2-1.", "polarity_or_modality"], // hedged result is not encoded
    ];
    for (const [t, why] of cases) {
      const r = extractClaims(src(t), entities, OUT);
      expect(claimsOf(r), t).toEqual([]);
      expect(skips(r), t).toEqual([why]);
    }
  });
  it("supports named-source reported / rumour / hedged claims incl. fee and uncertainty, scoped to the claim", () => {
    const one = (t: string) => claimsOf(extractClaims(src(t), entities, OUT)).map((x) => x.claim);
    expect(one("Theo Báo Mẫu, Nam Quang đàm phán với Gamma City, phí 50 triệu euro.")).toEqual([
      { subject: "quang", predicate: "transfer_status", object: "gamma", stage: "talks", polarity: "affirmed", modality: "reported", attributedTo: "Báo Mẫu" },
      { subject: "quang", predicate: "transfer_fee", object: "gamma", value: "50000000", unit: "eur", polarity: "affirmed", modality: "reported", attributedTo: "Báo Mẫu" },
    ]);
    expect(one("Theo Báo Mẫu, nguồn tin cho biết Nam Quang đang đàm phán với Gamma City.")).toEqual([]); // "cho biết" 2nd attribution: skip
    expect(one("Theo Báo Mẫu, tin đồn Nam Quang đàm phán với Gamma City.")[0]).toMatchObject({ modality: "rumour", attributedTo: "Báo Mẫu" });
    expect(one("Nam Quang có thể đàm phán với Gamma City.")[0]).toMatchObject({ modality: "hedged" });
    expect(one("Nam Quang đàm phán với Gamma City nhưng chưa xác nhận.")[0]).toMatchObject({ modality: "hedged", polarity: "affirmed" });
    expect(one("Theo Báo Mẫu, FC Alpha thắng Beta United 2-1.")[0]).toMatchObject({ modality: "reported", attributedTo: "Báo Mẫu" });
    expect(one("Văn Huy có thể nghỉ 3 tuần vì chấn thương.")[0]).toMatchObject({ modality: "hedged", predicate: "injury_duration" });
  });
  it("ambiguous aliases and decomposed Unicode are handled on literal offsets", () => {
    const amb = [...entities, { id: "alpha2", kind: "team" as const, aliases: ["Alpha"] }];
    expect(skips(extractClaims(src("FC Alpha thắng Beta United 2-1."), amb))).toEqual(["ambiguous_entities"]);
    const nfd = "FC Alpha tha\u0306\u0301ng Beta United 2-1."; // decomposed "thắng": folded text is shorter than raw
    expect(nfd.normalize("NFC")).not.toBe(nfd);
    const r = claimsOf(extractClaims(src(nfd), entities));
    expect(r.map((x) => x.claim.value)).toEqual(["2-1"]);
    expect(validateEvidence(src(nfd), r[0].claim, r[0].evidence, entities)).toEqual({ ok: true });
  });
  it("pure prose without entity or number yields nothing (no invented skip noise, no facts)", () => {
    expect(extractClaims(src("Trận đấu kịch tính."), entities)).toEqual([]);
  });
});

describe("evidence validation (pinned revision, span, claim)", () => {
  const s = src("FC Alpha thắng Beta United 2-1.", "Văn Huy nghỉ 3 tuần vì chấn thương.");
  const [res, inj] = claimsOf(extractClaims(s, entities));
  it("rejects a changed source revision, url or content hash", () => {
    for (const o of [{ revision: 2 }, { sourceUrl: "https://example.test/b" }, { contentSha256: "h2" }]) expect(validateEvidence({ ...s, ...o }, res.claim, res.evidence, entities)).toEqual({ ok: false, error: "source_mismatch" });
  });
  it("rejects a shifted/out-of-range span and a tampered text under the same span", () => {
    expect(validateEvidence(s, res.claim, { ...res.evidence, end: 9999 }, entities)).toEqual({ ok: false, error: "span_out_of_range" });
    expect(validateEvidence(s, res.claim, { ...res.evidence, start: 3 }, entities)).toEqual({ ok: false, error: "span_hash_mismatch" });
    // changed text under the SAME supplied hash: the canonical content hash exposes it
    const stale = { ...s, title: "FC Alpha thắng Beta United 3-1." };
    expect(validateEvidence(stale, res.claim, res.evidence, entities)).toEqual({ ok: false, error: "source_mismatch" });
    // changed text OUTSIDE the span with a recomputed hash is a different revision: old evidence no longer matches
    const outside = src(s.title, "Văn Huy nghỉ 4 tuần vì chấn thương.");
    expect(validateEvidence(outside, res.claim, res.evidence, entities)).toEqual({ ok: false, error: "source_mismatch" });
    // wrong content hash on the source itself yields no extraction at all
    expect(extractClaims({ ...s, contentSha256: "h1" }, entities)).toEqual([]);
  });
  it("rejects a forged sub-span (suffix of a hedged/negated sentence) even with a valid span hash", () => {
    for (const [title, forged] of [["Theo Báo Mẫu, FC Alpha thắng Beta United 2-1.", "FC Alpha thắng Beta United 2-1."], ["Nam Quang không đàm phán với Gamma City.", "đàm phán với Gamma City."]] as const) {
      const hs = src(title);
      const start = title.indexOf(forged);
      const claim = forged.includes("thắng") ? { ...res.claim, modality: "stated" as const } : { subject: "quang", predicate: "transfer_status" as const, object: "gamma", stage: "talks" as const, polarity: "affirmed" as const, modality: "stated" as const };
      const ev = { sourceUrl: hs.sourceUrl, revision: 1, contentSha256: hs.contentSha256, field: "title" as const, start, end: start + forged.length, spanSha256: sha256(forged) };
      expect(validateEvidence(hs, claim, ev, entities, OUT)).toEqual({ ok: false, error: "span_not_sentence" });
    }
  });
  it("rejects evidence that does not support the claim (wrong span, flipped polarity/modality/value)", () => {
    expect(validateEvidence(s, res.claim, inj.evidence, entities)).toEqual({ ok: false, error: "claim_not_supported_by_span" });
    for (const bad of [{ ...res.claim, polarity: "negated" as const }, { ...res.claim, modality: "rumour" as const }, { ...res.claim, value: "3-1" }, { ...res.claim, directed: false }])
      expect(validateEvidence(s, bad, res.evidence, entities)).toEqual({ ok: false, error: "claim_not_supported_by_span" });
  });
  it("evidence ties into pinSelection: a fact is only pinned through a pinned revision", () => {
    const facts = buildFacts(STORY, [res.claim]);
    const ev = [{ factId: facts[0].factId, sourceUrl: res.evidence.sourceUrl, revision: res.evidence.revision }];
    expect(pinSelection([s], facts, ev).facts.map((f) => f.factId)).toEqual([facts[0].factId]);
    expect(pinSelection([{ ...s, revision: 2 }], facts, ev).facts).toEqual([]);
    expect(claimSha256(res.claim)).toBe(facts[0].claimSha256);
  });
});
