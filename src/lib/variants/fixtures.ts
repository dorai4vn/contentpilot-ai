import { buildFacts, type Claim } from "./claims";
import type { Segment } from "./batch";
import type { CheckContext, Entity } from "./checks";

/** Synthetic fixtures only (invented teams/people/outlets). No real article, no model call. */
export const STORY = "story-1";
export const entities: Entity[] = [
  { id: "alpha", kind: "team", aliases: ["FC Alpha", "Alpha"] },
  { id: "beta", kind: "team", aliases: ["Beta United", "Beta"] },
  { id: "quang", kind: "person", aliases: ["Nam Quang", "Quang"] },
  { id: "huy", kind: "person", aliases: ["Văn Huy", "Huy"] },
  { id: "gamma", kind: "team", aliases: ["Gamma City", "Gamma"] },
];
export const claims: Record<string, Claim> = {
  result: { subject: "alpha", predicate: "match_result", object: "beta", value: "2-1", unit: "goals", polarity: "affirmed", modality: "stated", directed: true },
  fee: { subject: "quang", predicate: "transfer_fee", object: "gamma", value: "50000000", unit: "eur", polarity: "affirmed", modality: "rumour", attributedTo: "Báo Mẫu" },
  talks: { subject: "quang", predicate: "transfer_status", object: "gamma", stage: "talks", polarity: "affirmed", modality: "rumour", attributedTo: "Báo Mẫu" },
  injury: { subject: "huy", predicate: "injury_duration", value: "3", unit: "weeks", polarity: "affirmed", modality: "stated" },
  quote: { subject: "quang", predicate: "quote", speaker: "quang", text: "chúng tôi đã chơi rất tốt", polarity: "affirmed", modality: "stated" },
  denied: { subject: "huy", predicate: "transfer_status", object: "gamma", stage: "denied", polarity: "negated", modality: "stated" },
};
export const facts = buildFacts(STORY, Object.values(claims));
export const id = (k: keyof typeof claims): string => facts.find((f) => f.claim === claims[k])!.factId;
export const ctx = (lead: keyof typeof claims | null = null): CheckContext => ({
  entities, facts: new Map(facts.map((f) => [f.factId, f])), conflicts: new Set(), outlets: ["Báo Mẫu"], leadFactId: lead ? id(lead) : null,
});
export const seg = (text: string, ids: (keyof typeof claims)[] = [], o: Partial<Segment> = {}): Segment =>
  ({ field: "body", text, break_after: false, intent: "assert", claim_ids: ids.map(id), ...o });

/** Trusted-registry row as get_entity_registry / get_generation_inputs return it (test double of the DB side only). */
export const REGISTRY_ID = "00000000-0000-4000-8000-0000000000aa";
export const registryRow = { id: REGISTRY_ID, version: "t1", registry_sha256: "a".repeat(64), entities, outlets: ["Báo Mẫu"] };
