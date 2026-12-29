import { beforeEach, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({ loadWorkspace: vi.fn(), rpc: vi.fn(), target: vi.fn() }));
vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn() }));
vi.mock("next/navigation", () => ({ redirect: (to: string) => { throw new Error(`REDIRECT:${to}`); } }));
vi.mock("@/app/w/_lib/load", () => ({ loadWorkspace: mocks.loadWorkspace }));
vi.mock("@/lib/sports-news/control-target", () => ({ sportsControlTarget: mocks.target, resolveRoutedTarget: vi.fn() }));
vi.mock("@/lib/supabase/server", () => ({ createClient: async () => ({ rpc: mocks.rpc }) }));

import { setDeliveryRoute } from "./[workspaceId]/automation/actions";

const WS = "11111111-1111-4111-8111-111111111111";
const CH = "22222222-2222-4222-8222-222222222222";
const form = (fields: Record<string, string>) => { const f = new FormData(); f.set("workspaceId", WS); for (const [k, v] of Object.entries(fields)) f.set(k, v); return f; };
const run = async (fields: Record<string, string>) => setDeliveryRoute(form(fields)).then(() => "ok", (e: Error) => e.message);

beforeEach(() => {
  mocks.rpc.mockReset().mockResolvedValue({ error: null });
  mocks.target.mockReturnValue({ workspaceId: WS, projectId: "p1" });
  mocks.loadWorkspace.mockResolvedValue({ workspace: { id: WS, role: "owner" } });
});

it("explicit legacy click with the selector still holding a channel rolls back with channel null", async () => {
  expect(await run({ route: "legacy", channelId: CH })).toBe(`REDIRECT:/w/${WS}/automation?status=route-legacy`);
  expect(mocks.rpc).toHaveBeenCalledWith("set_sports_delivery_route", { p_workspace_id: WS, p_project_id: "p1", p_route: "legacy", p_channel_id: null });
});

it("legacy without a channel works; dynamic never carries a channel (P3d: every enabled channel is equal)", async () => {
  expect(await run({ route: "legacy", channelId: "" })).toContain("status=route-legacy");
  expect(await run({ route: "dynamic" })).toContain("status=route-dynamic");
  expect(mocks.rpc).toHaveBeenLastCalledWith("set_sports_delivery_route", { p_workspace_id: WS, p_project_id: "p1", p_route: "dynamic", p_channel_id: null });
  expect(await run({ route: "dynamic", channelId: CH })).toContain("status=route-dynamic"); // a stray field is ignored
  expect(mocks.rpc).toHaveBeenLastCalledWith("set_sports_delivery_route", { p_workspace_id: WS, p_project_id: "p1", p_route: "dynamic", p_channel_id: null });
});

it("rejects unknown routes before the RPC", async () => {
  expect(await run({ route: "other", channelId: CH })).toContain("error=route");
  expect(await run({})).toContain("error=route");
  expect(mocks.rpc).not.toHaveBeenCalled();
});

it("denies non-Owner roles before the RPC and maps database refusals without fallback", async () => {
  for (const role of ["admin", "member"]) {
    mocks.loadWorkspace.mockResolvedValue({ workspace: { id: WS, role } });
    expect(await run({ route: "legacy" })).toContain("error=forbidden");
  }
  expect(mocks.rpc).not.toHaveBeenCalled();
  mocks.loadWorkspace.mockResolvedValue({ workspace: { id: WS, role: "owner" } });
  mocks.rpc.mockResolvedValue({ error: { code: "CP409" } });
  expect(await run({ route: "legacy", channelId: CH })).toContain("error=route-blocked");
});
