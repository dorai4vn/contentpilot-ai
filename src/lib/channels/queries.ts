import "server-only";

import { createClient } from "@/lib/supabase/server";
import { PAGE_SIZE, type Platform } from "@/lib/validation/channels";

import { CredentialDecryptError, CredentialKeyError, decryptCredential, encryptCredential } from "./crypto";
import { checkChannelHealth, type HealthResult } from "./health";

/**
 * Channels / groups / credentials of ONE HUB (CP04). Everything runs as the signed-in user: RLS (`has_hub_access`) and every
 * RPC (`assert_hub_access`) decide, workspace+HUB composite. Nothing here uses the service role or reads ENV for channels.
 * No function returns a credential: the browser only ever sees `credentialStatus`/`credentialVersion`.
 */
export type HubRole = "manager" | "viewer";
export type Channel = {
  id: string; platform: Platform; name: string; targetRef: string; status: "active" | "archived"; enabled: boolean;
  credentialStatus: "none" | "active" | "revoked"; credentialVersion: number;
  healthStatus: "unknown" | "ok" | "degraded" | "failing"; healthCode: string | null;
  identityStatus: "unknown" | "ok" | "failed"; targetStatus: "unknown" | "ok" | "failed";
  publishPermission: "unverified" | "indicated" | "denied"; lastHealthAt: string | null;
};
export type ChannelGroup = { id: string; name: string; platform: Platform | null; brand: string | null; status: "active" | "archived" };
export type HubGrant = { userId: string; role: HubRole };

export type ChannelWriteError = "forbidden" | "not_found" | "duplicate" | "invalid" | "limit" | "conflict" | "key_missing" | "cooldown" | "failed";

export function toChannelWriteError(error: { code?: string } | null): ChannelWriteError {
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
type Result = { error?: ChannelWriteError };

const COLUMNS = "id, platform, name, target_ref, status, enabled, credential_status, credential_version, health_status, health_code, identity_status, target_status, publish_permission, last_health_at";
type Row = { id: string; platform: Platform; name: string; target_ref: string; status: "active" | "archived"; enabled: boolean;
  credential_status: Channel["credentialStatus"]; credential_version: number; health_status: Channel["healthStatus"]; health_code: string | null;
  identity_status: Channel["identityStatus"]; target_status: Channel["targetStatus"]; publish_permission: Channel["publishPermission"]; last_health_at: string | null };
const toChannel = (r: Row): Channel => ({ id: r.id, platform: r.platform, name: r.name, targetRef: r.target_ref, status: r.status, enabled: r.enabled,
  credentialStatus: r.credential_status, credentialVersion: r.credential_version, healthStatus: r.health_status, healthCode: r.health_code,
  identityStatus: r.identity_status, targetStatus: r.target_status, publishPermission: r.publish_permission, lastHealthAt: r.last_health_at });

/** The caller's effective role on the HUB (null = no access, archived, or unknown HUB). Server-side gate for pages/actions. */
export async function getHubRole(workspaceId: string, hubId: string): Promise<HubRole | null> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("hub_access_role", { p_workspace_id: workspaceId, p_hub_id: hubId });
  if (error) return null;
  return data === "manager" || data === "viewer" ? data : null;
}

/** Bounded page (PAGE_SIZE, max 500 pages); fetches one extra row to know whether a next page exists. */
export async function listChannels(workspaceId: string, hubId: string, opts: { page: number; platform?: Platform | null; groupId?: string | null }):
  Promise<{ items: Channel[]; hasMore: boolean }> {
  const supabase = await createClient();
  let ids: string[] | null = null;
  if (opts.groupId) {
    const { data, error } = await supabase.from("channel_group_members").select("channel_id").eq("workspace_id", workspaceId).eq("hub_id", hubId)
      .eq("group_id", opts.groupId).limit(1000);
    if (error) throw new Error("Could not load channels");
    ids = (data ?? []).map((r) => r.channel_id);
    if (ids.length === 0) return { items: [], hasMore: false };
  }
  let q = supabase.from("social_channels").select(COLUMNS).eq("workspace_id", workspaceId).eq("hub_id", hubId);
  if (opts.platform) q = q.eq("platform", opts.platform);
  if (ids) q = q.in("id", ids);
  const from = (opts.page - 1) * PAGE_SIZE;
  const { data, error } = await q.order("created_at", { ascending: true }).order("id").range(from, from + PAGE_SIZE);
  if (error) throw new Error("Could not load channels");
  const rows = (data ?? []) as Row[];
  return { items: rows.slice(0, PAGE_SIZE).map(toChannel), hasMore: rows.length > PAGE_SIZE };
}

export async function listGroups(workspaceId: string, hubId: string): Promise<ChannelGroup[]> {
  const supabase = await createClient();
  const { data, error } = await supabase.from("channel_groups").select("id, name, platform, brand, status")
    .eq("workspace_id", workspaceId).eq("hub_id", hubId).order("created_at", { ascending: true }).order("id").limit(200);
  if (error) throw new Error("Could not load groups");
  return (data ?? []) as ChannelGroup[];
}

/** Explicit HUB grants (Owner only by RLS (CP04.1); anyone else gets only their own row). */
export async function listGrants(workspaceId: string, hubId: string): Promise<HubGrant[]> {
  const supabase = await createClient();
  const { data, error } = await supabase.from("hub_members").select("user_id, role").eq("workspace_id", workspaceId).eq("hub_id", hubId).limit(500);
  if (error) throw new Error("Could not load access");
  return (data ?? []).map((r) => ({ userId: r.user_id, role: r.role }));
}

/**
 * Owner-only identities (display name, email) of THIS workspace's members for the HUB access screen. The RPC itself enforces Owner of
 * the workspace (42501 otherwise); anything else here yields an empty list (the caller then falls back to a neutral label).
 */
export async function listMemberIdentities(workspaceId: string): Promise<Map<string, { displayName: string | null; email: string | null }>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("list_workspace_member_identities", { p_workspace_id: workspaceId });
  if (error) return new Map();
  return new Map((data ?? []).map((r) => [r.user_id, { displayName: r.display_name, email: r.email }]));
}

async function rpcVoid(call: PromiseLike<{ error: { code?: string } | null }>): Promise<Result> {
  const { error } = await call;
  return error ? { error: toChannelWriteError(error) } : {};
}

export async function grantHubMember(ws: string, hub: string, userId: string, role: HubRole): Promise<Result> {
  const supabase = await createClient();
  return rpcVoid(supabase.rpc("grant_hub_member", { p_workspace_id: ws, p_hub_id: hub, p_user_id: userId, p_role: role }));
}
export async function revokeHubMember(ws: string, hub: string, userId: string): Promise<Result> {
  const supabase = await createClient();
  return rpcVoid(supabase.rpc("revoke_hub_member", { p_workspace_id: ws, p_hub_id: hub, p_user_id: userId }));
}
export async function createChannel(ws: string, hub: string, input: { platform: Platform; name: string; targetRef: string }): Promise<Result & { id?: string }> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("create_channel", { p_workspace_id: ws, p_hub_id: hub, p_platform: input.platform, p_name: input.name, p_target_ref: input.targetRef });
  return error || !data ? { error: toChannelWriteError(error) } : { id: data };
}
export async function renameChannel(ws: string, hub: string, channelId: string, name: string): Promise<Result> {
  const supabase = await createClient();
  return rpcVoid(supabase.rpc("update_channel", { p_workspace_id: ws, p_hub_id: hub, p_channel_id: channelId, p_name: name }));
}
/** Multi-channel (#203): Owner-only send switch of one channel. The database decides eligibility, the per-HUB cap and the route. */
export type ChannelEnableCode = "channel_ineligible" | "channel_failing" | "route_not_dynamic" | "fanout_cap_reached" | "facebook_app_review_pending";
export async function setChannelEnabled(ws: string, channelId: string, enabled: boolean): Promise<Result & { code?: ChannelEnableCode }> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("set_route_channel_enabled", { p_workspace_id: ws, p_channel_id: channelId, p_enabled: enabled });
  if (error) return { error: toChannelWriteError(error) };
  const r = data as { ok?: boolean; code?: ChannelEnableCode } | null;
  return r?.ok ? {} : { code: r?.code ?? "channel_ineligible" };
}
/** Owner-only cap of enabled channels per HUB (workspace setting). Lowering it never disables channels already enabled. */
export async function setFanoutCap(ws: string, cap: number): Promise<Result & { previous?: number }> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("set_fanout_cap", { p_workspace_id: ws, p_cap: cap });
  if (error) return { error: toChannelWriteError(error) };
  return { previous: (data as { old?: number } | null)?.old };
}
/** Owner-only: is Meta App Review approved for this workspace (Facebook channels may be enabled)? null when it cannot be read. */
export async function getFacebookAppReview(ws: string): Promise<boolean | null> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("get_facebook_app_review", { p_workspace_id: ws });
  return error ? null : Boolean((data as { approved?: boolean } | null)?.approved);
}
/** Owner-only: approve or revoke App Review. Revoke is refused (code) while a Facebook channel of the workspace is enabled. */
export async function setFacebookAppReview(ws: string, approved: boolean): Promise<Result & { code?: "facebook_channels_enabled" }> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("set_facebook_app_review", { p_workspace_id: ws, p_approved: approved });
  if (error) return { error: toChannelWriteError(error) };
  const r = data as { ok?: boolean; code?: "facebook_channels_enabled" } | null;
  return r?.ok ? {} : { code: r?.code ?? "facebook_channels_enabled" };
}
/** Number of channels currently enabled for sending in this HUB (RLS-scoped count, no rows returned). */
export async function countEnabledChannels(ws: string, hub: string): Promise<number | null> {
  const supabase = await createClient();
  const { count, error } = await supabase.from("social_channels").select("id", { count: "exact", head: true })
    .eq("workspace_id", ws).eq("hub_id", hub).eq("enabled", true);
  return error ? null : count ?? 0;
}
export async function setChannelsStatus(ws: string, hub: string, ids: string[], status: "active" | "archived"): Promise<Result & { count?: number }> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("set_channels_status", { p_workspace_id: ws, p_hub_id: hub, p_channel_ids: ids, p_status: status });
  return error ? { error: toChannelWriteError(error) } : { count: data ?? 0 };
}
export async function createGroup(ws: string, hub: string, input: { name: string; platform: Platform | null; brand: string | null }): Promise<Result> {
  const supabase = await createClient();
  return rpcVoid(supabase.rpc("create_channel_group", { p_workspace_id: ws, p_hub_id: hub, p_name: input.name, p_platform: input.platform, p_brand: input.brand }));
}
export async function renameGroup(ws: string, hub: string, groupId: string, name: string): Promise<Result> {
  const supabase = await createClient();
  return rpcVoid(supabase.rpc("update_channel_group", { p_workspace_id: ws, p_hub_id: hub, p_group_id: groupId, p_name: name }));
}
export async function setGroupStatus(ws: string, hub: string, groupId: string, status: "active" | "archived"): Promise<Result> {
  const supabase = await createClient();
  return rpcVoid(supabase.rpc("set_channel_group_status", { p_workspace_id: ws, p_hub_id: hub, p_group_id: groupId, p_status: status }));
}
export async function changeGroupMembers(ws: string, hub: string, groupId: string, ids: string[], action: "add" | "remove"): Promise<Result & { count?: number }> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("change_group_members", { p_workspace_id: ws, p_hub_id: hub, p_group_id: groupId, p_channel_ids: ids, p_action: action });
  return error ? { error: toChannelWriteError(error) } : { count: data ?? 0 };
}

/** Create or rotate: encrypt on the server (fails closed without a key), then store ciphertext only. The token is not returned or logged. */
export async function saveChannelCredential(ws: string, hub: string, channelId: string, token: string): Promise<Result & { version?: number }> {
  const supabase = await createClient();
  const next = await supabase.rpc("next_credential_version", { p_workspace_id: ws, p_hub_id: hub, p_channel_id: channelId });
  if (next.error || typeof next.data !== "number") return { error: toChannelWriteError(next.error) };
  let sealed: { keyId: string; ciphertext: string };
  try {
    sealed = encryptCredential(token, { workspaceId: ws, hubId: hub, channelId, version: next.data });
  } catch (e) {
    return { error: e instanceof CredentialKeyError ? "key_missing" : "failed" };
  }
  const stored = await rpcVoid(supabase.rpc("store_channel_credential", { p_workspace_id: ws, p_hub_id: hub, p_channel_id: channelId, p_version: next.data, p_key_id: sealed.keyId, p_ciphertext: sealed.ciphertext }));
  return stored.error ? stored : { version: next.data };
}
export async function revokeChannelCredential(ws: string, hub: string, channelId: string): Promise<Result> {
  const supabase = await createClient();
  return rpcVoid(supabase.rpc("revoke_channel_credential", { p_workspace_id: ws, p_hub_id: hub, p_channel_id: channelId }));
}

const COOLDOWN_MS = 15_000;

/** Server-only read-only check (see health.ts). The decrypted token lives only in this call stack. */
export async function runChannelHealthCheck(ws: string, hub: string, channelId: string): Promise<Result & { result?: HealthResult }> {
  const supabase = await createClient();
  const { data: row, error } = await supabase.from("social_channels").select("platform, target_ref, status, last_health_at")
    .eq("workspace_id", ws).eq("hub_id", hub).eq("id", channelId).maybeSingle();
  if (error || !row || row.status !== "active") return { error: "not_found" };
  if (row.last_health_at && Date.now() - Date.parse(row.last_health_at) < COOLDOWN_MS) return { error: "cooldown" };
  const sealed = await supabase.rpc("read_channel_credential_ciphertext", { p_workspace_id: ws, p_hub_id: hub, p_channel_id: channelId });
  if (sealed.error) return { error: toChannelWriteError(sealed.error) };
  const cred = sealed.data?.[0];
  if (!cred) return { error: "not_found" };
  let token: string;
  try {
    token = decryptCredential(cred.ciphertext, { workspaceId: ws, hubId: hub, channelId, version: cred.version });
  } catch (e) {
    return { error: e instanceof CredentialKeyError ? "key_missing" : e instanceof CredentialDecryptError ? "failed" : "failed" };
  }
  const result = await checkChannelHealth({ platform: row.platform, targetRef: row.target_ref, token, graphVersion: process.env.FACEBOOK_GRAPH_VERSION });
  const rec = await supabase.rpc("record_channel_health", { p_workspace_id: ws, p_hub_id: hub, p_channel_id: channelId, p_credential_version: cred.version, p_health: result.health,
    p_code: result.code, p_identity: result.identity, p_target: result.target, p_publish: result.publishPermission });
  return rec.error ? { error: toChannelWriteError(rec.error) } : { result };
}

/** Facebook Connect (FB1/FB2). Page list in clear (never a token); Page tokens only as the app-encrypted ciphertext. */
export type FacebookConnectPage = { page_id: string; name: string; eligible: boolean; reason: "token_invalid" | "scope_missing" | "page_task_missing" | null };
export async function createFacebookConnectSession(ws: string, hub: string, pages: FacebookConnectPage[], keyId: string, ciphertext: string): Promise<Result & { id?: string }> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("create_facebook_connect_session", { p_workspace_id: ws, p_hub_id: hub, p_pages: pages, p_key_id: keyId, p_ciphertext: ciphertext });
  return error || typeof data !== "string" ? { error: toChannelWriteError(error) } : { id: data };
}
/** Creator only and not expired (database-enforced); null when absent. */
export async function readFacebookConnectSession(ws: string, hub: string, id: string): Promise<{ pages: FacebookConnectPage[]; ciphertext: string; expiresAt: string } | null> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("read_facebook_connect_session", { p_workspace_id: ws, p_hub_id: hub, p_session_id: id });
  const row = error ? null : data?.[0];
  return row && Array.isArray(row.pages) ? { pages: row.pages as FacebookConnectPage[], ciphertext: row.ciphertext, expiresAt: row.expires_at } : null;
}
export async function consumeFacebookConnectSession(ws: string, hub: string, id: string): Promise<void> {
  const supabase = await createClient();
  await supabase.rpc("consume_facebook_connect_session", { p_workspace_id: ws, p_hub_id: hub, p_session_id: id });
}
/** Existing Facebook channels of the HUB by Page id (RLS-scoped). */
export async function facebookChannelsByPage(ws: string, hub: string): Promise<Map<string, { id: string; status: "active" | "archived" }> | null> {
  const supabase = await createClient();
  const { data, error } = await supabase.from("social_channels").select("id, target_ref, status")
    .eq("workspace_id", ws).eq("hub_id", hub).eq("platform", "facebook").limit(1000);
  return error ? null : new Map((data ?? []).map((c) => [c.target_ref, { id: c.id, status: c.status as "active" | "archived" }]));
}
/** Records the connect-time Graph verification (token valid for our app, pages_manage_posts granted, Page task) on the channel. */
export async function recordFacebookPublishVerified(ws: string, hub: string, channelId: string, version: number): Promise<Result> {
  const supabase = await createClient();
  return rpcVoid(supabase.rpc("record_channel_health", { p_workspace_id: ws, p_hub_id: hub, p_channel_id: channelId, p_credential_version: version,
    p_health: "ok", p_code: null, p_identity: "ok", p_target: "ok", p_publish: "indicated" }));
}
