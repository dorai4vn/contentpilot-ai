import { beforeEach, describe, expect, it, vi } from "vitest";

/**
 * CP04.1 entrypoint regression: the REAL runSportsNews (scan), the REAL sendApproved / sendTemporarySportsPost and the REAL
 * dispatchApprovedDeliveries run against a mocked database/provider on the dynamic (Social Channel) route. Only the network edges
 * (Supabase client, publisher, RSS, AI) are doubled.
 */
vi.mock("server-only", () => ({}));
const WS = "22222222-2222-4222-8222-222222222222";
const PROJECT = "33333333-3333-4333-8333-333333333333";
const HUB = "44444444-4444-4444-8444-444444444444";
const CH = "55555555-5555-4555-8555-555555555555";
const DEST = "66666666-6666-4666-8666-666666666666";
const LEGACY = "88888888-8888-4888-8888-888888888888";
const KEY = Buffer.alloc(32, 7).toString("base64");

const db = vi.hoisted(() => ({
  rpc: vi.fn(), publish: vi.fn(), collect: vi.fn(), window: null as unknown, notices: vi.fn(),
  route: { data: null as unknown, error: null as unknown }, cred: { data: null as unknown, error: null as unknown },
  mode: "semi", verdict: "ok", due: true, photoOk: true, fanout: [] as unknown[], kinds: [] as string[],
}));

vi.mock("@supabase/supabase-js", () => ({
  createClient: () => ({
    auth: { signInWithPassword: async () => ({ error: null }) },
    rpc: async (name: string, args: unknown) => {
      if (name === "get_sports_delivery_route") return db.route;
      if (name === "read_route_channel_credential") return db.cred;
      if (name === "read_fanout_channel_credentials") return { data: db.fanout, error: null }; // single-channel HUB by default
      if (name === "get_sports_automation_mode") return { data: [{ mode: db.mode, daily_quota: 5 }], error: null };
      if (name === "revalidate_route_send") return { data: db.verdict, error: null };
      return db.rpc(name, args);
    },
    from: () => {
      const chain: Record<string, unknown> = {};
      for (const m of ["select", "eq", "is", "gte", "order", "limit", "in", "not"]) chain[m] = () => chain;
      chain.maybeSingle = async () => ({ data: null, error: null });
      chain.then = (resolve: (v: unknown) => unknown) => resolve({ data: [], error: null });
      return chain;
    },
  }),
}));
vi.mock("@/lib/env", () => ({ getSupabaseEnv: () => ({ url: "http://127.0.0.1:54321", key: "k" }) }));
vi.mock("@/lib/publishing/registry", () => ({ getPublisher: (kind: string) => { db.kinds.push(kind); return { render: (s: unknown) => s, publish: db.publish }; } }));
vi.mock("./photo-snapshot", () => ({ readSportsPhoto: async () => null, readSportsPhotoWithDigest: async () => null }));
vi.mock("./source-photo", () => ({ findSourceSportsPhoto: async () => null }));
vi.mock("./image-gate", () => ({
  requireRssImage: async () => db.photoOk ? { ok: true, image: { data: "aW1hZ2U=" } } : { ok: false, code: "image_invalid" },
}));
vi.mock("./feeds", () => ({ collectSportsNews: db.collect }));
vi.mock("./editor", () => ({
  assessSportsNews: async () => ({ playerPopularity: 9, teamPopularity: 9, competitionPopularity: 9, eventImportance: 9, engagement: 9, reason: "r" }),
  writeSportsDraft: async (item: { title: string }) => ({ title: `Bài: ${item.title}`, body: "Nội dung", photoSubject: null, photoNeedsAction: false }),
}));
vi.mock("./review-notices", () => ({ readReviewNoticeConfig: () => ({ botToken: "review-bot-token", chatId: "1" }), sendReviewNotices: async () => ({}) }));
// Only the window lookup is doubled; the real sendTemporarySportsPost (claim, revalidation, finish) runs.
vi.mock("./auto-delivery", async (importActual) => ({
  ...(await importActual<typeof import("./auto-delivery")>()), getTemporaryAutoWindow: async () => db.window,
}));

import { encryptCredential } from "@/lib/channels/crypto";
import { readSportsNewsConfig, runSportsNews } from "./worker";
import { dispatchApprovedDeliveries } from "./dispatch";

const row = { id: "d1", destination_id: DEST, kind: "telegram", target_ref: "-1003000000001", idempotency_key: "k1", post_id: "p1", post_version: 1, title: "T", body: "B" };
const names = () => db.rpc.mock.calls.map(([n]) => n as string);
const callsOf = (n: string) => db.rpc.mock.calls.filter(([x]) => x === n).map(([, a]) => a as Record<string, unknown>);
const revealed = () => db.publish.mock.calls.map(([, o]) => (o.credentials as { reveal(): string }).reveal());
const feed = () => db.collect.mockResolvedValue({
  articles: [{ title: "Real Madrid thắng Barcelona 2-1 ở Siêu kinh điển", summary: "Real Madrid thắng Barca.", url: "https://a.vn/x", publishedAt: Date.now() - 1000, categories: "" }],
  unavailableSources: [],
});
function credential() {
  const { ciphertext, keyId } = encryptCredential("CHANNEL-TOKEN", { workspaceId: WS, hubId: HUB, channelId: CH, version: 2 }, { CHANNEL_CREDENTIAL_KEY: KEY });
  return { data: [{ route_version: 3, channel_id: CH, hub_id: HUB, destination_id: DEST, target_ref: "-1003000000001", credential_version: 2, key_id: keyId, ciphertext }], error: null };
}
const lease = { id: "L1", starts_at: new Date(0).toISOString(), ends_at: null, persistent: true, target_ref: "-1003000000001", created_at: new Date(Date.now() - 5000).toISOString() };

beforeEach(() => {
  vi.clearAllMocks();
  Object.assign(process.env, {
    SPORTS_NEWS_WORKSPACE_ID: WS, SPORTS_NEWS_PROJECT_ID: PROJECT, SPORTS_NEWS_WORKER_EMAIL: "w@example.com",
    SPORTS_NEWS_WORKER_PASSWORD: "pw", SPORTS_NEWS_TELEGRAM_DESTINATION_ID: LEGACY, CHANNEL_CREDENTIAL_KEY: KEY, SPORTS_NEWS_MIN_SCORE: "8",
  });
  delete process.env.SPORTS_NEWS_SOCIAL_TOKENS;
  db.mode = "semi"; db.verdict = "ok"; db.due = true; db.photoOk = true; db.window = null; db.kinds = [];
  db.route = { data: [{ route: "dynamic", channel_id: CH, version: 3 }], error: null };
  db.cred = credential();
  db.fanout = [{ ...(db.cred.data as object[])[0], platform: "telegram" }]; // the DB page lists every usable channel
  db.collect.mockReset(); feed();
  db.publish.mockResolvedValue({ ok: true, externalId: "x1" });
  db.rpc.mockImplementation(async (name: string, args: Record<string, unknown>) => {
    if (name === "begin_sports_scan") return { data: [{ due: db.due, posts_per_scan: 2, scan_interval_hours: 2, is_retry: false }], error: null };
    if (name === "claim_social_deliveries") return { data: [row], error: null };
    if (name === "finish_social_delivery" || name === "finish_sports_auto_publish") return { data: true, error: null };
    if (name === "list_sports_rss_sources") return { data: [], error: null };
    if (name === "record_sports_news_event_assessment") return { data: `post-${String(args.p_source_url)}`, error: null };
    if (name === "claim_sports_auto_publish") return { data: [lease], error: null };
    return { data: null, error: null };
  });
});

describe("runSportsNews (scan entrypoint) on the dynamic route", () => {
  it("Semi: approved deliveries are claimed for the channel destination ONLY and sent with the channel token", async () => {
    await runSportsNews(readSportsNewsConfig());
    const claim = callsOf("claim_social_deliveries");
    expect(claim).toHaveLength(1);
    expect(claim[0].p_destinations).toEqual([DEST]);
    expect(revealed()).toEqual(["CHANNEL-TOKEN"]);
    expect(db.publish.mock.calls[0][1].targetRef).toBe("-1003000000001");
  });

  it("Auto (persistent window): the draft is sent through the real auto path with the channel token + revalidation; approvals are not claimed for that destination", async () => {
    db.window = { id: "w", starts_at: new Date(0).toISOString(), ends_at: null, persistent: true };
    const report = await runSportsNews(readSportsNewsConfig());
    expect(report).toMatchObject({ autoPublishActive: true, autoPublished: 1, autoPublishFailures: 0 });
    expect(callsOf("claim_social_deliveries")).toHaveLength(0); // Auto owns the destination: no approved-queue claim
    expect(callsOf("claim_sports_auto_publish")[0].p_destination_id).toBe(DEST);
    expect(revealed()).toEqual(["CHANNEL-TOKEN"]);
    expect(db.publish.mock.calls[0][1].idempotencyKey).toBe("rss-auto:L1");
    expect(callsOf("finish_sports_auto_publish")[0]).toMatchObject({ p_external_id: "x1", p_error_code: null });
  });

  it("multi-channel P3c: Auto sends the draft to the primary AND every fan-out channel, each with its own platform, token and lease", async () => {
    const CH2 = "77777777-7777-4777-8777-777777777777";
    const DEST2 = "12121212-1212-4121-8121-121212121212";
    const enc = (token: string, channelId: string, version: number) => encryptCredential(token, { workspaceId: WS, hubId: HUB, channelId, version }, { CHANNEL_CREDENTIAL_KEY: KEY });
    const primary = enc("CHANNEL-TOKEN", CH, 2);
    const discord = enc("DISCORD-TOKEN", CH2, 1);
    db.fanout = [
      { route_version: 3, channel_id: CH, hub_id: HUB, destination_id: DEST, platform: "telegram", target_ref: "-1003000000001", credential_version: 2, key_id: primary.keyId, ciphertext: primary.ciphertext },
      { route_version: 3, channel_id: CH2, hub_id: HUB, destination_id: DEST2, platform: "discord", target_ref: "40000000001", credential_version: 1, key_id: discord.keyId, ciphertext: discord.ciphertext },
    ];
    db.window = { id: "w", starts_at: new Date(0).toISOString(), ends_at: null, persistent: true };
    db.rpc.mockImplementation(async (name: string, args: Record<string, unknown>) => {
      if (name === "begin_sports_scan") return { data: [{ due: true, posts_per_scan: 2, scan_interval_hours: 2, is_retry: false }], error: null };
      if (name === "finish_sports_auto_publish") return { data: true, error: null };
      if (name === "record_sports_news_event_assessment") return { data: `post-${String(args.p_source_url)}`, error: null };
      if (name === "list_sports_rss_sources") return { data: [], error: null };
      if (name === "claim_sports_auto_publish") return { data: [{ ...lease, id: `L-${String(args.p_destination_id).slice(0, 2)}` }], error: null };
      return { data: null, error: null };
    });
    const report = await runSportsNews(readSportsNewsConfig());
    expect(report).toMatchObject({ autoPublishActive: true, autoPublished: 2, autoPublishFailures: 0 });
    expect(callsOf("claim_social_deliveries")).toHaveLength(0); // both destinations are owned by Auto this run
    expect(callsOf("claim_sports_auto_publish").map((a) => a.p_destination_id)).toEqual([DEST, DEST2]);
    expect(db.kinds).toEqual(["telegram", "discord"]);
    expect(revealed()).toEqual(["CHANNEL-TOKEN", "DISCORD-TOKEN"]);
    expect(db.publish.mock.calls.map(([, o]) => o.idempotencyKey)).toEqual(["rss-auto:L-66", "rss-auto:L-12"]);
  });

  it("Auto: a stale route/version/stop verdict right before the send blocks the provider call and records a failure code (no resend, no fallback)", async () => {
    db.window = { id: "w", starts_at: new Date(0).toISOString(), ends_at: null, persistent: true };
    db.verdict = "route_changed";
    const report = await runSportsNews(readSportsNewsConfig());
    expect(db.publish).not.toHaveBeenCalled();
    expect(report).toMatchObject({ autoPublished: 0, autoPublishFailures: 1 });
    expect(callsOf("finish_sports_auto_publish")[0]).toMatchObject({ p_external_id: null, p_error_code: "route_changed" });
  });

  it("Auto: an unknown-outcome failure is recorded once and never retried in the same run", async () => {
    db.window = { id: "w", starts_at: new Date(0).toISOString(), ends_at: null, persistent: true };
    db.publish.mockResolvedValue({ ok: false, code: "unknown_outcome" });
    await runSportsNews(readSportsNewsConfig());
    expect(db.publish).toHaveBeenCalledTimes(1);
    expect(callsOf("finish_sports_auto_publish")).toHaveLength(1);
    expect(callsOf("finish_sports_auto_publish")[0].p_error_code).toBe("unknown_outcome");
  });

  it("Semi: a stale verdict on an approved delivery fails it with the reason code without any provider call", async () => {
    db.verdict = "credential_rotated";
    await runSportsNews(readSportsNewsConfig());
    expect(db.publish).not.toHaveBeenCalled();
    expect(callsOf("finish_social_delivery")[0]).toMatchObject({ p_external_id: null, p_error_code: "credential_rotated" });
  });

  it("Semi: a claimed row whose frozen target differs from the selected channel is refused (immutable approval destination)", async () => {
    db.rpc.mockImplementation(async (name: string) => name === "claim_social_deliveries"
      ? { data: [{ ...row, target_ref: "-1009999999999" }], error: null }
      : name === "begin_sports_scan" ? { data: [{ due: true, posts_per_scan: 2, scan_interval_hours: 2, is_retry: false }], error: null }
      : name === "finish_social_delivery" ? { data: true, error: null }
      : name === "list_sports_rss_sources" ? { data: [], error: null } : { data: null, error: null });
    await runSportsNews(readSportsNewsConfig());
    expect(db.publish).not.toHaveBeenCalled();
    expect(callsOf("finish_social_delivery")[0].p_error_code).toBe("route_target_mismatch");
  });

  it("an unavailable channel credential aborts the scan BEFORE any claim/RSS/AI/send: no fallback to the legacy or review-bot token", async () => {
    db.cred = { data: [], error: null }; db.fanout = []; // no usable channel at all
    await expect(runSportsNews(readSportsNewsConfig())).rejects.toThrow("sports_route_credential_unavailable");
    expect(names()).not.toContain("claim_social_deliveries");
    expect(db.collect).not.toHaveBeenCalled();
    expect(db.publish).not.toHaveBeenCalled();
  });

  it("test-date run on the dynamic route: only the channel destination is eligible, no cadence/claim of approvals/auto, no send", async () => {
    db.window = { id: "w", starts_at: new Date(0).toISOString(), ends_at: null, persistent: true };
    const day = new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Dubai" }).format(new Date());
    await runSportsNews(readSportsNewsConfig(), day);
    expect(names()).not.toContain("begin_sports_scan");
    expect(names()).not.toContain("claim_social_deliveries");
    expect(names()).not.toContain("claim_sports_auto_publish");
    expect(db.publish).not.toHaveBeenCalled();
  });

  it("Off: no credential read, no RSS, no claim, no send", async () => {
    db.mode = "off";
    expect(await runSportsNews(readSportsNewsConfig())).toMatchObject({ mode: "off", skipped: "automation_off" });
    expect(db.collect).not.toHaveBeenCalled();
    expect(names()).not.toContain("claim_social_deliveries");
    expect(db.publish).not.toHaveBeenCalled();
  });

  it("legacy route (default) scan is unchanged: legacy destination claimed, no credential RPC, no revalidation", async () => {
    db.route = { data: [{ route: "legacy", channel_id: null, version: 0 }], error: null };
    process.env.SPORTS_NEWS_SOCIAL_TOKENS = JSON.stringify({ [LEGACY]: "legacy-token" });
    db.rpc.mockImplementation(async (name: string) => name === "claim_social_deliveries"
      ? { data: [{ ...row, destination_id: LEGACY }], error: null }
      : name === "begin_sports_scan" ? { data: [{ due: true, posts_per_scan: 2, scan_interval_hours: 2, is_retry: false }], error: null }
      : name === "finish_social_delivery" ? { data: true, error: null }
      : name === "list_sports_rss_sources" ? { data: [], error: null } : { data: null, error: null });
    await runSportsNews(readSportsNewsConfig());
    delete process.env.SPORTS_NEWS_SOCIAL_TOKENS;
    expect(callsOf("claim_social_deliveries")[0].p_destinations).toEqual([LEGACY]);
    expect(revealed()).toEqual(["legacy-token"]);
  });
});

describe("dispatchApprovedDeliveries (post-approval entrypoint) on the dynamic route", () => {
  it("sends the approved delivery of the selected channel with the channel token and never claims the legacy destination", async () => {
    await dispatchApprovedDeliveries(WS);
    expect(callsOf("claim_social_deliveries")[0].p_destinations).toEqual([DEST]);
    expect(revealed()).toEqual(["CHANNEL-TOKEN"]);
    expect(db.publish).toHaveBeenCalledTimes(1);
  });
  it("a stale verdict at dispatch blocks the send (no fallback, row failed with the code)", async () => {
    db.verdict = "stopped";
    await dispatchApprovedDeliveries(WS);
    expect(db.publish).not.toHaveBeenCalled();
    expect(callsOf("finish_social_delivery")[0].p_error_code).toBe("stopped");
  });
  it("an unavailable credential at dispatch is swallowed (harmless) but nothing is claimed or sent", async () => {
    db.cred = { data: [], error: null }; db.fanout = []; // no usable channel at all
    await dispatchApprovedDeliveries(WS);
    expect(names()).not.toContain("claim_social_deliveries");
    expect(db.publish).not.toHaveBeenCalled();
  });
  it("a different workspace is ignored entirely", async () => {
    await dispatchApprovedDeliveries("99999999-9999-4999-8999-999999999999");
    expect(db.rpc).not.toHaveBeenCalled();
  });
});
