import { z } from "zod";

import type { Entity } from "./checks";

/**
 * CP06 D-13: the entity/outlet registry is a versioned, Owner-published, immutable DB row pinned to each source revision (publish_entity_registry /
 * ingest_story_source). Callers never inject entities: ingest loads it with get_entity_registry, the result runner takes it from get_generation_inputs.
 * Fail closed: anything but exactly one well-formed registry throws. Names are never invented from claims. The DB validated the same closed shape.
 */
export class RegistryError extends Error {
  constructor(public readonly code: "registry_unresolved" | "registry_malformed" | "registry_ambiguous") { super(code); }
}
const name = z.string().min(1).max(200);
const registrySchema = z.object({
  id: z.string().uuid(), version: z.string().min(1).max(64), registry_sha256: z.string().regex(/^[0-9a-f]{64}$/),
  entities: z.array(z.object({ id: name, kind: z.enum(["team", "person", "competition"]), aliases: z.array(name).min(1).max(20) }).strict()).min(1).max(500),
  outlets: z.array(name).max(100),
}).strict();
export type Registry = { id: string; version: string; sha256: string; entities: Entity[]; outlets: string[] };

export function parseRegistry(raw: unknown): Registry {
  const r = registrySchema.safeParse(raw);
  if (!r.success) throw new RegistryError("registry_malformed");
  return { id: r.data.id, version: r.data.version, sha256: r.data.registry_sha256, entities: r.data.entities.map((e) => ({ id: e.id, kind: e.kind, aliases: [...e.aliases] })), outlets: [...r.data.outlets] };
}
/** Exactly one distinct registry across the selection's pinned source revisions; none or several = unresolved (never merge or guess). */
export function pickRegistry(raw: unknown): Registry {
  if (!Array.isArray(raw) || raw.length === 0) throw new RegistryError("registry_unresolved");
  if (raw.length > 1) throw new RegistryError("registry_ambiguous");
  return parseRegistry(raw[0]);
}

/**
 * Claim membership in the pinned registry (mirror of SQL cv_claim_in_registry): subject/object/speaker are registry entity ids (value/unit/time/text are scalars,
 * never entities), attributedTo is a registry outlet. match_result = two distinct teams; transfer_* = person subject, team object; quote speaker = person.
 */
export function claimInRegistry(c: Record<string, unknown>, reg: { entities: Entity[]; outlets: string[] }): boolean {
  const kind = (id: unknown) => (typeof id === "string" ? reg.entities.find((e) => e.id === id)?.kind : undefined);
  const sk = kind(c.subject), ok = c.object === undefined ? undefined : kind(c.object);
  if (!sk || (c.object !== undefined && !ok)) return false;
  if (c.speaker !== undefined && kind(c.speaker) !== "person") return false;
  if (c.attributedTo !== undefined && (typeof c.attributedTo !== "string" || !reg.outlets.includes(c.attributedTo))) return false;
  switch (c.predicate) {
    case "match_result": return sk === "team" && ok === "team" && c.subject !== c.object;
    case "transfer_fee": case "transfer_status": return sk === "person" && (c.object === undefined || ok === "team");
    default: return true;
  }
}
