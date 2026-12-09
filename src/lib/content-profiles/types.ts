/**
 * Content Profiles (CP05) — shared pure types. No I/O here. See docs/architecture/CP05_PLATFORM_INTELLIGENCE_AND_CONTENT_PROFILES.md.
 *
 * Two DISTINCT kinds of rules exist and must never be mixed:
 *  - EDITORIAL rules: bounded, typed preset fields stored per profile revision (data). Owner-controlled when `mandatory`,
 *    individually disable-able and bulk disable-able by the Owner only.
 *  - SYSTEM rules: immutable constraints defined in code (`system-rules.ts`). No role, scope or toggle can weaken them.
 */
export const PLATFORMS = ["telegram", "discord", "facebook"] as const;
export type Platform = (typeof PLATFORMS)[number];

/** Precedence order, lowest index = broadest scope. A narrower scope may override only ordinary (non-mandatory) fields. */
export const SCOPES = ["hub", "platform", "brand", "channel"] as const;
export type Scope = (typeof SCOPES)[number];

export const TONES = ["neutral", "direct", "energetic", "community", "editorial", "careful"] as const;
export const HOOKS = ["none", "question", "fact", "statement"] as const;
export const FORMATS = ["plain", "markdown"] as const;
export const EMOJI_MODES = ["none", "minimal", "contextual"] as const;
export const CTA_MODES = ["none", "soft", "direct"] as const;

/** Bounds shared with the database validator (`contentpilot_private.normalize_profile_rules`). */
export const BOUNDS = { audienceMax: 200, termMax: 40, termsMax: 20, targetLengthMax: 4096, hashtagsMax: 10, languagePattern: /^[a-z]{2,3}(-[A-Za-z0-9]{2,8}){0,2}$/ } as const;

export type FieldValues = {
  language: string;
  audience: string;
  tone: (typeof TONES)[number];
  hook: (typeof HOOKS)[number];
  /** Editorial TARGET (not a hard limit) in UTF-16 code units, the unit the current adapters measure. */
  target_length: number;
  format: (typeof FORMATS)[number];
  emoji: (typeof EMOJI_MODES)[number];
  hashtags_max: number;
  cta: (typeof CTA_MODES)[number];
  preferred_terms: string[];
  avoided_terms: string[];
};
export type FieldKey = keyof FieldValues;
export const FIELD_KEYS = ["language", "audience", "tone", "hook", "target_length", "format", "emoji", "hashtags_max", "cta", "preferred_terms", "avoided_terms"] as const satisfies readonly FieldKey[];

export type FieldEntry<K extends FieldKey = FieldKey> = {
  value: FieldValues[K];
  /** Owner-set. While enabled, a mandatory editorial rule beats every narrower scope. Never beats a SYSTEM rule. */
  mandatory: boolean;
  /** Owner-set. false = disabled in the effective editorial policy (value kept in data so restore is lossless). */
  enabled: boolean;
};

export type ProfileRules = {
  schema: 1;
  /** Only meaningful on the HUB-scope profile: master switch that disables ALL editorial rules of every scope of the HUB. */
  editorial_disabled?: boolean;
  fields: { [K in FieldKey]?: FieldEntry<K> };
};

/** One ancestor layer exactly as stored: profile id + immutable revision (never a mutable "current" pointer). */
export type Layer = {
  scope: Scope;
  profileId: string;
  revision: number;
  rulesHash: string;
  rules: ProfileRules;
};

export type ResolveContext = {
  platform: Platform;
  /** The text carries an image (Telegram caption limit applies instead of the text limit). */
  hasImage: boolean;
  /** Content classified (by a later milestone) as sensitive, e.g. bereavement. The resolver only applies the system constraint. */
  sensitiveTopic: boolean;
};

export type FieldStatus = "value" | "mandatory" | "disabled" | "disabled_all" | "unset";
export type FieldResolution = {
  field: FieldKey;
  status: FieldStatus;
  /** Effective value; absent when disabled / unset. */
  value?: FieldValues[FieldKey];
  /** Scope that supplied the winning entry (provenance). */
  from?: Scope;
  /** Narrower-scope entries that were ignored, with the reason (collision log). */
  blocked: { scope: Scope; reason: "mandatory_above" | "disabled_above" }[];
  /** System rule ids that changed the value or capped it. */
  systemAdjustments: string[];
};

export type EffectiveProfile = {
  platform: Platform;
  fields: FieldResolution[];
  editorialDisabledAll: boolean;
  /** System constraints that apply to this context (always all of them for the platform; never data driven). */
  systemRuleIds: string[];
  /**
   * Effective SYSTEM constraints, independent of editorial field state (also present when the Owner disabled all editorial rules).
   * `emoji: "none"` is set for sensitive topics; consumers MUST honour it even if the emoji field is `disabled_all`.
   */
  systemConstraints: { emoji: "none" | null };
  technical: { hardLimit: number; limitKind: "text" | "caption" | "unverified_adapter_cap"; metric: "utf16_code_units_adapter" };
  warnings: string[];
};
