import { beforeEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({
  loadWorkspace: vi.fn(), createChannel: vi.fn(), saveChannelCredential: vi.fn(), setChannelsStatus: vi.fn(), revalidatePath: vi.fn(),
  changeGroupMembers: vi.fn(), runChannelHealthCheck: vi.fn(),
}));
vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: mocks.revalidatePath }));
vi.mock("../../../../_lib/load", () => ({ loadWorkspace: mocks.loadWorkspace }));
vi.mock("@/lib/channels/queries", () => ({
  createChannel: mocks.createChannel, saveChannelCredential: mocks.saveChannelCredential, setChannelsStatus: mocks.setChannelsStatus,
  changeGroupMembers: mocks.changeGroupMembers, runChannelHealthCheck: mocks.runChannelHealthCheck, createGroup: vi.fn(), grantHubMember: vi.fn(),
  renameChannel: vi.fn(), revokeChannelCredential: vi.fn(), revokeHubMember: vi.fn(),
}));

import { bulkChannelsAction, createChannelAction, healthCheckAction, saveCredentialAction } from "./actions";

const WS = "22222222-2222-4222-8222-222222222222";
const HUB = "33333333-3333-4333-8333-333333333333";
const CH = "44444444-4444-4444-8444-444444444444";
const form = (o: Record<string, string>) => { const f = new FormData(); for (const [k, v] of Object.entries(o)) f.set(k, v); return f; };

beforeEach(() => {
  vi.clearAllMocks();
  mocks.loadWorkspace.mockResolvedValue({ workspace: { id: WS, name: "W", role: "member" }, permissions: {} });
  mocks.createChannel.mockResolvedValue({ id: CH });
  mocks.saveChannelCredential.mockResolvedValue({});
  mocks.setChannelsStatus.mockResolvedValue({ count: 2 });
});

describe("channel actions", () => {
  it("validates platform-specific targets before any database call", async () => {
    expect((await createChannelAction(WS, HUB, {}, form({ platform: "telegram", name: "x", targetRef: "@name" }))).error).toBeTruthy();
    expect((await createChannelAction(WS, HUB, {}, form({ platform: "bogus", name: "x", targetRef: "12345" }))).error).toBeTruthy();
    expect(mocks.createChannel).not.toHaveBeenCalled();
    expect((await createChannelAction(WS, HUB, {}, form({ platform: "telegram", name: "x", targetRef: "-1001234567" }))).ok).toBe(true);
    expect(mocks.createChannel).toHaveBeenCalledWith(WS, HUB, { platform: "telegram", name: "x", targetRef: "-1001234567" });
  });
  it("relies on the database for the HUB grant: a denial is returned generically", async () => {
    mocks.createChannel.mockResolvedValue({ error: "forbidden" });
    const r = await createChannelAction(WS, HUB, {}, form({ platform: "discord", name: "x", targetRef: "123456789" }));
    expect(r.error).toMatch(/không có quyền/);
    expect(r.ok).toBeUndefined();
  });
  it("never echoes the token and rejects malformed ones", async () => {
    const secret = "123456:ABC-very-secret";
    const r = await saveCredentialAction(WS, HUB, CH, {}, form({ token: secret }));
    expect(JSON.stringify(r)).not.toContain("very-secret");
    expect(mocks.saveChannelCredential).toHaveBeenCalledWith(WS, HUB, CH, secret);
    expect((await saveCredentialAction(WS, HUB, CH, {}, form({ token: "has space inside" }))).error).toBeTruthy();
    mocks.saveChannelCredential.mockResolvedValue({ error: "key_missing" });
    const missing = await saveCredentialAction(WS, HUB, CH, {}, form({ token: secret }));
    expect(missing.error).toMatch(/khóa mã hóa/);
    expect(JSON.stringify(missing)).not.toContain("very-secret");
  });
  it("bounds bulk operations to 100 distinct valid ids", async () => {
    const ids = Array.from({ length: 101 }, (_, i) => `00000000-0000-4000-8000-${String(i).padStart(12, "0")}`);
    expect((await bulkChannelsAction(WS, HUB, ids, "archived")).error).toMatch(/100/);
    expect((await bulkChannelsAction(WS, HUB, [], "archived")).error).toBeTruthy();
    expect((await bulkChannelsAction(WS, HUB, ["nope"], "archived")).error).toBeTruthy();
    expect(mocks.setChannelsStatus).not.toHaveBeenCalled();
    expect((await bulkChannelsAction(WS, HUB, ids.slice(0, 100), "archived")).ok).toBe(true);
  });
  it("rejects malformed ids and propagates 404 for foreign workspaces", async () => {
    expect((await healthCheckAction(WS, HUB, "bad")).error).toBeTruthy();
    expect((await createChannelAction(WS, "bad-hub", {}, form({ platform: "telegram", name: "x", targetRef: "-1001234567" }))).error).toBeTruthy();
    mocks.loadWorkspace.mockRejectedValue(new Error("NEXT_NOT_FOUND"));
    await expect(bulkChannelsAction(WS, HUB, [CH], "archived")).rejects.toThrow("NEXT_NOT_FOUND");
  });
  it("health-check shows a plain safe message and no platform text", async () => {
    mocks.runChannelHealthCheck.mockResolvedValue({ result: { health: "failing", code: "unauthorized", identity: "failed", target: "failed", publishPermission: "unverified" } });
    const r = await healthCheckAction(WS, HUB, CH);
    expect(r.message).toBe("Token không được chấp nhận.");
  });
});
