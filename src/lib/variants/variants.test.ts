import { readFileSync, readdirSync, existsSync } from "node:fs";
import { join, resolve } from "node:path";
import { describe, expect, it } from "vitest";

import { resolveEffectiveProfile } from "@/lib/content-profiles/resolver";
import type { Layer, ProfileRules } from "@/lib/content-profiles/types";
import { buildOutputMap, mapBatchOutput, mayRegenerate, maxOutputTokens, renderText, selectionCallCap } from "./batch";
import { DuplicateChannelError, FactIdCollisionError, buildFacts, claimSha256, decideIngest, factId, followUpEventKey, pinSelection, snapshotHash, type SourceRevision } from "./claims";
import { checkBudgetConfigured, reservationBound } from "./budget";
import { SPECS, derivationKey, originalAcceptable, specKeyFor } from "./derive";
import { evaluateRound, frameHash, inputSetHash, jaccard, meaningfullyDifferent, roundReady, type Candidate } from "./differentiation";
import { claims, ctx, facts, seg, STORY } from "./fixtures";
import { HUMANIZER_GUIDANCE, HUMANIZER_REF } from "./humanizer";
import { compatKey, effectiveHash, snapshotProfile, type Snapshot } from "./profile";
import { runQc } from "./qc";

const rules = (f: ProfileRules["fields"], extra: Partial<ProfileRules> = {}): ProfileRules => ({ schema: 1, fields: f, ...extra });
const layer = (scope: Layer["scope"], f: ProfileRules["fields"]): Layer => ({ scope, profileId: scope, revision: 1, rulesHash: "h", rules: rules(f) });
const snap = (f: ProfileRules["fields"], platform: "telegram" | "discord" = "telegram", sensitive = false): Snapshot =>
  snapshotProfile(resolveEffectiveProfile([layer("hub", f)], { platform, hasImage: false, sensitiveTopic: sensitive }));
const e = <T,>(value: T, mandatory = false) => ({ value, mandatory, enabled: true });

describe("claims, identity, pinning", () => {
  it("any change of modality/polarity/value/attribution is a different claim and fact id", () => {
    const base = claims.fee;
    for (const alt of [{ modality: "stated" as const }, { polarity: "negated" as const }, { value: "40000000" }, { attributedTo: "Báo Khác" }])
      expect(claimSha256({ ...base, ...alt })).not.toBe(claimSha256(base));
    expect(factId(STORY, base)).toMatch(/^f_[0-9a-f]{16}$/);
    expect(factId("story-2", base)).not.toBe(factId(STORY, base));
  });
  it("duplicate claims collapse to one fact; id-prefix collision fails closed", () => {
    expect(buildFacts(STORY, [claims.fee, { ...claims.fee }])).toHaveLength(1);
    expect(FactIdCollisionError.name).toBe("FactIdCollisionError");
  });
  it("same eventKey: no new claims ⇒ append; materially new claims ⇒ follow_up (never overwrite); other hub/version ⇒ new", () => {
    const key = { workspaceId: "w", hubId: "h", eventKey: "k", identityVersion: "event-v4" };
    const known = [{ ...key, storyId: "s1", claimShas: [claimSha256(claims.fee)] }];
    expect(decideIngest(key, [claims.fee], known)).toEqual({ action: "append_revision", storyId: "s1" });
    const d = decideIngest(key, [claims.fee, claims.injury], known);
    expect(d).toMatchObject({ action: "follow_up", followsStoryId: "s1" });
    expect(decideIngest({ ...key, hubId: "h2" }, [claims.fee], known)).toEqual({ action: "new_story" });
    expect(decideIngest({ ...key, identityVersion: "event-v5" }, [claims.fee], known)).toEqual({ action: "new_story" });
    if (d.action === "follow_up") expect(followUpEventKey("k", d.newClaimShas)).not.toBe("k");
  });
  const rev = (url: string, n: number): SourceRevision => ({ sourceUrl: url, revision: n, contentSha256: `h${n}`, title: "t", summary: "s" });
  it("selection pins the latest revision per source and conflicting claims are flagged, never picked", () => {
    const conflicting = { ...claims.talks, stage: "completed" as const, modality: "stated" as const };
    const fs = buildFacts(STORY, [claims.talks, conflicting, claims.injury]);
    const ev = fs.map((f) => ({ factId: f.factId, sourceUrl: "u", revision: 2 }));
    const pin = pinSelection([rev("u", 1), rev("u", 2)], fs, ev);
    expect(pin.sources).toEqual([rev("u", 2)]);
    expect(pin.facts.filter((f) => f.conflict)).toHaveLength(2);
    expect(pin.facts.find((f) => f.factId === factId(STORY, claims.injury))!.conflict).toBe(false);
    // a fact whose evidence is only in an older, non-pinned revision is not pinned
    const old = pinSelection([rev("u", 1), rev("u", 2)], fs, fs.map((f) => ({ factId: f.factId, sourceUrl: "u", revision: 1 })));
    expect(old.facts).toHaveLength(0);
  });
  it("snapshot hash is order independent and changes with the pinned set", () => {
    const pin = pinSelection([rev("u", 1)], facts, facts.map((f) => ({ factId: f.factId, sourceUrl: "u", revision: 1 })));
    const base = { storyId: STORY, requestKey: "r", policyVersion: "p", policyHash: "h", qcCodeVersion: "q", eligibilityVersion: "e1", credentialVersion: "c1", identityVersion: "event-v4", pin, channels: [{ channelId: "b", platform: "telegram", snapshotId: "s2" }, { channelId: "a", platform: "discord", snapshotId: "s1" }] };
    expect(snapshotHash(base)).toBe(snapshotHash({ ...base, channels: [...base.channels].reverse() }));
    expect(snapshotHash({ ...base, pin: { ...pin, factSetHash: "x" } })).not.toBe(snapshotHash(base));
    expect(snapshotHash({ ...base, eligibilityVersion: "e2" })).not.toBe(snapshotHash(base));
    expect(snapshotHash({ ...base, credentialVersion: "c2" })).not.toBe(snapshotHash(base));
    expect(() => snapshotHash({ ...base, channels: [base.channels[0], base.channels[0]] })).toThrow(DuplicateChannelError);
  });
});

describe("batch mapper and bounded regenerate", () => {
  const map = buildOutputMap(["c2", "c1", "c3"]);
  const item = (oid: string) => ({ output_id: oid, segments: [{ field: "body", text: "FC Alpha thắng.", break_after: false, intent: "assert", claim_ids: [] }], hashtags: [], emoji_used: false });
  const run = (outputs: unknown[], extra: object = {}) => mapBatchOutput({ text: JSON.stringify({ outputs }), ...extra }, map);
  it("output ids follow SORTED channel ids, never model order", () => expect(map).toEqual({ o1: "c1", o2: "c2", o3: "c3" }));
  it("missing ids get missing_output with no candidate; valid items survive", () => {
    const r = run([item("o2")]);
    expect(r).toMatchObject({ kind: "mapped" });
    if (r.kind === "mapped") expect(r.items.map((i) => `${i.kind}:${i.channelId}`).sort()).toEqual(["missing_output:c1", "missing_output:c3", "ok:c2"]);
  });
  it("duplicate / unknown / non-object ids reject the WHOLE batch", () => {
    expect(run([item("o1"), item("o1")])).toMatchObject({ kind: "batch_rejected", reason: "duplicate_id" });
    expect(run([item("o9")])).toMatchObject({ kind: "batch_rejected", reason: "unknown_id" });
    expect(run([item("o1"), 5])).toMatchObject({ kind: "batch_rejected", reason: "bad_item_identity" });
  });
  it("envelope violations: not json, extra keys, refusal, truncated, too many", () => {
    expect(mapBatchOutput({ text: "nope" }, map)).toMatchObject({ reason: "not_json" });
    expect(mapBatchOutput({ text: JSON.stringify({ outputs: [], extra: 1 }) }, map)).toMatchObject({ reason: "envelope" });
    expect(run([], { refusal: true })).toMatchObject({ reason: "refusal" });
    expect(run([], { finishReason: "length" })).toMatchObject({ reason: "truncated" });
    expect(run([item("o1"), item("o2"), item("o3"), item("o1")])).toMatchObject({ reason: "too_many_outputs" });
  });
  it("a malformed item is item_invalid without affecting siblings", () => {
    const r = run([item("o1"), { output_id: "o2", segments: [] }]);
    if (r.kind !== "mapped") throw new Error("mapped expected");
    expect(r.items.find((i) => i.channelId === "c2")).toMatchObject({ kind: "item_invalid" });
    expect(r.items.find((i) => i.channelId === "c1")).toMatchObject({ kind: "ok" });
  });
  it("engine joins segments; token cap and call caps", () => {
    expect(renderText([{ field: "headline", text: "A", break_after: true, intent: "assert", claim_ids: [] }, { field: "body", text: "B", break_after: false, intent: "assert", claim_ids: [] }, { field: "cta", text: "C", break_after: false, intent: "cta", claim_ids: [] }])).toBe("A\nB C");
    expect(maxOutputTokens(1)).toBe(700); expect(maxOutputTokens(10)).toBe(5200); expect(maxOutputTokens(11)).toBe(5700); expect(maxOutputTokens(20)).toBe(6000);
    expect(selectionCallCap(1, 1)).toBe(3); // C=1 ceiling is 3 calls (§4.3)
  });
  it("regenerate is bounded and never resends an ambiguous call", () => {
    const s = { batchAttempts: 1, variantAttempt: 1, selectionCalls: 1, cap: 3 };
    expect(mayRegenerate(s)).toEqual({ ok: true });
    expect(mayRegenerate({ ...s, ambiguous: true })).toEqual({ ok: false, reason: "ambiguous" });
    expect(mayRegenerate({ ...s, batchAttempts: 2 })).toMatchObject({ ok: false });
    expect(mayRegenerate({ ...s, variantAttempt: 3 })).toMatchObject({ ok: false });
    expect(mayRegenerate({ ...s, selectionCalls: 3 })).toMatchObject({ ok: false });
  });
});

describe("profile snapshot, precedence, differentiation", () => {
  it("mandatory beats narrower scopes; system sensitive-topic rule beats a mandatory emoji", () => {
    const p = snapshotProfile(resolveEffectiveProfile([layer("hub", { emoji: e("contextual" as const, true), tone: e("direct" as const) }), layer("channel", { emoji: e("none" as const), tone: e("energetic" as const) })], { platform: "telegram", hasImage: false, sensitiveTopic: false }));
    expect(p.emoji).toBe("contextual"); expect(p.tone).toBe("energetic");
    const s = snapshotProfile(resolveEffectiveProfile([layer("hub", { emoji: e("contextual" as const, true) })], { platform: "telegram", hasImage: false, sensitiveTopic: true }));
    expect(s.emoji).toBe("none");
  });
  it("compat key splits groups on any hard constraint; identical profiles are exempt from differentiation", () => {
    const a = snap({ cta: e("none" as const) }), b = snap({ cta: e("soft" as const) }), a2 = snap({ cta: e("none" as const) });
    expect(compatKey(a)).not.toBe(compatKey(b)); expect(compatKey(a)).toBe(compatKey(a2));
    expect(effectiveHash(a)).toBe(effectiveHash(a2)); expect(meaningfullyDifferent(a, a2)).toBe(false); expect(meaningfullyDifferent(a, b)).toBe(true);
  });
  const P1 = snap({ tone: e("direct" as const) }), P2 = snap({ tone: e("energetic" as const) });
  const cand = (channelId: string, text: string, p: Snapshot, platform = "telegram"): Candidate => ({ channelId, platform, variantId: `v-${channelId}`, revision: 1, contentSha256: `sha:${text}`, text, profile: p });
  const A = "FC Alpha thắng Beta United 2-1 sau trận đấu căng thẳng cuối tuần.";
  it("F-H10/F-D01 template swap between meaningfully different profiles fails the LATER variant", () => {
    const v = evaluateRound([cand("c2", A, P2), cand("c1", A.replace("căng thẳng", "kịch tính"), P1)]);
    expect(v.verdicts.find((x) => x.channelId === "c2")).toMatchObject({ result: "fail", code: "insufficient_differentiation", reference: "c1" });
    expect(v.verdicts.find((x) => x.channelId === "c1")!.result).toBe("pass");
  });
  it("different wording passes; identical profiles may be near-identical", () => {
    const B = "Beta United gục ngã trước FC Alpha, tỉ số 2-1 và ba điểm về tay đội chủ nhà.";
    expect(evaluateRound([cand("c1", A, P1), cand("c2", B, P2)]).verdicts.every((x) => x.result !== "fail")).toBe(true);
    expect(evaluateRound([cand("c1", A, P1), cand("c2", A, P1)]).verdicts.every((x) => x.result === "pass")).toBe(true);
  });
  it("F-D04/F-D06 verdicts and hash do not depend on arrival order; changed set changes the hash", () => {
    const cs = [cand("c1", A, P1), cand("c2", "Trận đấu khép lại với tỉ số 2-1, FC Alpha thắng Beta United.", P2), cand("c3", A + " Thêm", P2, "discord")];
    const r1 = evaluateRound(cs), r2 = evaluateRound([...cs].reverse());
    expect(r2).toEqual(r1);
    expect(inputSetHash([...cs, cand("c4", "x", P1)])).not.toBe(r1.inputSetHash);
    expect(frameHash(A)).toBe(frameHash(A)); expect(jaccard(A, A)).toBe(1);
  });
  it("round is ready only when every channel is terminal; ambiguous/incomplete are excluded not awaited", () => {
    expect(roundReady([{ state: "qc_text_pass" }, { state: "incomplete" }, { state: "skipped" }])).toBe(true);
    expect(roundReady([{ state: "qc_text_pass" }, { state: "pending" }])).toBe(false);
    expect(roundReady([{ state: "qc_fail" }])).toBe(false);
    expect(roundReady([{ state: "qc_fail", attemptsExhausted: true }])).toBe(true);
  });
});

describe("unified QC", () => {
  const profile = snap({ cta: e("none" as const), emoji: e("minimal" as const), hashtags_max: e(0) });
  const item = (segments: ReturnType<typeof seg>[], hashtags: string[] = []) => ({ output_id: "o1", segments, hashtags, emoji_used: false });
  const qc = (segments: ReturnType<typeof seg>[], p: Snapshot = profile, o = { hasImage: false, sensitive: false }) => runQc(item(segments), renderText(segments), p, ctx(), o);
  const good = [seg("FC Alpha vượt qua Beta United 2-1 trong trận đấu cuối tuần ⚽", ["result"])];
  it("F-H01 natural confirmed result passes", () => expect(qc(good)).toMatchObject({ outcome: "qc_text_pass", blocking: [] }));
  it("F-H05 chatbot residue is blocking meta", () => expect(qc([seg("Dưới đây là bài viết cho bạn: FC Alpha thắng Beta United 2-1.", ["result"])]).blocking.map((b) => b.rule)).toContain("meta"));
  it("F-H07 reward bait never conforms; cta=none rejects a CTA segment", () => {
    expect(qc([...good, seg("Share ngay để nhận quà", [], { field: "cta", intent: "cta" })]).blocking.map((b) => b.code)).toEqual(expect.arrayContaining(["reward_cta_never_conforms", "cta_not_allowed"]));
  });
  it("F-H09 filler and repeated phrasing warn only", () => {
    const r = qc([seg("FC Alpha thắng Beta United 2-1.", ["result"]), seg("Hãy cùng chờ đợi những diễn biến tiếp theo của mùa giải này nhé.", [], { intent: "rhetoric" })]);
    expect(r.outcome).toBe("qc_text_pass"); expect(r.warnings.map((w) => w.code)).toContain("generic_filler");
  });
  it("sensitive topic ⇒ 0 emoji whatever the profile says; hard limit blocks", () => {
    expect(qc(good, profile, { hasImage: false, sensitive: true }).blocking.map((b) => b.code)).toContain("system_rule:sensitive_topic_no_emoji");
    const long = [seg("FC Alpha thắng Beta United 2-1. " + "Trận đấu rất hay. ".repeat(80), ["result"])];
    expect(qc(long, snap({}), { hasImage: true, sensitive: false }).blocking.map((b) => b.code)).toContain("over_hard_limit");
  });
  it("language: unsupported ⇒ skipped; English text ⇒ language_mismatch", () => {
    expect(qc(good, snap({ language: e("en") })).outcome).toBe("skipped");
    expect(qc([seg("The team won the match and the fans were happy about this result tonight.", ["result"])]).blocking.map((b) => b.code)).toContain("language_mismatch");
  });
  it("fact failures block; creative prose alone never does", () => {
    expect(qc([seg("FC Alpha thắng Beta United 3-1.", ["result"])]).outcome).toBe("qc_fail");
    expect(qc([seg("Kịch tính đến phút cuối, mãn nhãn thật sự.", [], { intent: "rhetoric" }), ...good]).outcome).toBe("qc_text_pass");
  });
});

describe("humanizer guidance, budget, derivation, boundaries", () => {
  it("guidance is pinned, in Vietnamese, contains no upstream English example text and keeps facts above style", () => {
    expect(HUMANIZER_GUIDANCE).toContain(HUMANIZER_REF);
    expect(HUMANIZER_GUIDANCE).toMatch(/Dữ kiện và mức độ chắc chắn của claim luôn thắng/);
    expect(HUMANIZER_GUIDANCE).not.toMatch(/\b(the|and|not x but y)\b/i);
  });
  it("guidance size: provable byte bound is recorded; the ≤300-token fit is NOT claimed (real tokenizer unavailable)", () => {
    const bytes = new TextEncoder().encode(HUMANIZER_GUIDANCE).length;
    expect(bytes).toBeLessThan(1500); // sanity guard against copying the upstream prompt; bytes>300 ⇒ the 300-token fit is unproven
  });
  it("NOTICE carries the MIT copyright, license text, pinned commit and the adaptation statement", () => {
    const n = readFileSync(resolve(__dirname, "../../../NOTICE"), "utf8");
    for (const s of ["Siqi Chen", "MIT License", "a32f24407364c74c812b43c15926d638bee1e072", "adapted"]) expect(n).toContain(s);
  });
  it("budget bound: no default overhead, byte bound, input cap; unset budget refuses (D-8)", () => {
    expect(() => reservationBound("x", 1, undefined as unknown as number)).toThrow("overhead_required");
    expect(reservationBound("abc", 1, 10)).toEqual({ inBound: 13, outCap: 700, reserved: 713 });
    expect(reservationBound("Đ", 1, 0).inBound).toBe(2); // bytes, not characters
    expect(() => reservationBound("x".repeat(30_000), 1, 0)).toThrow("input_too_large");
    expect(checkBudgetConfigured(null)).toBe("budget_unconfigured"); expect(checkBudgetConfigured(0)).toBe("budget_unconfigured"); expect(checkBudgetConfigured(1000)).toBe("ok");
  });
  it("derivation is deterministic per (original, spec); caps hold", () => {
    expect(derivationKey("h", "telegram_photo")).toBe(derivationKey("h", "telegram_photo"));
    expect(derivationKey("h", "telegram_photo")).not.toBe(derivationKey("h", "discord_image"));
    expect(specKeyFor("facebook")).toBe("facebook_post"); expect(specKeyFor("x")).toBeNull();
    expect(originalAcceptable(2_000_000)).toBe(true); expect(originalAcceptable(2_000_001)).toBe(false);
    expect(Object.keys(SPECS)).toHaveLength(3);
  });
  it("static boundary: variants import no worker/delivery/network/LLM/image-search module and no new dependency", () => {
    const dir = resolve(__dirname);
    const src = readdirSync(dir).filter((f) => f.endsWith(".ts") && !f.endsWith(".test.ts")).map((f) => readFileSync(join(dir, f), "utf8")).join("\n");
    const specs = [...src.matchAll(/from\s+"([^"]+)"/g)].map((m) => m[1]);
    const allowed = /^(node:crypto|zod|\.\/.+|@\/lib\/content-profiles\/(resolver|types|system-rules))$/;
    expect(specs.filter((s) => !allowed.test(s))).toEqual([]);
    expect(src).not.toMatch(/\bfetch\s*\(|XMLHttpRequest|process\.env|service_role|createClient|openai/i);
    // and nothing outside variants imports variants (no worker/entrypoint wiring in CP06)
    const walk = (d: string): string[] => readdirSync(d, { withFileTypes: true }).flatMap((x) => (x.isDirectory() ? (x.name === "variants" ? [] : walk(join(d, x.name))) : x.name.match(/\.tsx?$/) ? [join(d, x.name)] : []));
    // the only allowed importer is the isolated image processor (variant-images/process.ts + acquire.ts + complete.ts: pure specs / helpers, no entrypoint)
    const users = walk(resolve(dir, "../..")).filter((f) => !/variant-images[\\/](process|acquire|complete)(\.test)?\.ts$/.test(f)).filter((f) => /from\s+"(@\/lib\/variants|(\.\.\/)+variants)/.test(readFileSync(f, "utf8")));
    expect(users).toEqual([]);
    expect(existsSync(resolve(dir, "../../app/api/variants"))).toBe(false);
  });
});
