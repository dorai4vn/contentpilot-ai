import { boundSource, buildFacts, claimSha256, sourceContentSha256, type Claim, type SourceRevision } from "./claims";
import type { Rpc } from "./engine-rpc";
import { claimInRegistry, parseRegistry } from "./registry";
import { extractClaims, validateEvidence, type EvidenceSpan, type Extracted } from "./extract";

/**
 * CP06 trusted source ingestion (design §2.1/§2.2/§9). The TS boundary: bound the source, extract conservatively, run validateEvidence on EVERY
 * (claim, span) before anything is sent, then ONE atomic engine RPC (`ingest_story_source`: story/revision + RSS pin + facts + evidence). The caller
 * supplies source text and the id of a trusted Owner-published registry only — never claim ids, hashes or evidence; the DB recomputes hashes and fact ids.
 * Fail closed: any rejected evidence, parity drift or malformed result throws; unsupported sentences come back as explicit `skips`, never as facts.
 * Limits (tracked): validateEvidence proves "this sentence yields this claim by our closed patterns", not semantic truth; the registry is a pinned DB row (publish_entity_registry), its content is Owner-attested, not verified here.
 */
export class IngestError extends Error {
  constructor(public readonly code: "invalid_source_text" | "invalid_rss_image_url" | "evidence_rejected" | "claim_not_in_registry" | "too_many_facts" | "hash_parity_mismatch" | "malformed_result") {
    super(code);
  }
}

export type IngestInput = {
  rpc: Rpc; workspaceId: string; hubId: string;
  /** null = new story (revision 1); an id = append a revision to that story. */
  storyId: string | null;
  eventKey: string; identityVersion: string; identityResolved: boolean; followsStoryId?: string | null;
  sourceUrl: string; title: string; summary: string;
  /** From the trusted feed item. null = the feed item has no image (pinned as such, immutable). */
  rssImageUrl: string | null;
  /** Trusted registry id (Owner-published). The registry is loaded from the DB and pinned to the source revision; callers cannot inject entities/outlets. */
  registryId: string;
  /** Owner-published source reuse-rights policy, pinned atomically with the revision (ingest_story_source_rights). Omitted => revision is unpinned and image acquisition refuses it (fail closed). */
  rightsPolicyId?: string;
};
export type IngestResult = { storyId: string; revision: number; newFacts: number; factIds: string[]; skips: Extract<Extracted, { kind: "skip" }>[] };

const LONE_SURROGATE = /[\ud800-\udbff](?![\udc00-\udfff])|(?<![\ud800-\udbff])[\udc00-\udfff]/;
const RSS_URL = /^https:\/\/[^/@\s]+(\/\S*)?$/; // same shape as cv_source_images.rss_image_url
/** TS offsets are UTF-16 code units; the DB stores Unicode code points. Boundaries are never inside a pair (lone surrogates are rejected up front). */
const cp = (text: string, utf16: number) => Array.from(text.slice(0, utf16)).length;
const PLACEHOLDER_REVISION = 1; // the real revision is assigned by the DB; hashes/spans do not depend on it

export async function ingestSource(a: IngestInput): Promise<IngestResult> {
  const { title, summary } = boundSource({ title: a.title, summary: a.summary });
  if (LONE_SURROGATE.test(title) || LONE_SURROGATE.test(summary)) throw new IngestError("invalid_source_text");
  if (a.rssImageUrl !== null && (a.rssImageUrl.length > 2048 || !RSS_URL.test(a.rssImageUrl))) throw new IngestError("invalid_rss_image_url");
  const registry = parseRegistry(await a.rpc("get_entity_registry", { p_workspace_id: a.workspaceId, p_hub_id: a.hubId, p_registry_id: a.registryId }));
  if (registry.id !== a.registryId) throw new IngestError("malformed_result");
  const contentSha256 = sourceContentSha256({ title, summary });
  const source: SourceRevision = { sourceUrl: a.sourceUrl, revision: PLACEHOLDER_REVISION, contentSha256, title, summary };

  const claims = new Map<string, { claim: Claim; evidence: EvidenceSpan[] }>();
  const skips: IngestResult["skips"] = [];
  for (const x of extractClaims(source, registry.entities, registry.outlets)) {
    if (x.kind === "skip") { skips.push(x); continue; }
    if (!claimInRegistry(x.claim as unknown as Record<string, unknown>, registry)) throw new IngestError("claim_not_in_registry");
    if (!validateEvidence(source, x.claim, x.evidence, registry.entities, registry.outlets).ok) throw new IngestError("evidence_rejected");
    const h = claimSha256(x.claim);
    const cur = claims.get(h) ?? { claim: x.claim, evidence: [] };
    cur.evidence.push(x.evidence);
    claims.set(h, cur);
  }
  if (claims.size > 40) throw new IngestError("too_many_facts");

  const facts = [...claims.values()].map(({ claim, evidence }) => ({
    claim,
    evidence: evidence.slice(0, 8).map((e) => {
      const text = e.field === "title" ? title : summary;
      return { field: e.field, start: cp(text, e.start), end: cp(text, e.end), span_sha256: e.spanSha256 };
    }),
  }));
  const r = (await a.rpc(a.rightsPolicyId ? "ingest_story_source_rights" : "ingest_story_source", {
    p_workspace_id: a.workspaceId, p_hub_id: a.hubId, p_story_id: a.storyId, p_event_key: a.eventKey, p_identity_version: a.identityVersion,
    p_identity_resolved: a.identityResolved, p_follows_story_id: a.followsStoryId ?? null, p_source_url: a.sourceUrl, p_title: title, p_summary: summary,
    p_rss_image_url: a.rssImageUrl, p_facts: facts, p_registry_id: registry.id,
    ...(a.rightsPolicyId ? { p_rights_policy_id: a.rightsPolicyId } : {}),
  })) as { story_id?: unknown; revision?: unknown; source_sha256?: unknown; registry_id?: unknown; new_facts?: unknown; fact_ids?: unknown } | null;
  if (!r || typeof r.story_id !== "string" || !Number.isInteger(r.revision) || typeof r.new_facts !== "number" || !Array.isArray(r.fact_ids)) throw new IngestError("malformed_result");
  // TS/SQL parity guard: source hash and every fact id must equal the DB's independent computation
  const want = buildFacts(r.story_id, facts.map((f) => f.claim)).map((f) => f.factId).sort();
  if (a.rightsPolicyId && (r as { rights_policy_id?: unknown }).rights_policy_id !== a.rightsPolicyId) throw new IngestError("hash_parity_mismatch");
  if (r.source_sha256 !== contentSha256 || r.registry_id !== registry.id || JSON.stringify([...r.fact_ids].sort()) !== JSON.stringify(want)) throw new IngestError("hash_parity_mismatch");
  return { storyId: r.story_id, revision: r.revision as number, newFacts: r.new_facts, factIds: want, skips };
}
