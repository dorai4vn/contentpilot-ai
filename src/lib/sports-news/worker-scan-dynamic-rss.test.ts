import { beforeEach, describe, expect, it, vi } from "vitest";

/**
 * CP04.1 final QC: custom RSS source host / image acquisition (main) + image gate on the dynamic route.
 * Companion of worker-scan-dynamic.test.ts (same doubles). Real worker, real source-photo and real host derivation;
 * only the byte-fetching acquireSourceImage is a spy (no network).
 *
 * (original header) CP04.1 entrypoint regression: the REAL runSportsNews (scan), the REAL sendApproved / sendTemporarySportsPost and the REAL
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
  acquire: vi.fn(), mode: "semi", verdict: "ok", due: true, photoOk: true,
}));

vi.mock("@supabase/supabase-js", () => ({
  createClient: () => ({
    auth: { signInWithPassword: async () => ({ error: null }) },
    rpc: async (name: string, args: unknown) => {
      if (name === "get_sports_delivery_route") return db.route;
      if (name === "read_route_channel_credential") return db.cred;
      // P3d: the worker reads every usable channel from this page (single-channel HUB here)
      if (name === "read_fanout_channel_credentials") return { data: ((db.cred.data ?? []) as object[]).map((r) => ({ ...r, platform: "telegram" })), error: null };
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
vi.mock("@/lib/publishing/registry", () => ({ getPublisher: () => ({ render: (s: unknown) => s, publish: db.publish }) }));
vi.mock("./photo-snapshot", () => ({ readSportsPhoto: async () => null, readSportsPhotoWithDigest: async () => null }));
vi.mock("./image-acquisition", async (importActual) => ({
  ...(await importActual<typeof import("./image-acquisition")>()), acquireSourceImage: db.acquire,
}));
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
  db.mode = "semi"; db.verdict = "ok"; db.due = true; db.photoOk = true; db.window = null;
  db.route = { data: [{ route: "dynamic", channel_id: CH, version: 3 }], error: null };
  db.cred = credential();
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

beforeEach(() => {
  vi.clearAllMocks();
  Object.assign(process.env, {
    SPORTS_NEWS_WORKSPACE_ID: WS, SPORTS_NEWS_PROJECT_ID: PROJECT, SPORTS_NEWS_WORKER_EMAIL: "w@example.com",
    SPORTS_NEWS_WORKER_PASSWORD: "pw", SPORTS_NEWS_TELEGRAM_DESTINATION_ID: LEGACY, CHANNEL_CREDENTIAL_KEY: KEY, SPORTS_NEWS_MIN_SCORE: "8",
  });
  delete process.env.SPORTS_NEWS_SOCIAL_TOKENS;
  db.mode = "semi"; db.verdict = "ok"; db.due = true; db.photoOk = true; db.window = null;
  db.route = { data: [{ route: "dynamic", channel_id: CH, version: 3 }], error: null };
  db.cred = credential();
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


const photo = { image: "aW1hZ2U=", metadata: { source: "https://img.customsite.example/a.jpg", articleUrl: "https://news.customsite.example/x", method: "rss_media", title: "T", width: 1200, height: 800, sha256: "ab".repeat(32) } };
const customRows = (hosts: string[]) => ({
  data: hosts.map((h, i) => ({ kind: "custom", feed_key: `custom-${i}`, name: `Custom ${i}`, section: null, url: `https://${h}/rss.xml`, status: "active", version: 1, updated_at: new Date().toISOString() })),
  error: null,
});
const sourcesRpc = (rows: unknown) => async (name: string, args: Record<string, unknown>) => {
  if (name === "list_sports_rss_sources") return rows;
  if (name === "begin_sports_scan") return { data: [{ due: true, posts_per_scan: 2, scan_interval_hours: 2, is_retry: false }], error: null };
  if (name === "claim_social_deliveries") return { data: [row], error: null };
  if (name === "finish_social_delivery") return { data: true, error: null };
  if (name === "record_sports_news_event_assessment") return { data: `post-${String(args.p_source_url)}`, error: null };
  if (name === "attest_sports_image") return { data: true, error: null };
  return { data: null, error: null };
};

describe("custom RSS source images on the dynamic route (integration with main)", () => {
  it("custom source hosts reach the real acquisition, the accepted image is stored + attested, and the send still uses the channel destination/token", async () => {
    db.acquire.mockResolvedValue(photo);
    db.rpc.mockImplementation(sourcesRpc(customRows(["news.customsite.example"])));
    await runSportsNews(readSportsNewsConfig());
    expect(db.acquire).toHaveBeenCalled();
    const deps = db.acquire.mock.calls[0][1] as { allowedHosts: string[] };
    expect(deps.allowedHosts).toContain("news.customsite.example"); // custom host added (main behaviour), never replaces the operator list
    const rec = callsOf("record_sports_news_event_assessment")[0];
    expect(rec.p_image).toBe(photo.image);
    expect(callsOf("attest_sports_image")[0].p_expected_sha256).toBe(`\\x${photo.metadata.sha256}`);
    expect(callsOf("claim_social_deliveries")[0].p_destinations).toEqual([DEST]);
    expect(revealed()).toEqual(["CHANNEL-TOKEN"]); // no legacy / review-bot token fallback
    expect(db.publish.mock.calls[0][1].targetRef).toBe("-1003000000001");
  });

  it("image gate: no accepted article image => nothing is attested, the skip is recorded, and the draft keeps the same dynamic route (no fallback source)", async () => {
    db.acquire.mockResolvedValue(null);
    db.rpc.mockImplementation(sourcesRpc(customRows(["news.customsite.example"])));
    await runSportsNews(readSportsNewsConfig());
    expect(callsOf("record_sports_news_event_assessment")[0].p_image).toBeNull();
    expect(names()).not.toContain("attest_sports_image");
    expect(names()).toContain("record_sports_image_skip");
    expect(callsOf("claim_social_deliveries")[0].p_destinations).toEqual([DEST]); // claim is DB-gated by image evidence; route unchanged
  });

  it("a rejected attestation (duplicate / byte mismatch) is not counted as accepted and never changes the destination", async () => {
    db.acquire.mockResolvedValue(photo);
    db.rpc.mockImplementation(async (name: string, args: Record<string, unknown>) =>
      name === "attest_sports_image" ? { data: false, error: null } : sourcesRpc(customRows(["news.customsite.example"]))(name, args));
    await runSportsNews(readSportsNewsConfig());
    expect(callsOf("attest_sports_image")).toHaveLength(1);
    expect(callsOf("claim_social_deliveries")[0].p_destinations).toEqual([DEST]);
  });

  it("test-date run: built-in catalogue only (no source RPC), custom hosts not added, still no send", async () => {
    db.acquire.mockResolvedValue(photo);
    db.rpc.mockImplementation(sourcesRpc(customRows(["news.customsite.example"])));
    const day = new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Dubai" }).format(new Date());
    await runSportsNews(readSportsNewsConfig(), day);
    expect(names()).not.toContain("list_sports_rss_sources");
    for (const call of db.acquire.mock.calls) expect((call[1] as { allowedHosts: string[] }).allowedHosts).not.toContain("news.customsite.example");
    expect(db.publish).not.toHaveBeenCalled();
  });

  it("an unreadable source list aborts the scan before any draft or image acquisition (fail closed); approved deliveries stay channel-only", async () => {
    db.rpc.mockImplementation(sourcesRpc({ data: null, error: { code: "XX000" } }));
    await expect(runSportsNews(readSportsNewsConfig())).rejects.toThrow("sports_sources_unavailable");
    expect(db.acquire).not.toHaveBeenCalled(); // no image acquisition, no draft recorded
    expect(names()).not.toContain("record_sports_news_event_assessment");
    // Already-approved deliveries are delivered BEFORE sources are read (existing main ordering, independent of the scan); they are
    // still channel-only and revalidated, never the legacy destination.
    expect(callsOf("claim_social_deliveries")[0].p_destinations).toEqual([DEST]);
    expect(revealed().every((t) => t === "CHANNEL-TOKEN")).toBe(true);
  });
});
