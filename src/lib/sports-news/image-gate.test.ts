import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
const mocks = vi.hoisted(() => ({ read: vi.fn(), publish: vi.fn(), rpc: vi.fn(), article: { data: null as unknown, error: null } }));
vi.mock("./photo-snapshot", () => ({ readSportsPhoto: mocks.read, readSportsPhotoWithDigest: async (...a: unknown[]) => { const i = await mocks.read(...a); return i ? { image: i, sha256: "ab".repeat(32) } : null; } }));
vi.mock("@supabase/supabase-js", () => ({
  createClient: () => ({
    auth: { signInWithPassword: async () => ({ error: null }) },
    rpc: (n: string, a: unknown) => n === "get_sports_automation_mode"
      ? Promise.resolve({ data: [{ mode: "semi", daily_quota: 40 }], error: null }) : mocks.rpc(n, a),
    from: (t: string) => {
      const c: Record<string, unknown> = {};
      for (const m of ["select", "eq", "is"]) c[m] = () => c;
      c.maybeSingle = async () => t === "sports_news_items" ? mocks.article : { data: { id: "tg" }, error: null };
      return c;
    },
  }),
}));
vi.mock("@/lib/env", () => ({ getSupabaseEnv: () => ({ url: "http://x", key: "k" }) }));
vi.mock("@/lib/publishing/registry", () => ({ getPublisher: () => ({ render: (s: unknown) => s, publish: mocks.publish }) }));
vi.mock("./feeds", () => ({ collectSportsNews: vi.fn() }));
vi.mock("./editor", () => ({ assessSportsNews: vi.fn(), writeSportsDraft: vi.fn() }));
vi.mock("./auto-delivery", () => ({ getTemporaryAutoWindow: vi.fn().mockResolvedValue(null), sendTemporarySportsPost: vi.fn() }));
vi.mock("./review-notices", () => ({ readReviewNoticeConfig: () => ({ botToken: "t", chatId: "1" }), sendReviewNotices: vi.fn() }));

import { requireRssImage } from "./image-gate";
import { readSportsNewsConfig, runSportsDelivery } from "./worker";

const TG = "88888888-8888-4888-8888-888888888888";
const row = { id: "d1", destination_id: TG, kind: "telegram", target_ref: "@c", idempotency_key: "k1", post_id: "p1", post_version: 1, title: "T", body: "B" };
const IMG = new Uint8Array([1, 2, 3]);
let verifyResult: boolean = true;

describe("requireRssImage", () => {
  beforeEach(() => vi.clearAllMocks());
  it("passes a valid image", async () => {
    mocks.read.mockResolvedValue(IMG);
    expect(await requireRssImage({} as never, "p", 1)).toEqual({ ok: true, image: IMG });
  });
  it("with a workspace it verifies the digest of the exact stored bytes with the database; false/error/throw => image_evidence_missing", async () => {
    mocks.read.mockResolvedValue(IMG);
    const rpc = vi.fn().mockResolvedValueOnce({ data: true, error: null });
    expect(await requireRssImage({ rpc } as never, "p", 2, "w")).toEqual({ ok: true, image: IMG });
    expect(rpc).toHaveBeenCalledWith("verify_sports_image", { p_workspace_id: "w", p_post_id: "p", p_post_version: 2, p_sha256: `\\x${"ab".repeat(32)}` });
    for (const res of [{ data: false, error: null }, { data: null, error: { message: "x" } }, { data: "true", error: null }]) {
      expect(await requireRssImage({ rpc: async () => res } as never, "p", 1, "w")).toEqual({ ok: false, code: "image_evidence_missing" });
    }
  });
  it("skips with no_image when absent or empty", async () => {
    mocks.read.mockResolvedValueOnce(null);
    expect(await requireRssImage({} as never, "p", 1)).toEqual({ ok: false, code: "no_image" });
    mocks.read.mockResolvedValueOnce(new Uint8Array());
    expect(await requireRssImage({} as never, "p", 1)).toEqual({ ok: false, code: "no_image" });
  });
  it("skips with image_invalid when the crop/read throws", async () => {
    mocks.read.mockRejectedValue(new Error("sharp"));
    expect(await requireRssImage({} as never, "p", 1)).toEqual({ ok: false, code: "image_invalid" });
  });
});

describe("approved/queued delivery gate", () => {
  const finished: Array<{ err: string | null; ext: string | null }> = [];
  const skips: Array<Record<string, unknown>> = [];
  beforeEach(() => {
    vi.clearAllMocks();
    finished.length = 0;
    verifyResult = true;
    skips.length = 0;
    Object.assign(process.env, {
      SPORTS_NEWS_WORKSPACE_ID: "22222222-2222-4222-8222-222222222222",
      SPORTS_NEWS_PROJECT_ID: "33333333-3333-4333-8333-333333333333",
      SPORTS_NEWS_WORKER_EMAIL: "w@example.com", SPORTS_NEWS_WORKER_PASSWORD: "pw", SPORTS_NEWS_TELEGRAM_DESTINATION_ID: TG,
    });
    let claimed = false;
    mocks.rpc.mockImplementation(async (n: string, a: Record<string, unknown>) => {
      if (n === "purge_sports_automation_history") return { data: 0, error: null };
      if (n === "get_sports_delivery_route") return { data: [{ route: "legacy", channel_id: null, version: 0 }], error: null };
      if (n === "claim_social_deliveries") { const d = claimed ? [] : [row]; claimed = true; return { data: d, error: null }; }
      if (n === "verify_sports_image") return { data: verifyResult, error: null };
      if (n === "record_sports_image_skip") { skips.push(a); return { data: null, error: null }; }
      if (n === "finish_social_delivery") { finished.push({ err: a.p_error_code as string | null, ext: a.p_external_id as string | null }); return { data: true, error: null }; }
      throw new Error(n);
    });
    mocks.publish.mockResolvedValue({ ok: true, externalId: "x" });
    mocks.article = { data: { assessment: { publishedAt: new Date(Date.now() - 1000).toISOString(), testPublishUntil: new Date(Date.now() + 3_600_000).toISOString() } }, error: null };
  });

  for (const [label, setup, code] of [
    ["missing image", () => mocks.read.mockResolvedValue(null), "no_image"],
    ["crop failure", () => mocks.read.mockRejectedValue(new Error("crop")), "image_invalid"],
  ] as const) {
    it(`RSS post with ${label} never reaches the publisher and records ${code}`, async () => {
      setup();
      await runSportsDelivery(readSportsNewsConfig());
      expect(mocks.publish).not.toHaveBeenCalled();
      expect(finished).toEqual([{ err: code, ext: null }]);
      // FN11-B2: one structured, code-only skip record (no bytes/text) for the audit log.
      expect(skips).toHaveLength(1);
      expect(skips[0]).toMatchObject({ p_post_id: "p1", p_post_version: 1, p_stage: "app_gate", p_reason: code });
      expect(Object.keys(skips[0]).sort()).toEqual(["p_destination_id", "p_post_id", "p_post_version", "p_project_id", "p_reason", "p_stage", "p_workspace_id"]);
    });
  }

  it("a failing skip-log RPC never blocks finishing the delivery (still no send)", async () => {
    mocks.read.mockResolvedValue(null);
    const base = mocks.rpc.getMockImplementation()!;
    mocks.rpc.mockImplementation(async (n: string, a: Record<string, unknown>) => {
      if (n === "record_sports_image_skip") throw new Error("down");
      return base(n, a);
    });
    await runSportsDelivery(readSportsNewsConfig());
    expect(mocks.publish).not.toHaveBeenCalled();
    expect(finished).toEqual([{ err: "no_image", ext: null }]);
  });

  it("manual non-RSS content writes no skip record", async () => {
    mocks.article = { data: null, error: null };
    mocks.read.mockResolvedValue(null);
    await runSportsDelivery(readSportsNewsConfig());
    expect(skips).toHaveLength(0);
  });

  it("RSS post with a valid image is sent with the image", async () => {
    mocks.read.mockResolvedValue(IMG);
    await runSportsDelivery(readSportsNewsConfig());
    expect(mocks.publish).toHaveBeenCalledTimes(1);
    expect(finished).toEqual([{ err: null, ext: "x" }]);
  });

  it("FN11-B2a: evidence that does not match the stored bytes/policy blocks the approved send (no publisher call, skip logged)", async () => {
    mocks.read.mockResolvedValue(IMG);
    verifyResult = false;
    await runSportsDelivery(readSportsNewsConfig());
    expect(mocks.publish).not.toHaveBeenCalled();
    expect(skips[0]).toMatchObject({ p_reason: "image_evidence_missing", p_stage: "app_gate" });
    expect(finished[0].err).toBe("image_evidence_missing");
  });

  it("manual non-RSS content (no sports row) still publishes without an image", async () => {
    mocks.article = { data: null, error: null };
    mocks.read.mockResolvedValue(null);
    await runSportsDelivery(readSportsNewsConfig());
    expect(mocks.publish).toHaveBeenCalledTimes(1);
  });
});

describe("IPL policy versions stay in sync with the database", () => {
  it("the migration accepts exactly the legacy and the current policy", async () => {
    const { readFileSync } = await import("node:fs");
    const { IMAGE_POLICY_VERSION, LEGACY_IMAGE_POLICY_VERSION } = await import("./image-policy");
    const sql = readFileSync("supabase/migrations/20261130200000_ipl_image_policy_dedup.sql", "utf8");
    expect(sql).toContain(`p_policy in ('${LEGACY_IMAGE_POLICY_VERSION}', '${IMAGE_POLICY_VERSION}')`);
    expect(sql).toContain(`p_policy_version = '${IMAGE_POLICY_VERSION}'`);
  });
});
