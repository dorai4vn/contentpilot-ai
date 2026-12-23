import "server-only";

import { getHubRole, type HubRole } from "@/lib/channels/queries";
import { createClient } from "@/lib/supabase/server";
import { AUTOMATION_PAGE_SIZE, type AutomationFilters, type BulkPatch, type ChannelConfigInput } from "@/lib/validation/channel-automation";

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
  /** Authoritative effective state from cp08_read_effective_state (informational snapshot, never a send authorization); null = unreadable => "Không xác định". */
  effective: EffectiveState | null;
};
export type EffectiveState = {
  status: "blocked" | "no_known_blocker"; blocker: string | null; effectiveMode: "off" | "semi" | "auto"; projectMode: "off" | "semi" | "auto"; autoSource: "auto_timed" | "auto_persistent" | null;
  quota: { status: "known" | "partial" | "exhausted" | "cap_missing"; remaining: number | null; partial: boolean };
};
export type SaveResult = { result: "created" | "updated" | "unchanged" | "conflict" | "forbidden" | "invalid" | "failed"; version?: number | null };

/** HUBs of the workspace this user may open (hub_access_role), for the HUB filter. */
export async function listAuthorizedHubs(workspaceId: string, hubs: { id: string; name: string }[]): Promise<{ id: string; name: string; role: HubRole }[]> {
  const roles = await Promise.all(hubs.map(async (h) => ({ ...h, role: await getHubRole(workspaceId, h.id) })));
  return roles.flatMap((h) => (h.role ? [{ id: h.id, name: h.name, role: h.role }] : []));
}

/**
 * The single page definition shared by the list and the bulk binding: ONE read-only RPC (cp08_list_channel_page, SECURITY INVOKER) applies every filter
 * (search, platform, status, health, configured mode, group, parent stop) in the database BEFORE the stable (name,id) order and the 50-row page. It always
 * returns up to 51 rows: the 51st is only the "has more" lookahead and is dropped here, so bulk never includes it. An error never falls back to an unfiltered list.
 */
async function channelPage(supabase: Awaited<ReturnType<typeof createClient>>, workspaceId: string, hubId: string, page: number, filters: AutomationFilters) {
  if (filters.group === "invalid" || filters.parent === "invalid") return { data: null, error: { code: "22023" } };
  const { data, error } = await supabase.rpc("cp08_list_channel_page", {
    p_workspace_id: workspaceId, p_hub_id: hubId, p_page: page, p_q: filters.q ?? null, p_platform: filters.platform ?? null, p_status: filters.status ?? null,
    p_health: filters.health ?? null, p_mode: filters.mode ?? null, p_group_id: filters.group ?? null, p_parent_stop: filters.parent ?? null,
  });
  // fail closed: wrong size or any row without a string id (never ids.push(undefined) into the bulk binding)
  if (error || !Array.isArray(data) || data.length > AUTOMATION_PAGE_SIZE + 1 || data.some((r) => !r || typeof r.id !== "string")) return { data: null, error: error ?? { code: "malformed" } };
  return { data, error: null };
}

export async function listAutomationRows(workspaceId: string, hubId: string, page: number, filters: AutomationFilters = {}): Promise<{ items: AutomationRow[]; hasMore: boolean; hubStop: StopRow | null }> {
  const supabase = await createClient();
  const { data: ch, error } = await channelPage(supabase, workspaceId, hubId, page, filters);
  if (error) throw new Error("Could not load channels");
  const rows = ch ?? [];
  const pageRows = rows.slice(0, AUTOMATION_PAGE_SIZE);
  const ids = pageRows.map((r) => r.id);
  // The HUB stop row is loaded even for an empty page (the HUB control must stay visible); channel rows only back the exact-version controls.
  // The *effective* state per visible channel (<= 50) comes from the fail-closed Phase 3 RPC cp08_effective_stop, never from inferring absent rows.
  // ONE batch call for the whole visible page (<= 50). A missing RPC / error / malformed payload degrades every row to unknown (rollout/rollback safe).
  const [cfg, stops, eff, es] = await Promise.all([
    ids.length ? supabase.from("cp08_channel_automation").select("*").eq("workspace_id", workspaceId).eq("hub_id", hubId).in("channel_id", ids) : Promise.resolve({ data: [], error: null }),
    supabase.from("cp08_stops").select("scope_kind, scope_id, active, version, reason_code, set_at").eq("workspace_id", workspaceId).eq("hub_id", hubId).in("scope_kind", ["hub", "channel"]),
    Promise.all(ids.map((id) => supabase.rpc("cp08_effective_stop", { p_channel_id: id }))),
    ids.length ? supabase.rpc("cp08_read_effective_state", { p_workspace_id: workspaceId, p_hub_id: hubId, p_channel_ids: ids }) : Promise.resolve(undefined),
  ]);
  const effBy = parseEffectiveState(es);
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
      effective: effBy.get(r.id) ?? null,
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
  const unknown: StopState = { hub: null, group: null, channel: null };
  if (!res || res.error || !res.data || typeof res.data !== "object" || Array.isArray(res.data)) return unknown;
  const d = res.data as { code?: unknown; hub?: unknown; group?: unknown; channel?: unknown };
  const b = (v: unknown) => (typeof v === "boolean" ? v : null);
  const code = d.code ?? null;
  // Phase 3 contract: code is one of these or null; `group` is coalesced to false by the RPC (a missing membership stop row reads as false).
  const active = ({ stopped_hub: "hub", stopped_group: "group", stopped_channel: "channel" } as const)[code as "stopped_hub"];
  if (code !== null && !active && code !== "stop_state_missing") return unknown;
  const out: StopState = { hub: b(d.hub), group: b(d.group), channel: b(d.channel) };
  if (code === null) return out.hub === false && out.group === false && out.channel === false ? out : unknown; // "no block" only when fully proven
  if (active && out[active] !== true) return unknown; // code contradicts the payload
  if (out.group === false) out.group = null; // with any code present, group=false may hide a missing row
  return out;
}

/** Strict parser of cp08_read_effective_state: anything not exactly the documented shape is dropped (=> that row is unknown). Never infers a value. */
export function parseEffectiveState(res: { data: unknown; error: unknown } | undefined): Map<string, EffectiveState> {
  const out = new Map<string, EffectiveState>();
  const items = res && !res.error && res.data && typeof res.data === "object" ? (res.data as { items?: unknown }).items : null;
  if (!Array.isArray(items)) return out;
  const modes = ["off", "semi", "auto"], qs = ["known", "partial", "exhausted", "cap_missing"];
  for (const i of items as Record<string, unknown>[]) {
    const q = (i?.quota ?? {}) as Record<string, unknown>;
    const ok = typeof i?.channel_id === "string" && !out.has(i.channel_id) && (i.status === "blocked" || i.status === "no_known_blocker") && (i.status === "blocked") === (typeof i.blocker === "string")
      && modes.includes(String(i.effective_mode)) && modes.includes(String(i.project_mode)) && qs.includes(String(q.status))
      && (q.remaining === null || (typeof q.remaining === "number" && Number.isInteger(q.remaining) && q.remaining >= 0)) && typeof q.partial === "boolean";
    if (!ok) continue;
    out.set(i.channel_id as string, { status: i.status as EffectiveState["status"], blocker: (i.blocker as string | null) ?? null, effectiveMode: i.effective_mode as EffectiveState["effectiveMode"],
      projectMode: i.project_mode as EffectiveState["projectMode"], autoSource: i.auto_source === "auto_timed" || i.auto_source === "auto_persistent" ? i.auto_source : null,
      quota: { status: q.status as EffectiveState["quota"]["status"], remaining: q.remaining as number | null, partial: q.partial as boolean } });
  }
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

export type BulkItem = { channelId: string; expectedVersion: number | null };

/**
 * Applies a validated patch to the selected channels through the per-item-authorized bulk RPC. Only ids on the SAME bounded page (same order as the list) are sent;
 * others are "skipped". Only the touched keys are sent (the RPC keeps every omitted value per row) with the version the user saw (a stale page conflicts, never re-based).
 * The result is reconciled to exactly one outcome per selected id in input order; missing/duplicate/unexpected RPC items never count as success.
 */
export async function bulkApply(workspaceId: string, hubId: string, page: number, selected: BulkItem[], patch: BulkPatch, filters: AutomationFilters = {}): Promise<BulkOutcome[] | null> {
  const supabase = await createClient();
  const chs = await channelPage(supabase, workspaceId, hubId, page, filters);
  if (chs.error) return null;
  const onPage = new Set((chs.data ?? []).slice(0, AUTOMATION_PAGE_SIZE).map((c) => c.id)); // never the lookahead row
  const sendable = selected.filter((s) => onPage.has(s.channelId));
  const items = sendable.map((s) => ({ channel_id: s.channelId, expected_version: s.expectedVersion, config: patch }));
  const got = new Map<string, BulkOutcome["result"] | null>();
  if (items.length) {
    const { data, error } = await supabase.rpc("cp08_set_channel_automation_bulk", { p_items: items });
    if (error) return null;
    const list = ((data ?? {}) as { items?: unknown }).items;
    const ok = ["created", "updated", "unchanged", "conflict"];
    const sent = new Set(items.map((i) => i.channel_id));
    for (const i of Array.isArray(list) ? (list as { channel_id?: unknown; result?: unknown }[]) : []) {
      const id = typeof i?.channel_id === "string" ? i.channel_id : "";
      if (!sent.has(id)) continue; // unexpected item
      got.set(id, got.has(id) ? null : ok.includes(String(i.result)) ? (i.result as BulkOutcome["result"]) : "refused"); // duplicate => refused
    }
  }
  const sentIds = new Set(sendable.map((s) => s.channelId));
  return selected.map((s): BulkOutcome => ({ channelId: s.channelId, result: !sentIds.has(s.channelId) ? "skipped" : got.get(s.channelId) ?? "refused" }));
}

export const GROUP_OPTIONS_MAX = 100;

/**
 * Group choices of ONE HUB (RLS: HUB viewers). Bounded: reads MAX+1 rows so a longer list is reported as truncated (never silently cut); null = unreadable.
 * A group beyond the first MAX stays reachable: `search` is a literal case-insensitive name substring (<= 60 chars) applied in the database, and the currently
 * selected group (`selectedId`) is always resolved by id so its name is shown even when it is outside the listed window.
 */
export async function listGroupOptions(workspaceId: string, hubId: string, search?: string, selectedId?: string): Promise<{ options: { id: string; name: string }[]; truncated: boolean } | null> {
  const supabase = await createClient();
  let query = supabase.from("channel_groups").select("id, name").eq("workspace_id", workspaceId).eq("hub_id", hubId);
  const term = (search ?? "").trim().slice(0, 60);
  if (term) query = query.ilike("name", `%${term.replace(/[\\%_]/g, "\\$&")}%`);
  const { data, error } = await query.order("name").order("id").limit(GROUP_OPTIONS_MAX + 1);
  if (error || !data) return null;
  const options = data.slice(0, GROUP_OPTIONS_MAX);
  if (selectedId && !options.some((g) => g.id === selectedId)) {
    const { data: sel } = await supabase.from("channel_groups").select("id, name").eq("workspace_id", workspaceId).eq("hub_id", hubId).eq("id", selectedId).maybeSingle();
    if (sel) options.unshift(sel);
  }
  return { options, truncated: data.length > GROUP_OPTIONS_MAX };
}
