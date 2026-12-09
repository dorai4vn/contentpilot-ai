import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import { ResolveError, resolveEffectiveProfile } from "./resolver";
import { POLICY_VERSION, SYSTEM_RULES, policyHash, systemRulesFor, technicalLimit } from "./system-rules";
import { FIELD_KEYS, SCOPES, type FieldEntry, type FieldKey, type Layer, type ProfileRules, type ResolveContext, type Scope } from "./types";

const ctx: ResolveContext = { platform: "telegram", hasImage: false, sensitiveTopic: false };
const e = <K extends FieldKey>(value: FieldEntry<K>["value"], o: Partial<Pick<FieldEntry, "mandatory" | "enabled">> = {}): FieldEntry<K> => ({ value, mandatory: false, enabled: true, ...o });
const layer = (scope: Scope, fields: ProfileRules["fields"], extra: Partial<ProfileRules> = {}, revision = 1): Layer =>
  ({ scope, profileId: `p-${scope}`, revision, rulesHash: "h", rules: { schema: 1, fields, ...extra } });
const field = (layers: Layer[], key: FieldKey, c: ResolveContext = ctx) => resolveEffectiveProfile(layers, c).fields.find((f) => f.field === key)!;

describe("resolver: precedence HUB -> Platform -> Brand -> Channel", () => {
  it("narrower ordinary values override broader ones, with provenance", () => {
    const r = field([layer("hub", { tone: e("neutral") }), layer("platform", { tone: e("direct") }), layer("channel", { tone: e("careful") })], "tone");
    expect(r).toMatchObject({ status: "value", value: "careful", from: "channel" });
  });
  it("unset when no scope defines the field (no invented fallback)", () => {
    expect(field([layer("hub", {})], "tone")).toMatchObject({ status: "unset" });
    expect(field([], "tone").value).toBeUndefined();
  });
  it("golden: Telegram preset + brand + channel override", () => {
    const eff = resolveEffectiveProfile([
      layer("hub", { language: e("vi") }, { editorial_disabled: false }),
      layer("platform", { tone: e("direct"), target_length: e(600), emoji: e("contextual"), hashtags_max: e(2) }),
      layer("brand", { tone: e("energetic", { mandatory: true }) }),
      layer("channel", { tone: e("careful"), hashtags_max: e(0) }),
    ], ctx);
    expect(eff.fields.filter((f) => f.status !== "unset").map((f) => [f.field, f.status, f.value, f.from, f.blocked.map((b) => `${b.scope}:${b.reason}`)])).toEqual([
      ["language", "value", "vi", "hub", []],
      ["tone", "mandatory", "energetic", "brand", ["channel:mandatory_above"]],
      ["target_length", "value", 600, "platform", []],
      ["emoji", "value", "contextual", "platform", []],
      ["hashtags_max", "value", 0, "channel", []],
    ]);
    expect(eff.technical).toEqual({ hardLimit: 4096, limitKind: "text", metric: "utf16_code_units_adapter" });
  });
  it("rejects duplicate or misordered layers", () => {
    expect(() => resolveEffectiveProfile([layer("hub", {}), layer("hub", {})], ctx)).toThrow(ResolveError);
    expect(() => resolveEffectiveProfile([layer("channel", {}), layer("hub", {})], ctx)).toThrow(ResolveError);
  });
});

describe("resolver: mandatory EDITORIAL rules", () => {
  it("an enabled mandatory rule beats every narrower scope (admin bypass via lower scopes denied)", () => {
    const r = field([layer("platform", { cta: e("none", { mandatory: true }) }), layer("brand", { cta: e("direct") }), layer("channel", { cta: e("soft", { mandatory: true }) })], "cta");
    expect(r).toMatchObject({ status: "mandatory", value: "none", from: "platform" });
    expect(r.blocked.map((b) => b.scope)).toEqual(["brand", "channel"]);
  });
  it("owner disabling the mandatory rule itself disables it; value is kept in data, not in the result", () => {
    const r = field([layer("platform", { cta: e("none", { mandatory: true, enabled: false }) }), layer("channel", { cta: e("direct") })], "cta");
    expect(r.status).toBe("disabled");
    expect(r.value).toBeUndefined();
    expect(r.blocked).toEqual([{ scope: "channel", reason: "disabled_above" }]); // no hidden inherited reactivation
  });
  it("a disabled ordinary rule stays disabled for narrower scopes, but narrower disable does not affect broader", () => {
    expect(field([layer("hub", { hook: e("fact", { enabled: false }) }), layer("channel", { hook: e("question") })], "hook").status).toBe("disabled");
    expect(field([layer("hub", { hook: e("fact") }), layer("channel", { hook: e("question", { enabled: false }) })], "hook").status).toBe("disabled");
  });
  it("HUB-wide switch disables ALL editorial rules, mandatory included, and ignores narrower re-enabling", () => {
    const layers = [layer("hub", { tone: e("neutral", { mandatory: true }) }, { editorial_disabled: true }), layer("channel", { tone: e("careful"), cta: e("soft") })];
    const eff = resolveEffectiveProfile(layers, ctx);
    expect(eff.editorialDisabledAll).toBe(true);
    expect(eff.fields.every((f) => f.status === "disabled_all" && f.value === undefined)).toBe(true);
  });
  it("switching ALL back on restores the exact per-rule states (switch does not rewrite rules)", () => {
    const fields: ProfileRules["fields"] = { tone: e("neutral", { mandatory: true }), hook: e("fact", { enabled: false }) };
    const off = resolveEffectiveProfile([layer("hub", fields, { editorial_disabled: true })], ctx);
    const on = resolveEffectiveProfile([layer("hub", fields, { editorial_disabled: false })], ctx);
    expect(off.fields.find((f) => f.field === "tone")!.status).toBe("disabled_all");
    expect(on.fields.find((f) => f.field === "tone")).toMatchObject({ status: "mandatory", value: "neutral" });
    expect(on.fields.find((f) => f.field === "hook")!.status).toBe("disabled");
  });
});

describe("resolver: SYSTEM rules always win", () => {
  it("target length is capped by the technical limit even if mandatory (Telegram caption 1024 with image, text 4096, Discord 2000)", () => {
    const l = [layer("platform", { target_length: e(5000, { mandatory: true }) })];
    expect(field(l, "target_length", { ...ctx, hasImage: true })).toMatchObject({ value: 1024, systemAdjustments: ["telegram_caption_1024"] });
    expect(field(l, "target_length")).toMatchObject({ value: 4096, systemAdjustments: ["telegram_text_4096"] });
    expect(field(l, "target_length", { ...ctx, platform: "discord" })).toMatchObject({ value: 2000, systemAdjustments: ["discord_content_2000"] });
    expect(resolveEffectiveProfile(l, ctx).warnings).toContain("target_length_capped_by_system_limit");
  });
  it("sensitive topic forces emoji none, even against a mandatory contextual rule", () => {
    const l = [layer("hub", { emoji: e("contextual", { mandatory: true }) })];
    expect(field(l, "emoji", { ...ctx, sensitiveTopic: true })).toMatchObject({ value: "none", systemAdjustments: ["sensitive_topic_no_emoji"] });
    expect(field(l, "emoji", { ...ctx, sensitiveTopic: true })).toMatchObject({ status: "mandatory" });
    // also when the rule is disabled or unset: the system constraint still yields "none"
    expect(field([layer("hub", { emoji: e("contextual", { enabled: false }) })], "emoji", { ...ctx, sensitiveTopic: true }).value).toBe("none");
  });
  it("sensitive topic + Owner 'disable all' switch: effective no-emoji system constraint is explicit and editorial rules stay disabled", () => {
    const l = [layer("hub", { emoji: e("contextual", { mandatory: true }) }, { editorial_disabled: true }), layer("channel", { emoji: e("minimal") })];
    const sensitive = resolveEffectiveProfile(l, { ...ctx, sensitiveTopic: true });
    expect(sensitive.editorialDisabledAll).toBe(true);
    expect(sensitive.systemConstraints).toEqual({ emoji: "none" });
    expect(sensitive.fields.find((f) => f.field === "emoji")).toMatchObject({ status: "disabled_all", systemAdjustments: ["sensitive_topic_no_emoji"] });
    expect(sensitive.fields.every((f) => f.status === "disabled_all" && f.value === undefined)).toBe(true);
    expect(sensitive.systemRuleIds).toContain("sensitive_topic_no_emoji");
    // non-sensitive: no system emoji constraint; switching ALL back on keeps the system constraint and restores editorial state
    expect(resolveEffectiveProfile(l, ctx).systemConstraints).toEqual({ emoji: null });
    const on = resolveEffectiveProfile([layer("hub", { emoji: e("contextual", { mandatory: true }) }, { editorial_disabled: false })], { ...ctx, sensitiveTopic: true });
    expect(on.systemConstraints).toEqual({ emoji: "none" });
    expect(on.fields.find((f) => f.field === "emoji")).toMatchObject({ status: "mandatory", value: "none" });
  });
  it("disabling all editorial rules cannot remove system rules, and unknown policy is flagged, not certified", () => {
    const eff = resolveEffectiveProfile([layer("hub", {}, { editorial_disabled: true })], { ...ctx, platform: "facebook" });
    expect(eff.systemRuleIds).toEqual(systemRulesFor("facebook").map((r) => r.id).sort());
    expect(eff.systemRuleIds).toContain("sensitive_topic_no_emoji");
    expect(eff.systemRuleIds).toContain("delivery_protections");
    expect(eff.warnings).toEqual(expect.arrayContaining(["facebook_policy_unverified", "platform_policies_unverified"]));
    expect(eff.technical.limitKind).toBe("unverified_adapter_cap");
  });
  it("editorial data cannot reference a system rule (no field key matches a system rule id)", () => {
    const ids = new Set(SYSTEM_RULES.map((r) => r.id));
    expect(FIELD_KEYS.some((k) => ids.has(k))).toBe(false);
  });
});

/** Deterministic PRNG (mulberry32): property tests without a new dependency. */
function rng(seed: number) { return () => { seed = (seed + 0x6d2b79f5) | 0; let t = Math.imul(seed ^ (seed >>> 15), 1 | seed); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; }; }
const VALUES: { [K in FieldKey]: FieldEntry<K>["value"][] } = {
  language: ["vi", "en"], audience: ["fans", "casual"], tone: ["neutral", "direct", "careful"], hook: ["none", "fact", "question"], target_length: [300, 600, 5000],
  format: ["plain", "markdown"], emoji: ["none", "minimal", "contextual"], hashtags_max: [0, 2, 5], cta: ["none", "soft", "direct"], preferred_terms: [["a"], ["b"]], avoided_terms: [["x"], []],
};
function randomLayers(r: () => number): Layer[] {
  return SCOPES.filter(() => r() < 0.8).map((scope) => {
    const fields: Record<string, FieldEntry> = {};
    for (const k of FIELD_KEYS) if (r() < 0.4) { const vs = VALUES[k] as unknown[]; fields[k] = { value: vs[Math.floor(r() * vs.length)] as never, mandatory: r() < 0.25, enabled: r() < 0.8 }; }
    return layer(scope, fields as ProfileRules["fields"], scope === "hub" ? { editorial_disabled: r() < 0.15 } : {});
  });
}

describe("resolver: properties (500 seeded random profiles)", () => {
  const r = rng(0xc05);
  const cases = Array.from({ length: 500 }, () => ({ layers: randomLayers(r), platform: (["telegram", "discord", "facebook"] as const)[Math.floor(r() * 3)], hasImage: r() < 0.5, sensitiveTopic: r() < 0.3 }));
  it("is deterministic and does not mutate its input", () => {
    for (const c of cases) {
      const frozen = JSON.stringify(c.layers);
      const a = resolveEffectiveProfile(c.layers, c);
      const b = resolveEffectiveProfile(JSON.parse(frozen) as Layer[], c);
      expect(JSON.stringify(a)).toBe(JSON.stringify(b));
      expect(JSON.stringify(c.layers)).toBe(frozen);
    }
  });
  it("system constraints hold for every input: cap respected, sensitive => emoji none, all system rules listed", () => {
    for (const c of cases) {
      const eff = resolveEffectiveProfile(c.layers, c);
      const len = eff.fields.find((f) => f.field === "target_length")!.value;
      if (typeof len === "number") expect(len).toBeLessThanOrEqual(technicalLimit(c.platform, c.hasImage).hardLimit);
      const emoji = eff.fields.find((f) => f.field === "emoji")!;
      if (c.sensitiveTopic && !eff.editorialDisabledAll) expect(emoji.value).toBe("none");
      expect(eff.systemConstraints.emoji).toBe(c.sensitiveTopic ? "none" : null);
      expect(eff.systemRuleIds).toEqual(systemRulesFor(c.platform).map((x) => x.id).sort());
    }
  });
  it("an enabled mandatory ancestor always wins over narrower scopes (unless the system adjusts it) and global disable wins over everything editorial", () => {
    for (const c of cases) {
      const eff = resolveEffectiveProfile(c.layers, c);
      const hubOff = c.layers.find((l) => l.scope === "hub")?.rules.editorial_disabled === true;
      for (const f of eff.fields) {
        if (hubOff) { expect(f.status).toBe("disabled_all"); continue; }
        // first scope with an entry that is not itself blocked: if it is enabled+mandatory, its value must be the result (modulo system adjustments).
        let fixed: Layer | undefined; let disabled = false;
        for (const l of c.layers) {
          const en = l.rules.fields[f.field]; if (!en) continue;
          if (fixed || disabled) break;
          if (!en.enabled) disabled = true; else if (en.mandatory) fixed = l;
        }
        if (fixed && f.systemAdjustments.length === 0) expect(f.value).toEqual(fixed.rules.fields[f.field]!.value);
        if (disabled) expect(f.status === "disabled" || f.field === "emoji").toBe(true);
      }
    }
  });
  it("narrower scopes cannot change the result of a field fixed by an ancestor (admin bypass via lower scopes)", () => {
    for (const c of cases) {
      const base = resolveEffectiveProfile(c.layers, c);
      const mutated = c.layers.map((l) => (l.scope === "channel" ? { ...l, rules: { ...l.rules, fields: Object.fromEntries(FIELD_KEYS.map((k) => [k, e(VALUES[k][0] as never)])) as ProfileRules["fields"] } } : l));
      const other = resolveEffectiveProfile(mutated, c);
      for (const f of base.fields) {
        if (f.status === "mandatory" || f.status === "disabled" || f.status === "disabled_all") {
          if (f.from !== "channel") expect(other.fields.find((x) => x.field === f.field)!.value).toEqual(f.value);
        }
      }
    }
  });
});

describe("system rules catalogue and policy version", () => {
  it("every platform rule is verified/adapter/internal/unverified and unverified ones are flagged, never invented", () => {
    for (const r of SYSTEM_RULES) {
      if (r.verification === "verified") { expect(r.source).toMatch(/^https:\/\//); expect(r.verifiedAt).toBe("2026-12-08"); }
      if (r.verification === "unverified") expect(r.summary).toContain("[U]");
    }
    expect(SYSTEM_RULES.filter((x) => x.verification === "unverified").length).toBeGreaterThanOrEqual(3);
  });
  it("technical limits follow the verified API semantics", () => {
    expect(technicalLimit("telegram", true).hardLimit).toBe(1024);
    expect(technicalLimit("telegram", false).hardLimit).toBe(4096);
    expect(technicalLimit("discord", true).hardLimit).toBe(2000);
    expect(technicalLimit("facebook", false).limitKind).toBe("unverified_adapter_cap");
  });
  it("policy hash is stable and equals the value registered by the migration (a rule change needs a new version + migration)", () => {
    const sql = readFileSync(join(process.cwd(), "supabase/migrations/20261210090000_cp05_content_profiles.sql"), "utf8");
    expect(sql).toContain(`('${POLICY_VERSION}', '${policyHash()}')`);
    expect(policyHash()).toMatch(/^[0-9a-f]{64}$/);
  });
});
