import { beforeEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({
  loadWorkspace: vi.fn(), createChannel: vi.fn(), saveChannelCredential: vi.fn(), setChannelsStatus: vi.fn(), revalidatePath: vi.fn(),
  changeGroupMembers: vi.fn(), runChannelHealthCheck: vi.fn(), setChannelEnabled: vi.fn(), setFanoutCap: vi.fn(), setFacebookAppReview: vi.fn(),
}));
vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: mocks.revalidatePath }));
vi.mock("../../../../_lib/load", () => ({ loadWorkspace: mocks.loadWorkspace }));
vi.mock("@/lib/channels/queries", () => ({
  createChannel: mocks.createChannel, saveChannelCredential: mocks.saveChannelCredential, setChannelsStatus: mocks.setChannelsStatus,
  changeGroupMembers: mocks.changeGroupMembers, runChannelHealthCheck: mocks.runChannelHealthCheck, createGroup: vi.fn(), grantHubMember: vi.fn(),
  renameChannel: vi.fn(), revokeChannelCredential: vi.fn(), revokeHubMember: vi.fn(),
  setChannelEnabled: mocks.setChannelEnabled, setFanoutCap: mocks.setFanoutCap, setFacebookAppReview: mocks.setFacebookAppReview,
}));

import { bulkChannelsAction, channelEnabledAction, createChannelAction, facebookReviewAction, fanoutCapAction, healthCheckAction, saveCredentialAction } from "./actions";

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

describe("multi-channel send switch and cap (P4)", () => {
  it("passes the switch to the database and maps every refusal code to a clear message", async () => {
    mocks.setChannelEnabled.mockResolvedValue({});
    expect(await channelEnabledAction(WS, HUB, CH, true)).toMatchObject({ ok: true, message: "Đã bật gửi cho kênh." });
    expect(mocks.setChannelEnabled).toHaveBeenCalledWith(WS, CH, true);
    for (const code of ["channel_ineligible", "channel_failing", "route_not_dynamic", "fanout_cap_reached", "facebook_app_review_pending"]) {
      mocks.setChannelEnabled.mockResolvedValue({ code });
      const r = await channelEnabledAction(WS, HUB, CH, true);
      expect(r.ok).toBeUndefined();
      expect(r.error).toBeTruthy();
    }
    mocks.setChannelEnabled.mockResolvedValue({ error: "forbidden" });
    expect((await channelEnabledAction(WS, HUB, CH, false)).error).toContain("không có quyền");
  });
  it("rejects a bad channel id before any database call", async () => {
    expect((await channelEnabledAction(WS, HUB, "not-a-uuid", true)).error).toBeTruthy();
    expect(mocks.setChannelEnabled).not.toHaveBeenCalled();
  });
  it("validates the cap (1..1000, integer) before the database and reports the previous value", async () => {
    for (const cap of ["0", "1001", "2.5", "abc", ""]) expect((await fanoutCapAction(WS, HUB, {}, form({ cap }))).error).toBeTruthy();
    expect(mocks.setFanoutCap).not.toHaveBeenCalled();
    mocks.setFanoutCap.mockResolvedValue({ previous: 50 });
    expect(await fanoutCapAction(WS, HUB, {}, form({ cap: "120" }))).toMatchObject({ ok: true, message: "Đã đổi giới hạn từ 50 thành 120 kênh bật mỗi HUB." });
    expect(mocks.setFanoutCap).toHaveBeenCalledWith(WS, 120);
  });
});

describe("Facebook App Review flag (P4c)", () => {
  it("approves and revokes through the Owner RPC, explains a refused revoke, rejects a non-boolean", async () => {
    mocks.setFacebookAppReview.mockResolvedValue({});
    expect(await facebookReviewAction(WS, HUB, true)).toMatchObject({ ok: true });
    expect(mocks.setFacebookAppReview).toHaveBeenCalledWith(WS, true);
    mocks.setFacebookAppReview.mockResolvedValue({ code: "facebook_channels_enabled" });
    expect((await facebookReviewAction(WS, HUB, false)).error).toContain("Tắt các kênh đó trước");
    mocks.setFacebookAppReview.mockResolvedValue({ error: "forbidden" }); // non-Owner: the RPC answers 42501
    expect((await facebookReviewAction(WS, HUB, true)).error).toContain("không có quyền");
    mocks.setFacebookAppReview.mockClear();
    expect((await facebookReviewAction(WS, HUB, "yes" as unknown as boolean)).error).toBeTruthy();
    expect(mocks.setFacebookAppReview).not.toHaveBeenCalled();
  });
});
