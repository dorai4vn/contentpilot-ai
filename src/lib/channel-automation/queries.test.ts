import { beforeEach, describe, expect, it, vi } from "vitest";

const db = vi.hoisted(() => ({ tables: {} as Record<string, { data: unknown; error: unknown }>, rpc: vi.fn() }));
vi.mock("server-only", () => ({}));
vi.mock("@/lib/channels/queries", () => ({ getHubRole: vi.fn() }));
vi.mock("@/lib/supabase/server", () => ({
  createClient: async () => ({
    from: (t: string) => {
      const res = db.tables[t] ?? { data: [], error: null };
      const q: Record<string, unknown> = {};
      for (const m of ["select", "eq", "in", "order", "range", "maybeSingle"]) q[m] = () => q;
      q.then = (ok: (v: unknown) => unknown) => Promise.resolve(res).then(ok);
      return q;
    },
    rpc: db.rpc,
  }),
}));

import { listAutomationRows, parseEffectiveStop } from "./queries";

const ch = (id: string) => ({ id, name: id, platform: "telegram", status: "active", enabled: true, credential_status: "active" });
beforeEach(() => { db.tables = {}; db.rpc.mockReset(); });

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
    expect(parseEffectiveStop({ data: { code: "stop_state_missing", hub: false, group: false, channel: null }, error: null })).toEqual({ hub: false, group: false, channel: null });
    expect(parseEffectiveStop({ data: { code: "stop_state_missing", hub: false, group: false, channel: false }, error: null }).group).toBeNull();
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
