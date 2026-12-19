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
export type StopRow = { scopeId: string; active: boolean; version: number; reasonCode: string | null; setAt: string };
export type AutomationRow = {
  id: string; name: string; platform: "telegram" | "discord" | "facebook"; status: "active" | "archived"; enabled: boolean;
  credentialStatus: "none" | "active" | "revoked";
  /** null = no configuration row yet (closed default: Off, not participating). */
  config: ChannelConfig | null;
  /** null per scope = could not be read (never guessed as "not stopped"). */
  stop: StopState;
  /** The channel-scope stop row (the only scope controllable from a channel row); null = unreadable/absent. */
  channelStop: StopRow | null;
};
export type SaveResult = { result: "created" | "updated" | "unchanged" | "conflict" | "forbidden" | "invalid" | "failed"; version?: number | null };

/** HUBs of the workspace this user may open (hub_access_role), for the HUB filter. */
export async function listAuthorizedHubs(workspaceId: string, hubs: { id: string; name: string }[]): Promise<{ id: string; name: string; role: HubRole }[]> {
  const roles = await Promise.all(hubs.map(async (h) => ({ ...h, role: await getHubRole(workspaceId, h.id) })));
  return roles.flatMap((h) => (h.role ? [{ id: h.id, name: h.name, role: h.role }] : []));
}

/** One bounded page ordered by (name, id); fetches one extra row to know whether a next page exists. No total is invented. */
export async function listAutomationRows(workspaceId: string, hubId: string, page: number): Promise<{ items: AutomationRow[]; hasMore: boolean; hubStop: StopRow | null }> {
  const supabase = await createClient();
  const from = (page - 1) * AUTOMATION_PAGE_SIZE;
  const { data: ch, error } = await supabase.from("social_channels")
    .select("id, name, platform, status, enabled, credential_status").eq("workspace_id", workspaceId).eq("hub_id", hubId)
    .order("name").order("id").range(from, from + AUTOMATION_PAGE_SIZE);
  if (error) throw new Error("Could not load channels");
  const rows = ch ?? [];
  const pageRows = rows.slice(0, AUTOMATION_PAGE_SIZE);
  const ids = pageRows.map((r) => r.id);
  // The HUB stop row is loaded even for an empty page (the HUB control must stay visible); channel rows only back the exact-version controls.
  // The *effective* state per visible channel (<= 50) comes from the fail-closed Phase 3 RPC cp08_effective_stop, never from inferring absent rows.
  const [cfg, stops, eff] = await Promise.all([
    ids.length ? supabase.from("cp08_channel_automation").select("*").eq("workspace_id", workspaceId).eq("hub_id", hubId).in("channel_id", ids) : Promise.resolve({ data: [], error: null }),
    supabase.from("cp08_stops").select("scope_kind, scope_id, active, version, reason_code, set_at").eq("workspace_id", workspaceId).eq("hub_id", hubId).in("scope_kind", ["hub", "channel"]),
    Promise.all(ids.map((id) => supabase.rpc("cp08_effective_stop", { p_channel_id: id }))),
  ]);
  if (cfg.error) throw new Error("Could not load channel automation");
  const cfgBy = new Map((cfg.data ?? []).map((c) => [c.channel_id, c]));
  const stopRow = (kind: string, id: string): StopRow | null => { const s = (stops.data ?? []).find((x) => x.scope_kind === kind && x.scope_id === id); return s ? { scopeId: s.scope_id, active: s.active, version: s.version, reasonCode: s.reason_code, setAt: s.set_at } : null; };
  const items = pageRows.map((r, i): AutomationRow => {
    const c = cfgBy.get(r.id);
    return {
      id: r.id, name: r.name, platform: r.platform, status: r.status, enabled: r.enabled, credentialStatus: r.credential_status,
      config: c ? { participates: c.participates, configured_mode: c.configured_mode, auto_persistent_opt_in: c.auto_persistent_opt_in, window_start_min: c.window_start_min,
        window_end_min: c.window_end_min, days_mask: c.days_mask, min_gap_minutes: c.min_gap_minutes, daily_quota: c.daily_quota, version: c.version } : null,
      stop: parseEffectiveStop(eff[i]),
      channelStop: stopRow("channel", r.id),
    };
  });
  return { items, hasMore: rows.length > AUTOMATION_PAGE_SIZE, hubStop: stops.error ? null : stopRow("hub", hubId) };
}

/**
 * Maps the fail-closed `cp08_effective_stop` payload. An RPC error / malformed payload = every scope unknown (never "not stopped").
 * `stop_state_missing` means a scope row is absent: a scope that is not provably active stays unknown when its own value is null; the group value
 * (coalesced to false by the RPC) is treated as unknown when the code says a row is missing and hub/channel are known.
 */
export function parseEffectiveStop(res: { data: unknown; error: unknown } | undefined): StopState {
  if (!res || res.error || !res.data || typeof res.data !== "object") return { hub: null, group: null, channel: null };
  const d = res.data as { code?: string | null; hub?: unknown; group?: unknown; channel?: unknown };
  const b = (v: unknown) => (typeof v === "boolean" ? v : null);
  const out: StopState = { hub: b(d.hub), group: b(d.group), channel: b(d.channel) };
  if (d.code === "stop_state_missing" && out.hub !== null && out.channel !== null && out.group === false) out.group = null;
  return out;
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

/** Context binding: the channel must belong to exactly this workspace + HUB, read as the user (RLS). Anything else = false (no oracle). */
export async function channelInContext(workspaceId: string, hubId: string, channelId: string): Promise<boolean> {
  const supabase = await createClient();
  const { data, error } = await supabase.from("social_channels").select("id").eq("id", channelId).eq("workspace_id", workspaceId).eq("hub_id", hubId).maybeSingle();
  return !error && !!data;
}

export type StopResult = { result: "stopped" | "cleared" | "unchanged" | "conflict" | "forbidden" | "invalid" | "notfound" | "failed"; version?: number | null };

/** Binds (workspace, HUB, scope) through a user/RLS read of the existing stop row, then calls set/clear. OD-3 (who may clear) is enforced by the RPC. */
export async function writeStop(workspaceId: string, hubId: string, kind: "hub" | "channel", scopeId: string, expectedVersion: number, set: boolean, reason?: string): Promise<StopResult> {
  const supabase = await createClient();
  const { data: row, error: readErr } = await supabase.from("cp08_stops").select("scope_id").eq("workspace_id", workspaceId).eq("hub_id", hubId).eq("scope_kind", kind).eq("scope_id", scopeId).maybeSingle();
  if (readErr) return { result: "failed" };
  if (!row) return { result: "notfound" };
  const { data, error } = set
    ? await supabase.rpc("cp08_set_stop", { p_scope_kind: kind, p_scope_id: scopeId, p_expected_version: expectedVersion, p_reason_code: reason ?? null })
    : await supabase.rpc("cp08_clear_stop", { p_scope_kind: kind, p_scope_id: scopeId, p_expected_version: expectedVersion });
  if (error) return { result: error.code === "42501" ? "forbidden" : error.code === "22023" ? "invalid" : "failed" };
  const r = (data ?? {}) as { result?: string; version?: number | null };
  const known = ["stopped", "cleared", "unchanged", "conflict"] as const;
  return known.includes(r.result as (typeof known)[number]) ? { result: r.result as (typeof known)[number], version: r.version ?? null } : { result: "failed" };
}

export type BulkOutcome = { channelId: string; result: "created" | "updated" | "unchanged" | "conflict" | "refused" | "skipped" };

/** Lowers the given channels (all of this HUB, current page) to off/semi through the per-item-authorized bulk RPC. Foreign ids are skipped, never sent. */
export async function bulkLower(workspaceId: string, hubId: string, channelIds: string[], target: "off" | "semi"): Promise<BulkOutcome[] | null> {
  const supabase = await createClient();
  const [chs, cfgs] = await Promise.all([
    supabase.from("social_channels").select("id").eq("workspace_id", workspaceId).eq("hub_id", hubId).in("id", channelIds),
    supabase.from("cp08_channel_automation").select("*").eq("workspace_id", workspaceId).eq("hub_id", hubId).in("channel_id", channelIds),
  ]);
  if (chs.error || cfgs.error) return null;
  const inCtx = new Set((chs.data ?? []).map((c) => c.id));
  const cfgBy = new Map((cfgs.data ?? []).map((c) => [c.channel_id, c]));
  const items = channelIds.filter((id) => inCtx.has(id)).map((id) => {
    const c = cfgBy.get(id);
    return { channel_id: id, expected_version: c?.version ?? null, config: {
      participates: target !== "off", configured_mode: target, auto_persistent_opt_in: false,
      window_start_min: c?.window_start_min ?? null, window_end_min: c?.window_end_min ?? null, days_mask: c?.days_mask ?? 0, min_gap_minutes: c?.min_gap_minutes ?? 60, daily_quota: c?.daily_quota ?? 0 } };
  });
  const skipped = channelIds.filter((id) => !inCtx.has(id)).map((channelId): BulkOutcome => ({ channelId, result: "skipped" }));
  if (items.length === 0) return skipped;
  const { data, error } = await supabase.rpc("cp08_set_channel_automation_bulk", { p_items: items });
  if (error) return null;
  const list = ((data ?? {}) as { items?: { channel_id?: string; result?: string }[] }).items ?? [];
  const ok = ["created", "updated", "unchanged", "conflict"];
  const out = list.map((i): BulkOutcome => ({ channelId: String(i.channel_id), result: ok.includes(String(i.result)) ? (i.result as BulkOutcome["result"]) : "refused" }));
  return [...out, ...skipped];
}
