import { technicalLimit, systemRulesFor } from "./system-rules";
import { FIELD_KEYS, SCOPES, type EffectiveProfile, type FieldKey, type FieldResolution, type FieldValues, type Layer, type ResolveContext, type Scope } from "./types";

export class ResolveError extends Error {
  constructor(public readonly code: "duplicate_scope" | "scope_order" | "platform_mismatch") {
    super(code);
  }
}

/**
 * Pure, deterministic resolver. No I/O, no clock, no randomness, no LLM. Same layers + context => byte-identical result.
 *
 * Precedence per field, scopes visited broadest -> narrowest (HUB, Platform, Brand, Channel):
 *  1. Global switch: if the HUB-scope layer has `editorial_disabled`, EVERY editorial field is `disabled_all`; per-rule states are
 *     untouched (turning the switch off restores exactly the previous per-rule states).
 *  2. A layer entry for a field is IGNORED (and logged in `blocked`) when an ancestor already fixed the field as
 *     `mandatory` (enabled mandatory wins) or `disabled` (no hidden inherited reactivation by a narrower scope).
 *  3. Otherwise an entry with enabled=false disables the field from this scope downwards; enabled=true sets the value
 *     (mandatory entries lock it for narrower scopes). Narrower ordinary entries override broader ordinary ones.
 *  4. SYSTEM rules are applied last and always win: technical cap on target_length, emoji=none on sensitive topics.
 *     They are code constants, so nothing in `layers` can reference, disable or weaken them.
 * Missing scopes are simply absent (no fallback invented); callers must reject archived/ambiguous bindings BEFORE calling
 * (database `channel_profile_ancestors` does); here duplicates or wrong order are rejected.
 */
export function resolveEffectiveProfile(layers: readonly Layer[], ctx: ResolveContext): EffectiveProfile {
  const seen = new Set<Scope>();
  let last = -1;
  for (const l of layers) {
    const idx = SCOPES.indexOf(l.scope);
    if (seen.has(l.scope)) throw new ResolveError("duplicate_scope");
    if (idx <= last) throw new ResolveError("scope_order");
    seen.add(l.scope);
    last = idx;
  }

  const hub = layers.find((l) => l.scope === "hub");
  const disabledAll = hub?.rules.editorial_disabled === true;
  const warnings: string[] = [];
  const limit = technicalLimit(ctx.platform, ctx.hasImage);
  const ids = new Set(systemRulesFor(ctx.platform).map((r) => r.id));

  const fields: FieldResolution[] = FIELD_KEYS.map((field): FieldResolution => {
    const res: FieldResolution = { field, status: "unset", blocked: [], systemAdjustments: [] };
    if (disabledAll) { res.status = "disabled_all"; return res; }
    for (const layer of layers) {
      const entry = layer.rules.fields[field];
      if (!entry) continue;
      if (res.status === "mandatory") { res.blocked.push({ scope: layer.scope, reason: "mandatory_above" }); continue; }
      if (res.status === "disabled") { res.blocked.push({ scope: layer.scope, reason: "disabled_above" }); continue; }
      if (!entry.enabled) { res.status = "disabled"; res.from = layer.scope; delete res.value; continue; }
      res.status = entry.mandatory ? "mandatory" : "value";
      res.value = entry.value as FieldValues[FieldKey];
      res.from = layer.scope;
    }
    return res;
  });

  const get = (key: FieldKey) => fields.find((f) => f.field === key)!;

  // SYSTEM constraints (always applied, independent of any toggle).
  const target = get("target_length");
  if (typeof target.value === "number" && target.value > limit.hardLimit) {
    target.value = limit.hardLimit;
    target.systemAdjustments.push(limit.ruleId);
    warnings.push("target_length_capped_by_system_limit");
  }
  const emoji = get("emoji");
  if (ctx.sensitiveTopic) {
    // System constraint: wins over any editorial state, including a mandatory one and the Owner's "disable all" switch.
    // Under disabled_all the editorial field stays disabled_all with no editorial value (rule states untouched); the effective
    // constraint is exposed explicitly through `systemConstraints.emoji` and `systemAdjustments`.
    if (emoji.status !== "disabled_all") {
      emoji.value = "none";
      if (emoji.status === "disabled" || emoji.status === "unset") emoji.status = "value";
    }
    emoji.systemAdjustments.push("sensitive_topic_no_emoji");
  }
  const fmt = get("format");
  // Markdown is not a verified Facebook post format [U]: keep the editorial value but flag it instead of inventing support.
  if (ctx.platform === "facebook" && fmt.value === "markdown") warnings.push("markdown_unverified_on_facebook");
  if (ctx.platform === "facebook") warnings.push("facebook_policy_unverified");
  if (ids.has("platform_content_policies_unverified")) warnings.push("platform_policies_unverified");

  return {
    platform: ctx.platform,
    fields,
    editorialDisabledAll: disabledAll,
    systemRuleIds: [...ids].sort(),
    systemConstraints: { emoji: ctx.sensitiveTopic ? "none" : null },
    technical: { hardLimit: limit.hardLimit, limitKind: limit.limitKind, metric: "utf16_code_units_adapter" },
    warnings: [...new Set(warnings)].sort(),
  };
}
