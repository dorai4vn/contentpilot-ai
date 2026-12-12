import { createHash } from "node:crypto";

/**
 * CP06 step 1 — pure claim model (design §2.1–§2.2, §3.1). No I/O, no clock, no network, no LLM.
 * A fact is a bound CLAIM with provenance, not a token. Nothing here edits text or calls a provider.
 */

export const IDENTITY_VERSION = "event-v4";

export const PREDICATES = ["match_result", "transfer_fee", "transfer_status", "contract_length", "injury_duration", "availability", "appointment", "quote"] as const;
export const UNITS = ["goals", "eur", "usd", "gbp", "vnd", "days", "weeks", "months", "years", "minutes"] as const;
export const STAGES = ["interest", "talks", "agreed", "medical", "completed", "denied"] as const;
export const MODALITIES = ["stated", "reported", "rumour", "hedged"] as const;

export type Unit = (typeof UNITS)[number];
export type Predicate = (typeof PREDICATES)[number];
export type Modality = (typeof MODALITIES)[number];
export type Stage = (typeof STAGES)[number];

export type Claim = {
  subject: string;
  predicate: Predicate;
  object?: string;
  value?: string;
  unit?: Unit;
  time?: string;
  stage?: Stage;
  polarity: "affirmed" | "negated";
  modality: Modality;
  /** Party the SOURCE attributes the claim to; absent when the source asserts it in its own voice. */
  attributedTo?: string;
  /** match_result only: `directed` = home/away order derivable from the title; undirected scores can never carry a winner. */
  directed?: boolean;
  /** quote only. */
  speaker?: string;
  text?: string;
};

export function canonicalJson(value: unknown): string {
  if (Array.isArray(value)) return `[${value.map(canonicalJson).join(",")}]`;
  if (value && typeof value === "object") {
    const o = value as Record<string, unknown>;
    return `{${Object.keys(o).filter((k) => o[k] !== undefined).sort().map((k) => `${JSON.stringify(k)}:${canonicalJson(o[k])}`).join(",")}}`;
  }
  return JSON.stringify(value);
}

export const sha256 = (s: string): string => createHash("sha256").update(s).digest("hex");

/** Hash over ALL fields: a changed modality/polarity/stage/attribution/value is a different claim. */
export const claimSha256 = (c: Claim): string => sha256(canonicalJson(c));

export const factId = (storyId: string, c: Claim): string => `f_${sha256(`${storyId}|${claimSha256(c)}`).slice(0, 16)}`;

export type Fact = { factId: string; claimSha256: string; claim: Claim };

export class FactIdCollisionError extends Error {
  constructor() { super("fact_id_collision"); }
}

/** Builds the story fact store; a 16-hex id shared by two different claims fails closed. Identical claims collapse into one fact. */
export function buildFacts(storyId: string, claims: readonly Claim[]): Fact[] {
  const byId = new Map<string, Fact>();
  for (const claim of claims) {
    const f: Fact = { factId: factId(storyId, claim), claimSha256: claimSha256(claim), claim };
    const prev = byId.get(f.factId);
    if (prev && prev.claimSha256 !== f.claimSha256) throw new FactIdCollisionError();
    byId.set(f.factId, f);
  }
  return [...byId.values()].sort((a, b) => a.factId.localeCompare(b.factId));
}

// ---- story identity (HUB-scoped, §2.1) ----

export type StoryKey = { workspaceId: string; hubId: string; eventKey: string; identityVersion: string };
export type StoredStory = StoryKey & { storyId: string; claimShas: readonly string[] };
export type IngestDecision =
  | { action: "new_story" }
  | { action: "append_revision"; storyId: string }
  | { action: "follow_up"; followsStoryId: string; newClaimShas: string[] };

/**
 * Same (workspace, hub, eventKey, identityVersion) is the same story ONLY if the incoming claims add nothing material.
 * A same-key candidate with claims absent from the stored story is NOT merged and NOT overwritten: it becomes a follow-up
 * identity (caller assigns a distinct key) — never a silent overwrite. Different hub/workspace/version = different key space.
 */
export function decideIngest(incoming: StoryKey, incomingClaims: readonly Claim[], known: readonly StoredStory[]): IngestDecision {
  const match = known.find((s) => s.workspaceId === incoming.workspaceId && s.hubId === incoming.hubId && s.eventKey === incoming.eventKey && s.identityVersion === incoming.identityVersion);
  if (!match) return { action: "new_story" };
  const have = new Set(match.claimShas);
  const fresh = [...new Set(incomingClaims.map(claimSha256))].filter((h) => !have.has(h)).sort();
  return fresh.length ? { action: "follow_up", followsStoryId: match.storyId, newClaimShas: fresh } : { action: "append_revision", storyId: match.storyId };
}

/** Distinct key for a follow-up so the unique (workspace, hub, event_key) cannot collide. Deterministic. */
export const followUpEventKey = (baseEventKey: string, newClaimShas: readonly string[]): string =>
  `${baseEventKey}+fu:${sha256([...newClaimShas].sort().join(",")).slice(0, 12)}`;

// ---- source revisions and selection pinning (§2.1, §3.1) ----

export type SourceRevision = { sourceUrl: string; revision: number; contentSha256: string; title: string; summary: string };
export const BOUNDS = { title: 300, summary: 4000, facts: 40 } as const;

export function boundSource(s: { title: string; summary: string }): { title: string; summary: string } {
  // strip control chars only; instruction-like lines are flagged by the caller's source_flags, not trusted away
  const clean = (t: string, max: number) => t.replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f​-‍⁠﻿]/g, "").slice(0, max);
  return { title: clean(s.title, BOUNDS.title), summary: clean(s.summary, BOUNDS.summary) };
}

/**
 * THE one canonicalization of a source revision's content: sha256(canonicalJson({summary, title})) over the BOUNDED fields (boundSource).
 * `SourceRevision.contentSha256` must equal this; evidence is never trusted on a caller-supplied hash alone.
 */
export const sourceContentSha256 = (s: { title: string; summary: string }): string => sha256(canonicalJson(boundSource(s)));

export type Evidence = { factId: string; sourceUrl: string; revision: number };
export type PinnedFact = { factId: string; conflict: boolean };
export type SelectionPin = { sources: SourceRevision[]; facts: PinnedFact[]; sourceSetHash: string; factSetHash: string };

/** Latest revision per distinct source_url; every fact with evidence in a pinned revision; conflicts flagged, never picked. */
export function pinSelection(revisions: readonly SourceRevision[], facts: readonly Fact[], evidence: readonly Evidence[]): SelectionPin {
  const latest = new Map<string, SourceRevision>();
  for (const r of revisions) {
    const cur = latest.get(r.sourceUrl);
    if (!cur || r.revision > cur.revision) latest.set(r.sourceUrl, r);
  }
  const sources = [...latest.values()].sort((a, b) => a.sourceUrl.localeCompare(b.sourceUrl));
  const pinnedKey = new Set(sources.map((s) => `${s.sourceUrl}#${s.revision}`));
  const inPinned = new Set(evidence.filter((e) => pinnedKey.has(`${e.sourceUrl}#${e.revision}`)).map((e) => e.factId));
  const chosen = facts.filter((f) => inPinned.has(f.factId));
  const slot = (c: Claim) => canonicalJson({ p: c.predicate, s: c.subject, o: c.object ?? null, t: c.time ?? null });
  const groups = new Map<string, Fact[]>();
  for (const f of chosen) groups.set(slot(f.claim), [...(groups.get(slot(f.claim)) ?? []), f]);
  const pinned = chosen.map((f) => {
    const g = groups.get(slot(f.claim))!;
    // same slot, different claim content (value/polarity/stage/modality/…) => conflicting, not assertable
    return { factId: f.factId, conflict: g.some((o) => o.claimSha256 !== f.claimSha256) };
  }).sort((a, b) => a.factId.localeCompare(b.factId));
  return {
    sources, facts: pinned,
    sourceSetHash: sha256(canonicalJson(sources.map((s) => [s.sourceUrl, s.revision, s.contentSha256]))),
    factSetHash: sha256(canonicalJson(pinned.map((p) => [p.factId, p.conflict]))),
  };
}

export type SnapshotInput = {
  storyId: string; requestKey: string; policyVersion: string; policyHash: string; qcCodeVersion: string;
  /** Eligibility rules and credential versions are inputs: a change in either is a different selection. */
  eligibilityVersion: string; credentialVersion: string; identityVersion: string;
  pin: SelectionPin; channels: { channelId: string; platform: string; snapshotId: string }[];
};
export class DuplicateChannelError extends Error {
  constructor() { super("duplicate_channel_id"); }
}

/** Deterministic: channel order never matters. A later source/fact never alters an existing selection's hash. */
export const snapshotHash = (i: SnapshotInput): string => {
  if (new Set(i.channels.map((x) => x.channelId)).size !== i.channels.length) throw new DuplicateChannelError();
  return sha256(canonicalJson({ ...i, pin: { s: i.pin.sourceSetHash, f: i.pin.factSetHash }, channels: [...i.channels].sort((a, b) => a.channelId.localeCompare(b.channelId)) }));
};
