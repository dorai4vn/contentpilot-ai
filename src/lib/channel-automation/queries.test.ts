import { beforeEach, describe, expect, it, vi } from "vitest";

const db = vi.hoisted(() => ({ tables: {} as Record<string, { data: unknown; error: unknown }>, rpc: vi.fn(), page: { data: [], error: null } as { data: unknown; error: unknown }, pageCalls: [] as Record<string, unknown>[] }));
vi.mock("server-only", () => ({}));
vi.mock("@/lib/channels/queries", () => ({ getHubRole: vi.fn() }));
vi.mock("@/lib/supabase/server", () => ({
  createClient: async () => ({
    from: (t: string) => {
      const res = db.tables[t] ?? { data: [], error: null };
      const q: Record<string, unknown> = {};
      for (const m of ["select", "eq", "in", "ilike", "order", "limit", "range", "maybeSingle"]) q[m] = () => q;
      q.then = (ok: (v: unknown) => unknown) => Promise.resolve(res).then(ok);
      return q;
    },
    // The single page RPC (all filters in SQL) is recorded separately so per-channel RPC counts stay meaningful.
    rpc: (fn: string, args: Record<string, unknown>) => (fn === "cp08_list_channel_page" ? (db.pageCalls.push(args), Promise.resolve(db.page)) : db.rpc(fn, args)),
  }),
}));

import { bulkApply, listAutomationRows, listGroupOptions, parseEffectiveState, parseEffectiveStop } from "./queries";

const ch = (id: string) => ({ id, name: id, platform: "telegram", status: "active", enabled: true, credential_status: "active" });
beforeEach(() => { db.tables = {}; db.rpc.mockReset(); db.page = { data: [], error: null }; db.pageCalls = []; });

describe("filters (all applied in the database page RPC)", () => {
  it("no matching rows yields an empty page (no leak of other channels)", async () => {
    expect((await listAutomationRows("w", "h", 1, { mode: "auto" })).items).toEqual([]);
  });
  it("a read error fails closed (throws, never an unfiltered list); malformed or oversized payloads too", async () => {
    db.page = { data: null, error: { code: "XX000" } };
    await expect(listAutomationRows("w", "h", 1, { mode: "semi" })).rejects.toThrow();
    db.page = { data: "x", error: null };
    await expect(listAutomationRows("w", "h", 1, {})).rejects.toThrow();
    db.page = { data: Array.from({ length: 52 }, (_, i) => ch(`c${i}`)), error: null };
    await expect(listAutomationRows("w", "h", 1, {})).rejects.toThrow();
    for (const bad of [[null], [{ name: "no id" }], [{ id: 7 }]]) {
      db.page = { data: bad, error: null };
      await expect(listAutomationRows("w", "h", 1, {})).rejects.toThrow();
    }
  });
  it("group picker: >100 groups are reported truncated, a name search stays reachable, the selected group is always resolved", async () => {
    db.tables.channel_groups = { data: Array.from({ length: 101 }, (_, i) => ({ id: `g${i}`, name: `G ${i}` })), error: null };
    const r = await listGroupOptions("w", "h", "G 1%_");
    expect(r?.truncated).toBe(true);
    expect(r?.options).toHaveLength(100);
    db.tables.channel_groups = { data: [{ id: "g9", name: "G 9" }], error: null };
    expect(await listGroupOptions("w", "h", "G 9")).toEqual({ options: [{ id: "g9", name: "G 9" }], truncated: false });
    db.tables.channel_groups = { data: [], error: { code: "XX000" } };
    expect(await listGroupOptions("w", "h")).toBeNull();
  });
  it("sends EVERY filter (incl. group and parent stop) with the page to the single RPC", async () => {
    db.page = { data: [ch("a")], error: null };
    const g = "11111111-1111-4111-8111-111111111111";
    const r = await listAutomationRows("w", "h", 3, { q: "a", platform: "telegram", status: "active", health: "ok", mode: "semi", group: g, parent: "blocked" });
    expect(r.items.map((i) => i.id)).toEqual(["a"]);
    expect(db.pageCalls).toEqual([{ p_workspace_id: "w", p_hub_id: "h", p_page: 3, p_q: "a", p_platform: "telegram", p_status: "active", p_health: "ok", p_mode: "semi", p_group_id: g, p_parent_stop: "blocked" }]);
  });
  it("an invalid group or parent value is refused, never ignored (no RPC, no broadened list)", async () => {
    await expect(listAutomationRows("w", "h", 1, { group: "invalid" })).rejects.toThrow();
    await expect(listAutomationRows("w", "h", 1, { parent: "invalid" })).rejects.toThrow();
    expect(db.pageCalls).toHaveLength(0);
    expect(await bulkApply("w", "h", 1, [{ channelId: "a", expectedVersion: 1 }], { daily_quota: 1 }, { group: "invalid" })).toBeNull();
    expect(db.rpc).not.toHaveBeenCalled();
  });
  it("51 rows = 50 shown + hasMore (the lookahead row is never displayed)", async () => {
    db.page = { data: Array.from({ length: 51 }, (_, i) => ch(`c${i}`)), error: null };
    const r = await listAutomationRows("w", "h", 1);
    expect(r.items).toHaveLength(50);
    expect(r.hasMore).toBe(true);
    expect(r.items.some((i) => i.id === "c50")).toBe(false);
  });
});

describe("parseEffectiveStop (fail-closed)", () => {
  it("RPC error or malformed payload = every scope unknown, never 'not stopped'", () => {
    expect(parseEffectiveStop({ data: null, error: { code: "42501" } })).toEqual({ hub: null, group: null, channel: null });
    expect(parseEffectiveStop({ data: "x", error: null })).toEqual({ hub: null, group: null, channel: null });
    expect(parseEffectiveStop(undefined)).toEqual({ hub: null, group: null, channel: null });
  });
  it("reads stopped hub / group / channel and no-stop allow", () => {
    expect(parseEffectiveStop({ data: { code: "stopped_hub", hub: true, group: false, channel: false }, error: null }).hub).toBe(true);
    expect(parseEffectiveStop({ data: { code: "stopped_group", hub: false, group: true, channel: false }, error: null }).group).toBe(true);
    expect(parseEffectiveStop({ data: { code: "stopped_channel", hub: false, group: false, channel: true }, error: null }).channel).toBe(true);
    expect(parseEffectiveStop({ data: { code: null, hub: false, group: false, channel: false }, error: null })).toEqual({ hub: false, group: false, channel: false });
  });
  it("stop_state_missing keeps null scopes unknown and does not claim the group is clear", () => {
    expect(parseEffectiveStop({ data: { code: "stop_state_missing", hub: false, group: false, channel: null }, error: null })).toEqual({ hub: false, group: null, channel: null });
    expect(parseEffectiveStop({ data: { code: "stop_state_missing", hub: false, group: false, channel: false }, error: null }).group).toBeNull();
  });
  it("unknown code, contradicting code, or a 'no block' payload that is not fully proven stays unknown", () => {
    const U = { hub: null, group: null, channel: null };
    expect(parseEffectiveStop({ data: { code: "weird", hub: true, group: false, channel: false }, error: null })).toEqual(U);
    expect(parseEffectiveStop({ data: { code: "stopped_hub", hub: false, group: false, channel: false }, error: null })).toEqual(U);
    expect(parseEffectiveStop({ data: { code: null, hub: null, group: false, channel: false }, error: null })).toEqual(U);
    expect(parseEffectiveStop({ data: { code: null, hub: false, group: false }, error: null })).toEqual(U);
    expect(parseEffectiveStop({ data: [], error: null })).toEqual(U);
  });
  it("an active stop keeps its known value while a coalesced group=false behind it is unknown", () => {
    expect(parseEffectiveStop({ data: { code: "stopped_hub", hub: true, group: false, channel: false }, error: null })).toEqual({ hub: true, group: null, channel: false });
  });
});

describe("bulkApply (page-bound, reconciled, patch)", () => {
  const SEMI = { participates: true, configured_mode: "semi" as const, auto_persistent_opt_in: false };
  const OFF = { participates: false, configured_mode: "off" as const, auto_persistent_opt_in: false };
  const sel = (...ids: string[]) => ids.map((channelId, i) => ({ channelId, expectedVersion: i + 1 }));
  beforeEach(() => { db.page = { data: [{ id: "a" }, { id: "b" }], error: null }; db.tables.cp08_channel_automation = { data: [], error: null }; });

  it("skips out-of-page ids without sending them and sends the displayed version", async () => {
    db.rpc.mockResolvedValue({ data: { items: [{ channel_id: "a", result: "updated" }] }, error: null });
    const out = await bulkApply("w", "h", 2, sel("a", "zz"), SEMI);
    expect(out).toEqual([{ channelId: "a", result: "updated" }, { channelId: "zz", result: "skipped" }]);
    const items = db.rpc.mock.calls[0][1].p_items;
    expect(items).toHaveLength(1);
    expect(items[0]).toMatchObject({ channel_id: "a", expected_version: 1 });
  });
  it("never sends the lookahead (51st) row, binds the same filters, and an RPC error is a refusal (no unfiltered fallback)", async () => {
    db.page = { data: [...Array.from({ length: 50 }, (_, i) => ({ id: `c${i}` })), { id: "look" }], error: null };
    db.rpc.mockResolvedValue({ data: { items: [{ channel_id: "c0", result: "updated" }] }, error: null });
    const out = await bulkApply("w", "h", 1, [{ channelId: "c0", expectedVersion: 1 }, { channelId: "look", expectedVersion: 1 }], { daily_quota: 2 }, { parent: "blocked" });
    expect(out).toEqual([{ channelId: "c0", result: "updated" }, { channelId: "look", result: "skipped" }]);
    expect(db.pageCalls[0]).toMatchObject({ p_parent_stop: "blocked", p_page: 1 });
    db.page = { data: null, error: { code: "42501" } };
    expect(await bulkApply("w", "h", 1, [{ channelId: "c0", expectedVersion: 1 }], { daily_quota: 2 })).toBeNull();
  });
  it("no on-page id => no RPC and never a false 0/0 success", async () => {
    const out = await bulkApply("w", "h", 1, sel("zz"), OFF);
    expect(db.rpc).not.toHaveBeenCalled();
    expect(out).toEqual([{ channelId: "zz", result: "skipped" }]);
  });
  it("missing, unexpected, duplicate and reordered RPC items fail closed, one outcome per id in input order", async () => {
    db.rpc.mockResolvedValue({ data: { items: [{ channel_id: "b", result: "updated" }, { channel_id: "x", result: "updated" }, { channel_id: "a", result: "updated" }, { channel_id: "a", result: "updated" }] }, error: null });
    expect(await bulkApply("w", "h", 1, sel("a", "b"), SEMI)).toEqual([{ channelId: "a", result: "refused" }, { channelId: "b", result: "updated" }]);
    db.rpc.mockResolvedValue({ data: { items: [] }, error: null });
    expect(await bulkApply("w", "h", 1, sel("a", "b"), SEMI)).toEqual([{ channelId: "a", result: "refused" }, { channelId: "b", result: "refused" }]);
    db.rpc.mockResolvedValue({ data: { items: "nope" }, error: null });
    expect((await bulkApply("w", "h", 1, sel("a"), SEMI))?.[0].result).toBe("refused");
  });
  it("sends ONLY the touched keys (zero/null/clear preserved) and never re-reads versions or config", async () => {
    db.rpc.mockResolvedValue({ data: { items: [{ channel_id: "a", result: "updated" }, { channel_id: "b", result: "unchanged" }] }, error: null });
    await bulkApply("w", "h", 1, sel("a", "b"), { daily_quota: 0, window_start_min: null, window_end_min: null });
    const items = db.rpc.mock.calls[0][1].p_items;
    expect(items.map((i: { config: unknown }) => i.config)).toEqual([{ daily_quota: 0, window_start_min: null, window_end_min: null }, { daily_quota: 0, window_start_min: null, window_end_min: null }]);
    expect(items.map((i: { expected_version: number }) => i.expected_version)).toEqual([1, 2]);
  });
  it("keeps a per-item conflict and treats an RPC error as a generic failure", async () => {
    db.rpc.mockResolvedValue({ data: { items: [{ channel_id: "a", result: "conflict" }, { channel_id: "b", result: "boom" }] }, error: null });
    expect(await bulkApply("w", "h", 1, sel("a", "b"), SEMI)).toEqual([{ channelId: "a", result: "conflict" }, { channelId: "b", result: "refused" }]);
    db.rpc.mockResolvedValue({ data: null, error: { code: "XX000", message: "secret" } });
    expect(await bulkApply("w", "h", 1, sel("a"), SEMI)).toBeNull();
  });
});

describe("listAutomationRows", () => {
  it("empty HUB page still returns the HUB stop row (control stays visible) and calls no per-channel RPC", async () => {
    db.page = { data: [], error: null };
    db.tables.cp08_stops = { data: [{ scope_kind: "hub", scope_id: "h", active: true, version: 3, reason_code: "incident", set_at: "2026-01-01T00:00:00Z" }], error: null };
    const r = await listAutomationRows("w", "h", 1);
    expect(r.items).toEqual([]);
    expect(r.hubStop).toMatchObject({ active: true, version: 3 });
    expect(db.rpc).not.toHaveBeenCalled();
  });
  it("uses cp08_effective_stop per visible channel; an RPC error stays unknown", async () => {
    db.page = { data: [ch("a"), ch("b")], error: null };
    db.rpc.mockImplementation(async (_fn: string, args: { p_channel_id: string }) =>
      args.p_channel_id === "a" ? { data: { code: "stopped_hub", hub: true, group: false, channel: false }, error: null } : { data: null, error: { code: "XX000" } });
    const r = await listAutomationRows("w", "h", 1);
    expect(db.rpc).toHaveBeenCalledTimes(3); // 2 per-channel stops + ONE batch effective-state read for the page
    expect(db.rpc).toHaveBeenCalledWith("cp08_effective_stop", { p_channel_id: "a" });
    expect(db.rpc).toHaveBeenCalledWith("cp08_read_effective_state", { p_workspace_id: "w", p_hub_id: "h", p_channel_ids: ["a", "b"] });
    expect(r.items.map((i) => i.effective)).toEqual([null, null]); // batch RPC error => every row unknown
    expect(r.items[0].stop.hub).toBe(true);
    expect(r.items[1].stop).toEqual({ hub: null, group: null, channel: null });
  });
});

describe("parseEffectiveState (strict, fail-unknown)", () => {
  const item = (o = {}) => ({ channel_id: "a", status: "no_known_blocker", blocker: null, effective_mode: "semi", project_mode: "semi", auto_source: null, quota: { status: "known", remaining: 3, partial: false }, ...o });
  it("maps a valid item and keeps blocked + blocker together", () => {
    const m = parseEffectiveState({ data: { items: [item(), item({ channel_id: "b", status: "blocked", blocker: "stopped_hub" })] }, error: null });
    expect(m.get("a")).toMatchObject({ status: "no_known_blocker", effectiveMode: "semi", quota: { remaining: 3 } });
    expect(m.get("b")).toMatchObject({ status: "blocked", blocker: "stopped_hub" });
  });
  it("error / missing RPC / malformed / unknown-status items yield no entry (=> Không xác định)", () => {
    expect(parseEffectiveState(undefined).size).toBe(0);
    expect(parseEffectiveState({ data: null, error: { code: "42883" } }).size).toBe(0);
    expect(parseEffectiveState({ data: { items: "x" }, error: null }).size).toBe(0);
    const bad = [item({ status: "unknown" }), item({ channel_id: "c", status: "blocked", blocker: null }), item({ channel_id: "d", effective_mode: "running" }), item({ channel_id: "e", quota: { status: "known", remaining: -1, partial: false } }), item({ channel_id: "f", quota: { status: "known", remaining: 1.5, partial: false } })];
    expect(parseEffectiveState({ data: { items: bad }, error: null }).size).toBe(0);
  });
  it("duplicate channel ids keep only the first and quota remaining null stays null (never a number)", () => {
    const m = parseEffectiveState({ data: { items: [item({ quota: { status: "cap_missing", remaining: null, partial: false } }), item({ quota: { status: "known", remaining: 9, partial: false } })] }, error: null });
    expect(m.get("a")?.quota.remaining).toBeNull();
  });
});
