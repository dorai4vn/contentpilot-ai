import { beforeEach, describe, expect, it, vi } from "vitest";

const db = vi.hoisted(() => ({ tables: {} as Record<string, { data: unknown; error: unknown }>, rpc: vi.fn() }));
vi.mock("server-only", () => ({}));
vi.mock("@/lib/channels/queries", () => ({ getHubRole: vi.fn() }));
vi.mock("@/lib/supabase/server", () => ({
  createClient: async () => ({
    from: (t: string) => {
      const res = db.tables[t] ?? { data: [], error: null };
      const q: Record<string, unknown> = {};
      for (const m of ["select", "eq", "in", "ilike", "order", "range", "maybeSingle"]) q[m] = () => q;
      q.then = (ok: (v: unknown) => unknown) => Promise.resolve(res).then(ok);
      return q;
    },
    rpc: db.rpc,
  }),
}));

import { bulkLower, listAutomationRows, parseEffectiveStop } from "./queries";

const ch = (id: string) => ({ id, name: id, platform: "telegram", status: "active", enabled: true, credential_status: "active" });
beforeEach(() => { db.tables = {}; db.rpc.mockReset(); });

describe("filters (search/platform/mode)", () => {
  it("a mode filter with no matching configuration rows yields an empty page (no leak of other channels)", async () => {
    db.tables.cp08_channel_automation = { data: [], error: null };
    db.tables.social_channels = { data: [ch("a")], error: null };
    expect((await listAutomationRows("w", "h", 1, { mode: "auto" })).items).toEqual([]);
  });
  it("a read error while resolving the mode filter fails closed (throws, not 'all channels')", async () => {
    db.tables.cp08_channel_automation = { data: null, error: { code: "XX000" } };
    await expect(listAutomationRows("w", "h", 1, { mode: "semi" })).rejects.toThrow();
  });
  it("search/platform/status filters run without changing the page contract", async () => {
    db.tables.social_channels = { data: [ch("a")], error: null };
    db.tables.cp08_channel_automation = { data: [], error: null };
    const r = await listAutomationRows("w", "h", 1, { q: "a", platform: "telegram", status: "active" });
    expect(r.items.map((i) => i.id)).toEqual(["a"]);
    expect(r.hasMore).toBe(false);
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

describe("bulkLower (page-bound, reconciled)", () => {
  const sel = (...ids: string[]) => ids.map((channelId, i) => ({ channelId, expectedVersion: i + 1 }));
  beforeEach(() => { db.tables.social_channels = { data: [{ id: "a" }, { id: "b" }], error: null }; db.tables.cp08_channel_automation = { data: [], error: null }; });

  it("skips out-of-page ids without sending them and sends the displayed version", async () => {
    db.rpc.mockResolvedValue({ data: { items: [{ channel_id: "a", result: "updated" }] }, error: null });
    const out = await bulkLower("w", "h", 2, sel("a", "zz"), "semi");
    expect(out).toEqual([{ channelId: "a", result: "updated" }, { channelId: "zz", result: "skipped" }]);
    const items = db.rpc.mock.calls[0][1].p_items;
    expect(items).toHaveLength(1);
    expect(items[0]).toMatchObject({ channel_id: "a", expected_version: 1 });
  });
  it("no on-page id => no RPC and never a false 0/0 success", async () => {
    const out = await bulkLower("w", "h", 1, sel("zz"), "off");
    expect(db.rpc).not.toHaveBeenCalled();
    expect(out).toEqual([{ channelId: "zz", result: "skipped" }]);
  });
  it("missing, unexpected, duplicate and reordered RPC items fail closed, one outcome per id in input order", async () => {
    db.rpc.mockResolvedValue({ data: { items: [{ channel_id: "b", result: "updated" }, { channel_id: "x", result: "updated" }, { channel_id: "a", result: "updated" }, { channel_id: "a", result: "updated" }] }, error: null });
    expect(await bulkLower("w", "h", 1, sel("a", "b"), "semi")).toEqual([{ channelId: "a", result: "refused" }, { channelId: "b", result: "updated" }]);
    db.rpc.mockResolvedValue({ data: { items: [] }, error: null });
    expect(await bulkLower("w", "h", 1, sel("a", "b"), "semi")).toEqual([{ channelId: "a", result: "refused" }, { channelId: "b", result: "refused" }]);
    db.rpc.mockResolvedValue({ data: { items: "nope" }, error: null });
    expect((await bulkLower("w", "h", 1, sel("a"), "semi"))?.[0].result).toBe("refused");
  });
  it("keeps a per-item conflict and treats an RPC error as a generic failure", async () => {
    db.rpc.mockResolvedValue({ data: { items: [{ channel_id: "a", result: "conflict" }, { channel_id: "b", result: "boom" }] }, error: null });
    expect(await bulkLower("w", "h", 1, sel("a", "b"), "semi")).toEqual([{ channelId: "a", result: "conflict" }, { channelId: "b", result: "refused" }]);
    db.rpc.mockResolvedValue({ data: null, error: { code: "XX000", message: "secret" } });
    expect(await bulkLower("w", "h", 1, sel("a"), "semi")).toBeNull();
  });
});

describe("listAutomationRows", () => {
  it("empty HUB page still returns the HUB stop row (control stays visible) and calls no per-channel RPC", async () => {
    db.tables.social_channels = { data: [], error: null };
    db.tables.cp08_stops = { data: [{ scope_kind: "hub", scope_id: "h", active: true, version: 3, reason_code: "incident", set_at: "2026-01-01T00:00:00Z" }], error: null };
    const r = await listAutomationRows("w", "h", 1);
    expect(r.items).toEqual([]);
    expect(r.hubStop).toMatchObject({ active: true, version: 3 });
    expect(db.rpc).not.toHaveBeenCalled();
  });
  it("uses cp08_effective_stop per visible channel; an RPC error stays unknown", async () => {
    db.tables.social_channels = { data: [ch("a"), ch("b")], error: null };
    db.rpc.mockImplementation(async (_fn: string, args: { p_channel_id: string }) =>
      args.p_channel_id === "a" ? { data: { code: "stopped_hub", hub: true, group: false, channel: false }, error: null } : { data: null, error: { code: "XX000" } });
    const r = await listAutomationRows("w", "h", 1);
    expect(db.rpc).toHaveBeenCalledTimes(2);
    expect(db.rpc).toHaveBeenCalledWith("cp08_effective_stop", { p_channel_id: "a" });
    expect(r.items[0].stop.hub).toBe(true);
    expect(r.items[1].stop).toEqual({ hub: null, group: null, channel: null });
  });
});
