import { beforeEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({
  loadWorkspace: vi.fn(), createChannel: vi.fn(), saveChannelCredential: vi.fn(), setChannelsStatus: vi.fn(), revalidatePath: vi.fn(),
  changeGroupMembers: vi.fn(), runChannelHealthCheck: vi.fn(), setChannelEnabled: vi.fn(), setFanoutCap: vi.fn(), setFacebookAppReview: vi.fn(),
  readFacebookConnectSession: vi.fn(), consumeFacebookConnectSession: vi.fn(), facebookChannelsByPage: vi.fn(), recordFacebookPublishVerified: vi.fn(), decryptCredential: vi.fn(),
}));
vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: mocks.revalidatePath }));
vi.mock("../../../../_lib/load", () => ({ loadWorkspace: mocks.loadWorkspace }));
vi.mock("@/lib/channels/queries", () => ({
  createChannel: mocks.createChannel, saveChannelCredential: mocks.saveChannelCredential, setChannelsStatus: mocks.setChannelsStatus,
  changeGroupMembers: mocks.changeGroupMembers, runChannelHealthCheck: mocks.runChannelHealthCheck, createGroup: vi.fn(), grantHubMember: vi.fn(),
  renameChannel: vi.fn(), revokeChannelCredential: vi.fn(), revokeHubMember: vi.fn(),
  setChannelEnabled: mocks.setChannelEnabled, setFanoutCap: mocks.setFanoutCap, setFacebookAppReview: mocks.setFacebookAppReview,
  readFacebookConnectSession: mocks.readFacebookConnectSession, consumeFacebookConnectSession: mocks.consumeFacebookConnectSession,
  facebookChannelsByPage: mocks.facebookChannelsByPage, recordFacebookPublishVerified: mocks.recordFacebookPublishVerified,
}));
vi.mock("@/lib/channels/crypto", () => ({ decryptCredential: mocks.decryptCredential, CredentialKeyError: class extends Error {} }));

import { addFacebookPagesAction, bulkChannelsAction, channelEnabledAction, createChannelAction, facebookReviewAction, fanoutCapAction, healthCheckAction, saveCredentialAction } from "./actions";

const WS = "22222222-2222-4222-8222-222222222222";
const HUB = "33333333-3333-4333-8333-333333333333";
const CH = "44444444-4444-4444-8444-444444444444";
const USER = "55555555-5555-4555-8555-555555555555";
const SID = "66666666-6666-4666-8666-666666666666";
const form = (o: Record<string, string>) => { const f = new FormData(); for (const [k, v] of Object.entries(o)) f.set(k, v); return f; };

beforeEach(() => {
  vi.clearAllMocks();
  mocks.loadWorkspace.mockResolvedValue({ user: { id: USER }, workspace: { id: WS, name: "W", role: "member" }, permissions: {} });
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

describe("Facebook Connect (FB2)", () => {
  const pages = [
    { page_id: "50000000001", name: "Page A", eligible: true, reason: null },
    { page_id: "50000000002", name: "Page B", eligible: true, reason: null },
    { page_id: "50000000003", name: "Page C", eligible: false, reason: "scope_missing" },
  ];
  const picked = (...ids: string[]) => { const f = new FormData(); for (const id of ids) f.append("pageId", id); return f; };
  beforeEach(() => {
    mocks.readFacebookConnectSession.mockResolvedValue({ pages, ciphertext: "sealed", expiresAt: "2026-12-28T00:30:00Z" });
    mocks.decryptCredential.mockReturnValue(JSON.stringify({ "50000000001": "EAAtokenA", "50000000002": "EAAtokenB" }));
    mocks.facebookChannelsByPage.mockResolvedValue(new Map([["50000000002", { id: CH, status: "active" }]]));
    mocks.saveChannelCredential.mockResolvedValue({ version: 2 });
    mocks.recordFacebookPublishVerified.mockResolvedValue({});
  });
  it("refuses a hand-typed Facebook Page in the manual form", async () => {
    const r = await createChannelAction(WS, HUB, {}, form({ platform: "facebook", name: "x", targetRef: "50000000001" }));
    expect(r.error).toMatch(/Kết nối Facebook/);
    expect(mocks.createChannel).not.toHaveBeenCalled();
  });
  it("adds a new Page, refreshes an existing one, skips an ineligible one, then consumes the session", async () => {
    const r = await addFacebookPagesAction(WS, HUB, SID, {}, picked("50000000001", "50000000002", "50000000003"));
    expect(r.message).toBe("Đã thêm 1 kênh mới (đang tắt gửi), cập nhật token 1 kênh, bỏ qua 1 Page (có thể thử lại).");
    expect(mocks.decryptCredential).toHaveBeenCalledWith("sealed", { purpose: "fbconnect", workspaceId: WS, hubId: HUB, userId: USER });
    expect(mocks.createChannel).toHaveBeenCalledTimes(1);
    expect(mocks.createChannel).toHaveBeenCalledWith(WS, HUB, { platform: "facebook", name: "Page A", targetRef: "50000000001" });
    expect(mocks.saveChannelCredential.mock.calls).toEqual([[WS, HUB, CH, "EAAtokenA"], [WS, HUB, CH, "EAAtokenB"]]);
    expect(mocks.recordFacebookPublishVerified).toHaveBeenCalledWith(WS, HUB, CH, 2);
    expect(mocks.consumeFacebookConnectSession).not.toHaveBeenCalled(); // one Page skipped: session kept for a retry
    vi.clearAllMocks();
    mocks.createChannel.mockResolvedValue({ id: CH }); mocks.saveChannelCredential.mockResolvedValue({ version: 2 }); mocks.recordFacebookPublishVerified.mockResolvedValue({});
    mocks.loadWorkspace.mockResolvedValue({ user: { id: USER }, workspace: { id: WS, name: "W", role: "member" }, permissions: {} });
    await addFacebookPagesAction(WS, HUB, SID, {}, picked("50000000001", "50000000002"));
    expect(mocks.consumeFacebookConnectSession).toHaveBeenCalledWith(WS, HUB, SID);
  });
  it("validates input and the session before touching any channel", async () => {
    expect((await addFacebookPagesAction(WS, HUB, "not-a-uuid", {}, picked("50000000001"))).error).toBeTruthy();
    expect((await addFacebookPagesAction(WS, HUB, SID, {}, picked())).error).toMatch(/Chưa chọn/);
    expect((await addFacebookPagesAction(WS, HUB, SID, {}, picked("50000000001", "50000000001"))).error).toMatch(/trùng/);
    expect((await addFacebookPagesAction(WS, HUB, SID, {}, picked("abc"))).error).toBeTruthy();
    mocks.readFacebookConnectSession.mockResolvedValue(null);
    expect((await addFacebookPagesAction(WS, HUB, SID, {}, picked("50000000001"))).error).toMatch(/hết hạn/);
    expect(mocks.createChannel).not.toHaveBeenCalled();
    expect(mocks.saveChannelCredential).not.toHaveBeenCalled();
  });
  it("never uses a Page that is not in the caller's session or is archived in the HUB", async () => {
    mocks.facebookChannelsByPage.mockResolvedValue(new Map([["50000000001", { id: CH, status: "archived" }]]));
    const r = await addFacebookPagesAction(WS, HUB, SID, {}, picked("50000000001", "59999999999"));
    expect(r.message).toMatch(/bỏ qua 2 Page/);
    expect(mocks.saveChannelCredential).not.toHaveBeenCalled();
  });
  it("returns a generic error when the session cannot be decrypted", async () => {
    mocks.decryptCredential.mockImplementation(() => { throw new Error("x"); });
    expect((await addFacebookPagesAction(WS, HUB, SID, {}, picked("50000000001"))).error).toMatch(/Không thể hoàn tất/);
    expect(mocks.consumeFacebookConnectSession).not.toHaveBeenCalled();
  });
});
