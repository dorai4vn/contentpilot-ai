import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
const WS = "22222222-2222-4222-8222-222222222222";
const PROJECT = "33333333-3333-4333-8333-333333333333";
const HUB = "44444444-4444-4444-8444-444444444444";
const CH = "55555555-5555-4555-8555-555555555555";
const DEST = "66666666-6666-4666-8666-666666666666";
const LEGACY = "88888888-8888-4888-8888-888888888888";
const KEY = Buffer.alloc(32, 7).toString("base64");

const mocks = vi.hoisted(() => ({
  rpc: vi.fn(), publish: vi.fn(), window: vi.fn(),
  route: { data: null as unknown, error: null as unknown }, cred: { data: null as unknown, error: null as unknown },
  mode: "semi", verdict: "ok", fanout: [] as unknown[],
}));
vi.mock("@supabase/supabase-js", () => ({
  createClient: () => ({
    auth: { signInWithPassword: async () => ({ error: null }) },
    rpc: async (name: string, args: unknown) => {
      if (name === "get_sports_delivery_route") return mocks.route;
      if (name === "read_route_channel_credential") return mocks.cred;
      if (name === "read_fanout_channel_credentials") return { data: mocks.fanout, error: null }; // single-channel HUB by default
      if (name === "get_sports_automation_mode") return { data: [{ mode: mocks.mode, daily_quota: 5 }], error: null };
      if (name === "revalidate_route_send") return { data: mocks.verdict, error: null };
      return mocks.rpc(name, args);
    },
    from: () => {
      const chain: Record<string, unknown> = {};
      for (const m of ["select", "eq", "is"]) chain[m] = () => chain;
      chain.maybeSingle = async () => ({ data: null, error: null });
      return chain;
    },
  }),
}));
vi.mock("@/lib/env", () => ({ getSupabaseEnv: () => ({ url: "http://127.0.0.1:54321", key: "k" }) }));
vi.mock("@/lib/publishing/registry", () => ({ getPublisher: () => ({ render: (s: unknown) => s, publish: mocks.publish }) }));
vi.mock("./photo-snapshot", () => ({ readSportsPhoto: async () => null, readSportsPhotoWithDigest: async () => null }));
vi.mock("./auto-delivery", () => ({ getTemporaryAutoWindow: mocks.window, sendTemporarySportsPost: vi.fn() }));
vi.mock("./review-notices", () => ({ readReviewNoticeConfig: () => ({ botToken: "review-bot-token", chatId: "1" }), sendReviewNotices: vi.fn() }));

import { encryptCredential } from "@/lib/channels/crypto";
import { readSportsNewsConfig, runSportsDelivery } from "./delivery-worker";

const row = { id: "d1", destination_id: DEST, kind: "telegram", target_ref: "-1003000000001", idempotency_key: "k1", post_id: "p1", post_version: 1, title: "T", body: "B" };
function credential() {
  const { ciphertext, keyId } = encryptCredential("CHANNEL-TOKEN", { workspaceId: WS, hubId: HUB, channelId: CH, version: 2 }, { CHANNEL_CREDENTIAL_KEY: KEY });
  return { data: [{ route_version: 3, channel_id: CH, hub_id: HUB, destination_id: DEST, target_ref: "-1003000000001", credential_version: 2, key_id: keyId, ciphertext }], error: null };
}
const names = () => mocks.rpc.mock.calls.map(([n]) => n);

beforeEach(() => {
  vi.clearAllMocks();
  Object.assign(process.env, {
    SPORTS_NEWS_WORKSPACE_ID: WS, SPORTS_NEWS_PROJECT_ID: PROJECT, SPORTS_NEWS_WORKER_EMAIL: "w@example.com",
    SPORTS_NEWS_WORKER_PASSWORD: "pw", SPORTS_NEWS_TELEGRAM_DESTINATION_ID: LEGACY, CHANNEL_CREDENTIAL_KEY: KEY,
  });
  mocks.mode = "semi"; mocks.verdict = "ok";
  mocks.route = { data: [{ route: "dynamic", channel_id: CH, version: 3 }], error: null };
  mocks.cred = credential();
  mocks.fanout = [{ ...(mocks.cred.data as object[])[0], platform: "telegram" }]; // the DB page lists every usable channel
  mocks.window.mockResolvedValue(null);
  mocks.publish.mockResolvedValue({ ok: true, externalId: "x1" });
  mocks.rpc.mockImplementation(async (name: string) => {
    if (name === "claim_social_deliveries") return { data: [row], error: null };
    if (name === "finish_social_delivery") return { data: true, error: null };
    return { data: 0, error: null };
  });
});

describe("runSportsDelivery on the dynamic route (CP04.1, delivery-only entrypoint)", () => {
  it("claims ONLY the channel destination (never the legacy one) and sends with the channel token", async () => {
    const report = await runSportsDelivery(readSportsNewsConfig());
    expect(report).toMatchObject({ claimed: 1, delivered: 1 });
    const claim = mocks.rpc.mock.calls.find(([n]) => n === "claim_social_deliveries")![1] as { p_destinations: string[] };
    expect(claim.p_destinations).toEqual([DEST]);
    const [, opts] = mocks.publish.mock.calls[0];
    expect(opts.targetRef).toBe("-1003000000001");
    expect(JSON.stringify(opts.credentials)).not.toContain("review-bot-token");
  });
  it("an unavailable credential aborts the run before any claim or external call: no fallback to legacy/bot token", async () => {
    mocks.cred = { data: [], error: null }; mocks.fanout = []; // no usable channel at all
    await expect(runSportsDelivery(readSportsNewsConfig())).rejects.toThrow("sports_route_credential_unavailable");
    expect(names()).not.toContain("claim_social_deliveries");
    expect(mocks.publish).not.toHaveBeenCalled();
  });
  it("an unreadable route aborts the run (does not assume legacy)", async () => {
    mocks.route = { data: null, error: { message: "x" } };
    await expect(runSportsDelivery(readSportsNewsConfig())).rejects.toThrow("sports_route_read_failed");
    expect(names()).not.toContain("claim_social_deliveries");
  });
  it("emergency stop (Off) returns before any route/credential read, claim or send", async () => {
    mocks.mode = "off";
    expect(await runSportsDelivery(readSportsNewsConfig())).toMatchObject({ skipped: "automation_off", claimed: 0 });
    expect(names()).not.toContain("claim_social_deliveries");
    expect(mocks.publish).not.toHaveBeenCalled();
  });
  it("stop or rotation after the claim (revalidation refuses) => no send, no duplicate, failure recorded with a safe code", async () => {
    for (const verdict of ["automation_off", "credential_changed", "route_changed"]) {
      mocks.publish.mockClear(); mocks.rpc.mockClear(); mocks.verdict = verdict;
      expect(await runSportsDelivery(readSportsNewsConfig())).toMatchObject({ claimed: 1, delivered: 0, deliveryFailures: 1 });
      expect(mocks.publish).not.toHaveBeenCalled();
      expect(mocks.rpc.mock.calls.filter(([n]) => n === "finish_social_delivery").map(([, a]) => (a as { p_error_code: string }).p_error_code)).toEqual([verdict]);
    }
  });
  it("an active Auto window owns the channel destination: approved dispatch leaves it alone (no claim of it)", async () => {
    mocks.window.mockResolvedValue({ id: "lease" });
    mocks.rpc.mockImplementation(async (name: string) => name === "claim_social_deliveries" ? { data: [], error: null } : { data: 0, error: null });
    const report = await runSportsDelivery(readSportsNewsConfig());
    expect(report).toMatchObject({ autoPublishActive: true, delivered: 0 });
    expect(mocks.rpc.mock.calls.some(([n]) => n === "claim_social_deliveries")).toBe(false);
    expect(mocks.publish).not.toHaveBeenCalled();
  });
  it("multi-channel P3c: a fan-out destination with its own Auto window is left to the auto path; the others stay on approved dispatch", async () => {
    const CH2 = "77777777-7777-4777-8777-777777777777";
    const DEST2 = "12121212-1212-4121-8121-121212121212";
    const { ciphertext, keyId } = encryptCredential("DISCORD-TOKEN", { workspaceId: WS, hubId: HUB, channelId: CH2, version: 1 }, { CHANNEL_CREDENTIAL_KEY: KEY });
    mocks.fanout = [...mocks.fanout, { route_version: 3, channel_id: CH2, hub_id: HUB, destination_id: DEST2, platform: "discord", target_ref: "40000000001", credential_version: 1, key_id: keyId, ciphertext }];
    mocks.window.mockImplementation(async (_c: unknown, t: { destinationId: string }) => t.destinationId === DEST2 ? { id: "w2", ends_at: null, persistent: true } : null);
    const report = await runSportsDelivery(readSportsNewsConfig());
    expect(report).toMatchObject({ autoPublishActive: true });
    expect(mocks.window.mock.calls.map(([, t]) => t.destinationId)).toEqual([DEST, DEST2]);
    const claim = mocks.rpc.mock.calls.find(([n]) => n === "claim_social_deliveries")![1] as { p_destinations: string[] };
    expect(claim.p_destinations).toEqual([DEST]);
  });
  it("unknown outcome from the provider is stored as a failure code once, never resent in the same run", async () => {
    mocks.publish.mockResolvedValue({ ok: false, code: "unknown_outcome" });
    expect(await runSportsDelivery(readSportsNewsConfig())).toMatchObject({ claimed: 1, delivered: 0, deliveryFailures: 1 });
    expect(mocks.publish).toHaveBeenCalledTimes(1);
  });
  it("legacy route (default) is unchanged: legacy destination, no credential read", async () => {
    mocks.route = { data: [{ route: "legacy", channel_id: null, version: 0 }], error: null };
    process.env.SPORTS_NEWS_SOCIAL_TOKENS = JSON.stringify({ [LEGACY]: "legacy-token" });
    await runSportsDelivery(readSportsNewsConfig());
    delete process.env.SPORTS_NEWS_SOCIAL_TOKENS;
    const claim = mocks.rpc.mock.calls.find(([n]) => n === "claim_social_deliveries")![1] as { p_destinations: string[] };
    expect(claim.p_destinations).toEqual([LEGACY]);
  });
});
