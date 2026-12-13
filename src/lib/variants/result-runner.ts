import { createHash } from "node:crypto";
import { z } from "zod";

import { resolveEffectiveProfile } from "@/lib/content-profiles/resolver";
import { FIELD_KEYS, type Layer, type Platform, type ProfileRules } from "@/lib/content-profiles/types";
import { mapBatchOutput } from "./batch";
import { QC_CODE_VERSION, type CheckContext } from "./checks";
import { canonicalJson, claimSha256, type Claim, type Fact } from "./claims";
import { engineItem, type Rpc } from "./engine-rpc";
import { snapshotProfile } from "./profile";
import { claimInRegistry, pickRegistry, RegistryError, type Registry } from "./registry";
import { runQc } from "./qc";
import { isSensitiveStory } from "./sensitive";

/**
 * CP06 step 2G: isolated generation-result runner. Reads the claimed batch's pinned scope (output map, selection-pinned facts, CP05 snapshot layers)
 * ONLY through the engine RPC get_generation_inputs, parses the injected (offline) model response with the real batch parser, runs the real unified QC,
 * and settles through record_generation_result with the caller's claim token and usage. No model/network call, no caller-supplied profile/facts, no
 * manufactured QC verdict. QC is lexical/structural, not semantic truth (D-13); the DB re-validates shape, pinned links and rule coverage.
 * Entities/outlets come from the pinned trusted registry (unresolved/ambiguous => batch_rejected, usage still settled). Sensitive-topic (isolated lexical list over pinned claims + output) forces 0 emoji; lead = any pinned non-conflicting fact must be expressed in headline/first body. Known gaps (tracked): TS<->SQL canonical claim hash parity not enforced here, image binding/qc_pass gating is the DB's, retries/differentiation are other steps.
 */
const uuid = z.string().uuid();
const inputsSchema = z.object({
  batch_id: uuid, selection_id: uuid, story_id: uuid, platform: z.enum(["telegram", "discord", "facebook"]), qc_code_version: z.string(),
  outputs: z.array(z.object({ output_id: z.string().regex(/^o[0-9]{1,2}$/), channel_id: uuid, snapshot_id: uuid })).min(1),
  registries: z.array(z.unknown()),
  facts: z.array(z.object({ fact_id: z.string().regex(/^f_[0-9a-f]{16}$/), claim_sha256: z.string(), conflict: z.boolean(), claim: z.record(z.string(), z.unknown()) })),
  profiles: z.array(z.object({
    snapshot_id: uuid, platform: z.enum(["telegram", "discord", "facebook"]),
    layers: z.array(z.object({ scope: z.enum(["hub", "platform", "brand", "channel"]), profile_id: uuid, revision: z.number().int(), rules_hash: z.string(), rules: z.unknown() })),
  })),
});
export type GenerationInputs = z.infer<typeof inputsSchema>;
export type ModelResponse = { text: string | null; refusal?: boolean; finishReason?: string };

function rulesOf(json: unknown): ProfileRules {
  const raw = (json && typeof json === "object" && !Array.isArray(json) ? json : {}) as { editorial_disabled?: unknown; fields?: Record<string, { value?: unknown; mandatory?: unknown; enabled?: unknown }> };
  const fields: Record<string, unknown> = {};
  for (const key of FIELD_KEYS) {
    const f = raw.fields?.[key];
    if (f && typeof f === "object" && "value" in f) fields[key] = { value: f.value, mandatory: f.mandatory === true, enabled: f.enabled !== false };
  }
  return { schema: 1, fields: fields as ProfileRules["fields"], ...(typeof raw.editorial_disabled === "boolean" ? { editorial_disabled: raw.editorial_disabled } : {}) };
}

/** Entities/outlets come ONLY from the trusted registry pinned to the selection's source revisions (D-13); claims never contribute names. */
function contextOf(inputs: GenerationInputs, registry: Registry): CheckContext {
  const facts = new Map<string, Fact>(), conflicts = new Set<string>();
  for (const f of inputs.facts) {
    facts.set(f.fact_id, { factId: f.fact_id, claimSha256: f.claim_sha256, claim: f.claim as unknown as Claim });
    if (f.conflict) conflicts.add(f.fact_id);
  }
  return { entities: registry.entities, facts, conflicts, outlets: registry.outlets, leadFactId: null, leadFactIds: inputs.facts.filter((f) => !f.conflict).map((f) => f.fact_id) };
}

/** Pinned CP05 layers -> frozen profile snapshot. hasImage=true: stricter caption limit; qc_pass needs an image anyway. Throws when the layers do not resolve. */
export function profileFromLayers(layers: { scope: Layer["scope"]; profile_id: string; revision: number; rules_hash: string; rules: unknown }[], platform: Platform, sensitive = false) {
  const ls: Layer[] = layers.map((l) => ({ scope: l.scope, profileId: l.profile_id, revision: l.revision, rulesHash: l.rules_hash, rules: rulesOf(l.rules) }));
  return snapshotProfile(resolveEffectiveProfile(ls, { platform, hasImage: true, sensitiveTopic: sensitive }));
}

/**
 * Usage is already incurred once the response exists, so an unusable pinned read must not strand the batch in `sent`: validation failures AFTER a successful
 * engine read settle the usage as `batch_rejected` (no revision, no QC row) and then throw `<code>_settled`. A failed read itself (claim mismatch, unknown
 * batch, DB refusal) throws untouched: nothing is settled without the DB's claim fence. An exact retry (same token/response/usage) replays idempotently
 * (get_generation_inputs serves the settled batch; record_generation_result compares the DB-computed payload+usage identity) and never calls the model.
 */
export async function runGenerationResult(a: { rpc: Rpc; workspaceId: string; hubId: string; batchId: string; claimToken: string; usage: number | null; response: ModelResponse; meta?: { modelId?: string; promptHash?: string } }) {
  const responseHash = createHash("sha256").update(canonicalJson({ text: a.response.text, refusal: a.response.refusal ?? false, finishReason: a.response.finishReason ?? null })).digest("hex");
  // Stable replay FIRST: an already-settled batch answers from its stored immutable result (exact response hash + usage + claim token), without reading pinned
  // inputs or re-running parser/QC, so newer QC code/policy cannot turn an exact retry into a conflict. A changed response/usage/token fails closed in the DB (CP614/CP616).
  const prior = await a.rpc("get_settled_result", { p_workspace_id: a.workspaceId, p_hub_id: a.hubId, p_batch_id: a.batchId, p_claim_token: a.claimToken, p_usage: a.usage, p_response_hash: responseHash });
  if (prior && typeof prior === "object" && (prior as { replayed?: unknown }).replayed === true) return prior;
  const raw = await a.rpc("get_generation_inputs", { p_workspace_id: a.workspaceId, p_hub_id: a.hubId, p_batch_id: a.batchId, p_claim_token: a.claimToken });
  const settle = (result: unknown) => a.rpc("record_generation_result", { p_workspace_id: a.workspaceId, p_hub_id: a.hubId, p_batch_id: a.batchId, p_claim_token: a.claimToken, p_usage: a.usage, p_response_hash: responseHash, p_result: result });
  const parsed = inputsSchema.safeParse(raw);
  const bad = !parsed.success ? "inputs_malformed" : parsed.data.batch_id !== a.batchId ? "inputs_wrong_batch"
    : parsed.data.qc_code_version !== QC_CODE_VERSION ? "qc_version_mismatch" // this build cannot produce the pinned rule set: do not fabricate one
    : new Set(parsed.data.outputs.map((o) => o.output_id)).size !== parsed.data.outputs.length || new Set(parsed.data.outputs.map((o) => o.channel_id)).size !== parsed.data.outputs.length ? "inputs_duplicate_output" : null;
  let registry: Registry | null = null;
  if (!bad && parsed.success) { try { registry = pickRegistry(parsed.data.registries); } catch (e) { if (!(e instanceof RegistryError)) throw e; } }
  // pinned facts must (re)verify against the pinned registry and their canonical hash: otherwise the QC context would be built from unverifiable claims
  const factBad = registry && parsed.success && parsed.data.facts.some((f) => !claimInRegistry(f.claim, registry!) || claimSha256(f.claim as unknown as Claim) !== f.claim_sha256);
  if (bad || !parsed.success || !registry || factBad) {
    await settle({ kind: "batch_rejected" });
    throw new Error(`${bad ?? (factBad ? "pinned_fact_invalid" : "registry_unresolved")}_settled`);
  }
  const inputs = parsed.data;
  const outputMap = Object.fromEntries(inputs.outputs.map((o) => [o.output_id, o.channel_id]));
  const outputOf = new Map(inputs.outputs.map((o) => [o.channel_id, o]));

  const mapped = mapBatchOutput(a.response, outputMap);
  const items: unknown[] = [];
  if (mapped.kind === "mapped") {
    const check = contextOf(inputs, registry);
    for (const r of mapped.items) {
      if (r.kind === "missing_output") continue; // no row: the DB records `incomplete`
      const out = outputOf.get(r.channelId)!;
      if (r.kind === "item_invalid") { items.push({ output_id: out.output_id, kind: "item_invalid" }); continue; }
      const snap = inputs.profiles.find((p) => p.snapshot_id === out.snapshot_id && p.platform === inputs.platform);
      if (!snap) { items.push({ output_id: out.output_id, kind: "item_invalid" }); continue; } // unpinned profile: fail closed
      const sensitive = isSensitiveStory(inputs.facts.map((f) => f.claim as unknown as Claim), r.rendered);
      let profile;
      try { profile = profileFromLayers(snap.layers, inputs.platform as Platform, sensitive); }
      catch { items.push({ output_id: out.output_id, kind: "item_invalid" }); continue; }
      const qc = runQc(r.item, r.rendered, profile, check, { hasImage: true, sensitive });
      if (qc.outcome === "skipped") { items.push({ output_id: out.output_id, kind: "item_invalid" }); continue; }
      items.push(engineItem(out.output_id, r.item, qc, a.meta));
    }
  }
  const result = mapped.kind === "mapped" ? { kind: "mapped", items } : { kind: "batch_rejected" };
  return settle(result);
}
