import "server-only";

import { getHubRole, type HubRole } from "@/lib/channels/queries";
import { createClient } from "@/lib/supabase/server";
import { AUTOMATION_PAGE_SIZE, type ChannelConfigInput } from "@/lib/validation/channel-automation";

/**
 * CP08 Phase 7 (#163) — Channel Automation read/write layer. Runs as the signed-in user: RLS (`has_hub_access`) on the
 * Phase 1 tables and the Phase 3 RPC (`cp08_set_channel_automation`: manager-only, Owner for entering Auto, optimistic
 * version, audit) decide. Nothing here uses the service role, a network call or a send path. The channel identity is the
 * existing `social_channels.id`; name/platform/status are read-only here (Channel Management owns them).
 */
export type ChannelConfig = ChannelConfigInput & { version: number };
export type StopState = { hub: boolean | null; group: boolean | null; channel: boolean | null };
export type AutomationRow = {
  id: string; name: string; platform: "telegram" | "discord" | "facebook"; status: "active" | "archived"; enabled: boolean;
  credentialStatus: "none" | "active" | "revoked";
  /** null = no configuration row yet (closed default: Off, not participating). */
  config: ChannelConfig | null;
  /** null per scope = could not be read (never guessed as "not stopped"). */
  stop: StopState;
};
export type SaveResult = { result: "created" | "updated" | "unchanged" | "conflict" | "forbidden" | "invalid" | "failed"; version?: number | null };

/** HUBs of the workspace this user may open (hub_access_role), for the HUB filter. */
export async function listAuthorizedHubs(workspaceId: string, hubs: { id: string; name: string }[]): Promise<{ id: string; name: string; role: HubRole }[]> {
  const roles = await Promise.all(hubs.map(async (h) => ({ ...h, role: await getHubRole(workspaceId, h.id) })));
  return roles.flatMap((h) => (h.role ? [{ id: h.id, name: h.name, role: h.role }] : []));
}

/** One bounded page ordered by (name, id); fetches one extra row to know whether a next page exists. No total is invented. */
export async function listAutomationRows(workspaceId: string, hubId: string, page: number): Promise<{ items: AutomationRow[]; hasMore: boolean }> {
  const supabase = await createClient();
  const from = (page - 1) * AUTOMATION_PAGE_SIZE;
  const { data: ch, error } = await supabase.from("social_channels")
    .select("id, name, platform, status, enabled, credential_status").eq("workspace_id", workspaceId).eq("hub_id", hubId)
    .order("name").order("id").range(from, from + AUTOMATION_PAGE_SIZE);
  if (error) throw new Error("Could not load channels");
  const rows = ch ?? [];
  const pageRows = rows.slice(0, AUTOMATION_PAGE_SIZE);
  const ids = pageRows.map((r) => r.id);
  if (ids.length === 0) return { items: [], hasMore: false };
  const [cfg, stops, members] = await Promise.all([
    supabase.from("cp08_channel_automation").select("*").eq("workspace_id", workspaceId).eq("hub_id", hubId).in("channel_id", ids),
    supabase.from("cp08_stops").select("scope_kind, scope_id, active").eq("workspace_id", workspaceId).eq("hub_id", hubId),
    supabase.from("channel_group_members").select("channel_id, group_id").eq("workspace_id", workspaceId).eq("hub_id", hubId).in("channel_id", ids),
  ]);
  if (cfg.error) throw new Error("Could not load channel automation");
  const cfgBy = new Map((cfg.data ?? []).map((c) => [c.channel_id, c]));
  const stopsOk = !stops.error;
  const stopBy = new Map((stops.data ?? []).map((s) => [`${s.scope_kind}:${s.scope_id}`, s.active]));
  const groupsOk = !members.error;
  const groupsOf = new Map<string, string[]>();
  for (const m of members.data ?? []) groupsOf.set(m.channel_id, [...(groupsOf.get(m.channel_id) ?? []), m.group_id]);
  const items = pageRows.map((r): AutomationRow => {
    const c = cfgBy.get(r.id);
    // absent stop row = unknown, never "no stop" (design G3 stop_state_missing)
    const known = (kind: string, id: string) => (stopsOk ? stopBy.get(`${kind}:${id}`) ?? null : null);
    const groupStops = (groupsOf.get(r.id) ?? []).map((g) => known("group", g));
    const group = !groupsOk || groupStops.includes(null) ? null : groupStops.some(Boolean);
    return {
      id: r.id, name: r.name, platform: r.platform, status: r.status, enabled: r.enabled, credentialStatus: r.credential_status,
      config: c ? { participates: c.participates, configured_mode: c.configured_mode, auto_persistent_opt_in: c.auto_persistent_opt_in, window_start_min: c.window_start_min,
        window_end_min: c.window_end_min, days_mask: c.days_mask, min_gap_minutes: c.min_gap_minutes, daily_quota: c.daily_quota, version: c.version } : null,
      stop: { hub: known("hub", hubId), group, channel: known("channel", r.id) },
    };
  });
  return { items, hasMore: rows.length > AUTOMATION_PAGE_SIZE };
}

/** Maps the RPC outcome to a closed set; DB errors/codes never reach the client. */
export async function saveChannelConfig(channelId: string, expectedVersion: number | null, config: ChannelConfigInput): Promise<SaveResult> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("cp08_set_channel_automation", { p_channel_id: channelId, p_expected_version: expectedVersion, p_config: config });
  if (error) return { result: error.code === "42501" ? "forbidden" : error.code === "22023" ? "invalid" : "failed" };
  const r = (data ?? {}) as { result?: string; version?: number | null };
  const known = ["created", "updated", "unchanged", "conflict"] as const;
  return known.includes(r.result as (typeof known)[number]) ? { result: r.result as (typeof known)[number], version: r.version ?? null } : { result: "failed" };
}
