import "server-only";

import { createClient } from "@/lib/supabase/server";
import type { Json } from "@/types/database";

import { resolveEffectiveProfile } from "./resolver";
import { POLICY_VERSION } from "./system-rules";
import { FIELD_KEYS, type EffectiveProfile, type Layer, type Platform, type ProfileRules, type ResolveContext, type Scope } from "./types";

/**
 * Content Profiles data access (CP05). Everything runs as the signed-in user: RLS (`has_hub_access`) and each RPC (`assert_hub_access`)
 * decide; nothing here uses the service role, reads ENV for channels or calls a platform. Error messages never leak database text.
 */
export const PROFILE_PAGE_SIZE = 20;
export type ContentProfile = {
  id: string; scope: Scope; platform: Platform | null; brandKey: string | null; channelId: string | null; name: string;
  status: "active" | "archived"; currentRevision: number; updatedAt: string;
};
export type ProfileRevision = { revision: number; kind: string; rulesHash: string; createdBy: string | null; createdAt: string; rules: ProfileRules };
export type ProfileWriteError = "forbidden" | "not_found" | "duplicate" | "invalid" | "limit" | "conflict" | "failed";

export function toProfileWriteError(error: { code?: string } | null): ProfileWriteError {
  switch (error?.code) {
    case "42501": return "forbidden";
    case "CP404": return "not_found";
    case "23505": return "duplicate";
    case "22023": case "23514": case "23503": return "invalid";
    case "54000": return "limit";
    case "40001": return "conflict";
    default: return "failed";
  }
}

/** Defensive parse of stored rules (the database already normalised them); unknown shapes degrade to "no rules", never throw. */
export function toRules(json: Json): ProfileRules {
  if (!json || typeof json !== "object" || Array.isArray(json)) return { schema: 1, fields: {} };
  const raw = json as { editorial_disabled?: unknown; fields?: Record<string, { value?: unknown; mandatory?: unknown; enabled?: unknown }> };
  const fields: Record<string, unknown> = {};
  for (const key of FIELD_KEYS) {
    const f = raw.fields?.[key];
    if (f && "value" in f) fields[key] = { value: f.value, mandatory: f.mandatory === true, enabled: f.enabled !== false };
  }
  return { schema: 1, fields: fields as ProfileRules["fields"], ...(raw.editorial_disabled === true ? { editorial_disabled: true } : raw.editorial_disabled === false ? { editorial_disabled: false } : {}) };
}

type ProfileRow = { id: string; scope: Scope; platform: Platform | null; brand_key: string | null; channel_id: string | null; name: string; status: "active" | "archived"; current_revision: number; updated_at: string };
const COLS = "id, scope, platform, brand_key, channel_id, name, status, current_revision, updated_at";
const toProfile = (r: ProfileRow): ContentProfile => ({ id: r.id, scope: r.scope, platform: r.platform, brandKey: r.brand_key, channelId: r.channel_id, name: r.name, status: r.status, currentRevision: r.current_revision, updatedAt: r.updated_at });

/** Bounded page (indexed by hub/scope/created_at/id); fetches one extra row to know whether a next page exists. */
export async function listProfiles(workspaceId: string, hubId: string, opts: { scope: Scope | null; page: number }): Promise<{ items: ContentProfile[]; hasMore: boolean }> {
  const supabase = await createClient();
  let q = supabase.from("content_profiles").select(COLS).eq("workspace_id", workspaceId).eq("hub_id", hubId);
  if (opts.scope) q = q.eq("scope", opts.scope);
  const from = (opts.page - 1) * PROFILE_PAGE_SIZE;
  const { data, error } = await q.order("scope").order("created_at", { ascending: true }).order("id").range(from, from + PROFILE_PAGE_SIZE);
  if (error) throw new Error("Could not load profiles");
  const rows = (data ?? []) as ProfileRow[];
  return { items: rows.slice(0, PROFILE_PAGE_SIZE).map(toProfile), hasMore: rows.length > PROFILE_PAGE_SIZE };
}

export async function getProfile(workspaceId: string, hubId: string, profileId: string): Promise<ContentProfile | null> {
  const supabase = await createClient();
  const { data, error } = await supabase.from("content_profiles").select(COLS).eq("workspace_id", workspaceId).eq("hub_id", hubId).eq("id", profileId).maybeSingle();
  if (error) throw new Error("Could not load profile");
  return data ? toProfile(data as ProfileRow) : null;
}

export async function listRevisions(workspaceId: string, hubId: string, profileId: string, page: number): Promise<{ items: ProfileRevision[]; hasMore: boolean }> {
  const supabase = await createClient();
  const from = (page - 1) * PROFILE_PAGE_SIZE;
  const { data, error } = await supabase.from("content_profile_revisions").select("revision, kind, rules_hash, created_by, created_at, rules")
    .eq("workspace_id", workspaceId).eq("hub_id", hubId).eq("profile_id", profileId).order("revision", { ascending: false }).range(from, from + PROFILE_PAGE_SIZE);
  if (error) throw new Error("Could not load revisions");
  const rows = data ?? [];
  return { items: rows.slice(0, PROFILE_PAGE_SIZE).map((r) => ({ revision: r.revision, kind: r.kind, rulesHash: r.rules_hash, createdBy: r.created_by, createdAt: r.created_at, rules: toRules(r.rules) })), hasMore: rows.length > PROFILE_PAGE_SIZE };
}

export async function currentRules(workspaceId: string, hubId: string, profile: ContentProfile): Promise<ProfileRules | null> {
  const { items } = await listRevisions(workspaceId, hubId, profile.id, 1);
  return items.find((r) => r.revision === profile.currentRevision)?.rules ?? null;
}

export async function listBrandAssignments(workspaceId: string, hubId: string): Promise<Map<string, string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.from("channel_brand_assignments").select("channel_id, brand_key").eq("workspace_id", workspaceId).eq("hub_id", hubId).limit(1000);
  if (error) throw new Error("Could not load brands");
  return new Map((data ?? []).map((r) => [r.channel_id, r.brand_key]));
}

export type EffectivePreview = { ok: true; effective: EffectiveProfile; layers: Layer[]; brandKey: string | null; policyVersion: string } | { ok: false; reason: "archived_or_invalid" | "not_found" | "failed" };

/** Effective profile of one channel: deterministic ancestors from the database, pure resolver in code. Fails closed (no fallback). */
export async function previewChannel(workspaceId: string, hubId: string, channelId: string, ctx: Omit<ResolveContext, "platform">): Promise<EffectivePreview> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("get_channel_profile_ancestors", { p_workspace_id: workspaceId, p_hub_id: hubId, p_channel_id: channelId });
  if (error) return { ok: false, reason: error.code === "22023" ? "archived_or_invalid" : error.code === "CP404" ? "not_found" : "failed" };
  const rows = data ?? [];
  const platform = (rows[0]?.platform ?? (await channelPlatform(workspaceId, hubId, channelId))) as Platform | null;
  if (!platform) return { ok: false, reason: "not_found" };
  const layers: Layer[] = rows.map((r) => ({ scope: r.scope, profileId: r.profile_id, revision: r.revision, rulesHash: r.rules_hash, rules: toRules(r.rules) }));
  return { ok: true, effective: resolveEffectiveProfile(layers, { ...ctx, platform }), layers, brandKey: rows[0]?.brand_key ?? null, policyVersion: POLICY_VERSION };
}
async function channelPlatform(workspaceId: string, hubId: string, channelId: string): Promise<string | null> {
  const supabase = await createClient();
  const { data } = await supabase.from("social_channels").select("platform").eq("workspace_id", workspaceId).eq("hub_id", hubId).eq("id", channelId).maybeSingle();
  return data?.platform ?? null;
}

type Res<T = undefined> = Promise<{ error: ProfileWriteError } | ({ error?: undefined } & (T extends undefined ? object : { value: T }))>;
const args = (ws: string, hub: string) => ({ p_workspace_id: ws, p_hub_id: hub });

export async function createProfile(ws: string, hub: string, i: { scope: Scope; platform: Platform | null; brandKey: string | null; channelId: string | null; name: string; usePreset: boolean }): Res<string> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("create_content_profile", { ...args(ws, hub), p_scope: i.scope, p_platform: i.platform, p_brand_key: i.brandKey, p_channel_id: i.channelId, p_name: i.name, p_use_preset: i.usePreset });
  return error || !data ? { error: toProfileWriteError(error) } : { value: data };
}
export async function saveRevision(ws: string, hub: string, profileId: string, expected: number, rules: ProfileRules): Res<number> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("save_content_profile_revision", { ...args(ws, hub), p_profile_id: profileId, p_expected_revision: expected, p_rules: rules as unknown as Json });
  return error || data == null ? { error: toProfileWriteError(error) } : { value: data };
}
export async function toggleRule(ws: string, hub: string, profileId: string, expected: number, field: string, kind: "enabled" | "mandatory", on: boolean): Res<number> {
  const supabase = await createClient();
  const { data, error } = kind === "enabled"
    ? await supabase.rpc("set_content_profile_rule_enabled", { ...args(ws, hub), p_profile_id: profileId, p_expected_revision: expected, p_field: field, p_enabled: on })
    : await supabase.rpc("set_content_profile_rule_mandatory", { ...args(ws, hub), p_profile_id: profileId, p_expected_revision: expected, p_field: field, p_mandatory: on });
  return error || data == null ? { error: toProfileWriteError(error) } : { value: data };
}
export async function setHubEditorialDisabled(ws: string, hub: string, expected: number, disabled: boolean): Res<number> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("set_hub_editorial_disabled", { ...args(ws, hub), p_expected_revision: expected, p_disabled: disabled });
  return error || data == null ? { error: toProfileWriteError(error) } : { value: data };
}
export async function restoreDefaults(ws: string, hub: string, profileId: string, expected: number): Res<number> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("restore_content_profile_defaults", { ...args(ws, hub), p_profile_id: profileId, p_expected_revision: expected });
  return error || data == null ? { error: toProfileWriteError(error) } : { value: data };
}
export async function setProfileStatus(ws: string, hub: string, profileId: string, status: "active" | "archived"): Res {
  const supabase = await createClient();
  const { error } = await supabase.rpc("set_content_profile_status", { ...args(ws, hub), p_profile_id: profileId, p_status: status });
  return error ? { error: toProfileWriteError(error) } : {};
}
export async function assignBrand(ws: string, hub: string, channelId: string, brandKey: string | null): Res {
  const supabase = await createClient();
  const { error } = await supabase.rpc("assign_channel_brand", { ...args(ws, hub), p_channel_id: channelId, p_brand_key: brandKey });
  return error ? { error: toProfileWriteError(error) } : {};
}
