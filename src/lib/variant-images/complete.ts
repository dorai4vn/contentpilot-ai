import "server-only";
import { z } from "zod";

import type { Platform } from "@/lib/content-profiles/types";
import { derivationKey, specKeyFor, type SpecKey } from "../variants/derive";
import { recordNoImage, runDifferentiationRound, type Rpc } from "../variants/engine-rpc";
import { profileFromLayers } from "../variants/result-runner";
import { planRetries } from "../variants/retry-planner";
import { inAllowlist } from "../variants/shared-image";
import { acquireStoryOriginal } from "./acquire";
import { createPinnedFetch } from "./safe-image-fetch";
import { bindVariantRevision, createRpcImageEngine, persistDerivative, persistOriginal, sha256Hex, validateOriginal, type PersistedOriginal } from "./process";

/**
 * CP06 isolated post-settlement image completion (no live entrypoint, no search, no model, no service role). Everything it acts on is read through scoped
 * engine-only RPCs (get_image_completion_inputs / get_selection_profiles / get_story_original_blob); the caller supplies only an acquisition function.
 *  - ONE original per story: an already-persisted original is reused (bytes re-read from the DB, re-hashed, fully re-decoded), never re-fetched;
 *    a derivative that already exists for (original, spec) is only bound; each spec is derived at most once and shared by every channel of that platform.
 *  - Acquisition runs only when the story has no original. `no_valid_image` (confirmed) => durable skipped:no_image for the still-unbound text-pass channels;
 *    `transient_error` => NOTHING is written and the run reports `transient` (retry later), never a durable skip. A channel that already has an exact-revision
 *    binding is never skipped (the DB refuses too).
 *  - A differentiation round runs only when no channel still waits for generation, over the DB-pinned set with DB-pinned profiles (never a caller profile).
 * The RSS image URL is read from the DB (get_source_rss_image: write-once pin on the selection's latest source revision, set by pin_source_rss_image at
 * ingestion); there is no caller-supplied URL. It is still host-policy checked and fully decoded by acquireStoryOriginal. Not pinned / NULL => article only.
 */
const uuid = z.string().uuid();
const inputsSchema = z.object({
  selection_id: uuid, story_id: uuid,
  source: z.object({ revision: z.number().int(), source_url: z.string(), title: z.string() }).nullable(),
  asset: z.object({ asset_id: uuid, sha256: z.string().regex(/^[0-9a-f]{64}$/), derivatives: z.array(z.object({ spec_key: z.string(), derivation_key: z.string(), sha256: z.string() })) }).nullable(),
  channels: z.array(z.object({
    channel_id: uuid, platform: z.enum(["telegram", "discord", "facebook"]), outcome: z.string(), reason_code: z.string().nullable(),
    variant_id: uuid.nullable(), revision: z.number().int().nullable(), bound: z.boolean(),
  })),
});
const rssPinSchema = z.object({ revision: z.number().int().nullable(), pinned: z.boolean(), rss_image_url: z.string().nullable() });
const rightsSchema = z.object({
  revision: z.number().int().nullable(), pinned: z.boolean(),
  policy_id: uuid.optional(), version: z.string().optional(), reuse_authorized: z.boolean().optional(), allowed_hosts: z.array(z.string().min(1)).optional(),
});
const rightsStatusSchema = z.object({ revision: z.number().int().nullable(), asset: z.boolean(), authorized: z.boolean().optional(), reason: z.string().nullable().optional() });
const profilesSchema = z.array(z.object({
  snapshot_id: uuid, platform: z.enum(["telegram", "discord", "facebook"]),
  layers: z.array(z.object({ scope: z.enum(["hub", "platform", "brand", "channel"]), profile_id: uuid, revision: z.number().int(), rules_hash: z.string(), rules: z.unknown() })),
}));

const hostAuthorized = (url: string, allowed: readonly string[]): boolean => {
  try { const u = new URL(url); return u.protocol === "https:" && !u.username && !u.password && inAllowlist(u.hostname.toLowerCase(), allowed); } catch { return false; }
};

export type CompletionResult =
  | { status: "transient"; reason: string }
  | { status: "waiting_generation" }
  | { status: "waiting_retry"; planned: number }
  | { status: "blocked"; reason: "retry_profile_unresolvable" | "rights_policy_missing" | "rights_denied" | "acquired_host_not_authorized" }
  | { status: "done"; bound: number; skippedNoImage: number; fetched: boolean; round: unknown | null };

export async function runImageCompletion(a: {
  rpc: Rpc; workspaceId: string; hubId: string; selectionId: string; round: number;
  /** Transport only (default when omitted = createPinnedFetch with connect-time public-IP pinning; tests inject offline fixtures). Acquisition itself is always the server-only acquireStoryOriginal and its
   *  `allowedHosts` come from the DB-pinned rights policy: there is no caller-supplied acquire callback and no caller-supplied host list. */
  fetch?: typeof fetch;
  /** Used only when `fetch` is omitted: a FRESH createPinnedFetch per acquisition (its 90 s budget is per instance). Tests inject a request/resolver double; no live network in CI. */
  pinned?: Parameters<typeof createPinnedFetch>[0];
}): Promise<CompletionResult> {
  const { rpc, workspaceId: ws, hubId: hub, selectionId: sel } = a;
  // Readiness guard (the real rule, not a test helper): planRetries plans/dedups retries from DB state and refuses to finalise while a call is outstanding.
  // Any planned/reserved/sent batch or eligible text retry => no fetch, no binding, no round. A legit differentiation-regenerate is just such a retry.
  const plan = await planRetries({ rpc, workspaceId: ws, hubId: hub, selectionId: sel });
  if (plan.planned.length > 0 || (plan.outstanding && plan.skipped === 0)) return { status: "waiting_retry", planned: plan.planned.length };
  if (plan.skipped > 0) return { status: "blocked", reason: "retry_profile_unresolvable" };
  const parsed = inputsSchema.safeParse(await rpc("get_image_completion_inputs", { p_workspace_id: ws, p_hub_id: hub, p_selection_id: sel }));
  if (!parsed.success) throw new Error("inputs_malformed");
  const inp = parsed.data;
  if (inp.selection_id !== sel) throw new Error("inputs_wrong_selection");
  if (inp.channels.some((c) => c.outcome === "candidate")) return { status: "waiting_generation" }; // a batch is still outstanding: do not decide on a partial set

  const targets = inp.channels.filter((c) => c.outcome === "qc_text_pass" && !c.bound && c.variant_id !== null && c.revision !== null);
  const textPass = inp.channels.filter((c) => c.outcome === "qc_text_pass");
  let bound = 0, skipped = 0, fetched = false, noImage = false, allowedHosts: readonly string[] = [];

  if (textPass.length > 0) {
    if (!inp.source) throw new Error("inputs_no_source");
    // Source rights gate (before ANY fetch, persist, cache reuse, binding or round) for EVERY text-pass channel, bound or not: the policy pinned to this source
    // revision must exist and authorize reuse, and an already cached original must still be inside that policy (a changed pin/policy must not keep an old asset live).
    const rights = rightsSchema.parse(await rpc("get_source_rights", { p_workspace_id: ws, p_hub_id: hub, p_selection_id: sel }));
    if (rights.revision !== inp.source.revision) throw new Error("rights_pin_wrong_revision");
    if (!rights.pinned || rights.reuse_authorized === undefined || !rights.allowed_hosts) return { status: "blocked", reason: "rights_policy_missing" }; // nothing written: fix the pin, then rerun
    allowedHosts = rights.allowed_hosts;
    let authorized = rights.reuse_authorized;
    if (authorized && inp.asset) {
      const st = rightsStatusSchema.parse(await rpc("get_image_rights_status", { p_workspace_id: ws, p_hub_id: hub, p_selection_id: sel }));
      if (st.revision !== inp.source.revision) throw new Error("rights_status_wrong_revision");
      authorized = !st.asset || st.authorized === true;
    }
    if (!authorized) { // confirmed denial (policy denies reuse, or the cached original's provenance is outside the pinned policy): no fetch, no binding, no round
      for (const t of targets) { await recordNoImage(rpc, ws, hub, sel, t.channel_id); skipped++; }
      if (textPass.some((c) => c.bound)) return { status: "blocked", reason: "rights_denied" }; // an exact-revision binding exists: never hand it on, never skip it
      return { status: "done", bound: 0, skippedNoImage: skipped, fetched: false, round: null };
    }
  }
  if (targets.length > 0) {
    if (!inp.source) throw new Error("inputs_no_source");
    const engine = createRpcImageEngine(rpc, { workspaceId: ws, hubId: hub, storyId: inp.story_id });
    let original: PersistedOriginal | null = null;
    let assetId = inp.asset?.asset_id ?? null, originalSha = inp.asset?.sha256 ?? null;
    if (!noImage && !assetId) {
      const pin = rssPinSchema.parse(await rpc("get_source_rss_image", { p_workspace_id: ws, p_hub_id: hub, p_selection_id: sel }));
      if (pin.revision !== inp.source.revision) throw new Error("rss_pin_wrong_revision"); // both reads must describe the same pinned source revision
      const rssImageUrl = pin.rss_image_url;
      const r = await acquireStoryOriginal({ storyId: inp.story_id, item: { source: "", url: inp.source.source_url, title: inp.source.title, summary: "", publishedAt: 0, ...(rssImageUrl ? { imageUrl: rssImageUrl } : {}) } }, { fetch: a.fetch ?? createPinnedFetch(a.pinned), allowedHosts });
      fetched = true;
      if (!r.ok && r.reason === "transient_error") return { status: "transient", reason: "acquisition_transient" };
      // Defence in depth (acquireStoryOriginal already enforces this per hop): the FINAL (post-redirect) URL must be https inside the DB-pinned hosts.
      if (r.ok && !hostAuthorized(r.prov.sourceUrl, allowedHosts)) return { status: "blocked", reason: "acquired_host_not_authorized" }; // nothing persisted
      if (r.ok) { original = await persistOriginal(engine, { data: r.data, prov: r.prov }); assetId = original.assetId; originalSha = original.sha256; }
      else noImage = true;
    }
    if (noImage && skipped === 0) { // acquisition confirmed no valid image (the denial path above already recorded its skips)
      for (const t of targets) { await recordNoImage(rpc, ws, hub, sel, t.channel_id); skipped++; }
    } else if (!noImage) {
      const have = new Map((inp.asset?.derivatives ?? []).map((d) => [d.spec_key, d.derivation_key]));
      const loadOriginal = async (): Promise<PersistedOriginal> => {
        if (original) return original;
        const raw = (await rpc("get_story_original_blob", { p_workspace_id: ws, p_hub_id: hub, p_story_id: inp.story_id })) as string;
        const data = Uint8Array.from(Buffer.from(raw.startsWith("\\x") ? raw.slice(2) : raw, "hex"));
        if (sha256Hex(data) !== originalSha) throw new Error("original_hash_mismatch"); // stored bytes must still be the pinned original
        original = { assetId: assetId!, sha256: originalSha!, data, facts: await validateOriginal(data) };
        return original;
      };
      const derived = new Set<SpecKey>();
      for (const t of targets) {
        const spec = specKeyFor(t.platform);
        if (!spec) throw new Error("spec_unknown");
        if (!derived.has(spec) && have.get(spec) !== derivationKey(originalSha!, spec)) await persistDerivative(engine, await loadOriginal(), spec);
        derived.add(spec);
        await bindVariantRevision(engine, { assetId: assetId! }, spec, t.variant_id!, t.revision!);
        bound++;
      }
    }
  }

  // Differentiation over the pinned set (channels now image-bound). Skipped-no-image channels are not in the set.
  const inSet = noImage ? textPass.filter((c) => c.bound) : textPass;
  if (inSet.length === 0) return { status: "done", bound, skippedNoImage: skipped, fetched, round: null };
  const profiles = profilesSchema.parse(await rpc("get_selection_profiles", { p_workspace_id: ws, p_hub_id: hub, p_selection_id: sel }));
  const round = await runDifferentiationRound({
    rpc, workspaceId: ws, hubId: hub, selectionId: sel, round: a.round,
    profileOf: async (snapshotId) => {
      const p = profiles.find((x) => x.snapshot_id === snapshotId);
      if (!p) throw new Error("profile_not_pinned");
      return profileFromLayers(p.layers, p.platform as Platform);
    },
  });
  return { status: "done", bound, skippedNoImage: skipped, fetched, round };
}
