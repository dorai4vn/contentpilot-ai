import { describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
const mocks = vi.hoisted(() => ({ read: vi.fn() }));
vi.mock("./photo-snapshot", () => ({ readSportsPhoto: mocks.read, readSportsPhotoWithDigest: async (...a: unknown[]) => { const i = await mocks.read(...a); return i ? { image: i, sha256: "ab".repeat(32) } : null; } }));

import { sendTemporarySportsPost } from "./auto-delivery";

const target = { workspaceId: "w", projectId: "p", destinationId: "d" };
const post = { id: "post1", title: "T", body: "B", publishedAt: Date.now() };

function client(calls: string[], opts: { skipFails?: boolean; verify?: unknown } = {}) {
  return {
    rpc: async (n: string) => {
      calls.push(n);
      if (n === "get_sports_automation_mode") return { data: [{ mode: "auto", daily_quota: 5 }], error: null };
      if (n === "verify_sports_image") return { data: "verify" in opts ? opts.verify : true, error: null };
      if (n === "record_sports_image_skip" && opts.skipFails) throw new Error("down");
      return { data: [], error: null };
    },
  } as never;
}

describe("FN11-B2a Auto: DB evidence must match the exact stored bytes", () => {
  for (const verify of [false, null]) {
    it(`verify_sports_image=${verify} => no claim, skip logged, no text-only send`, async () => {
      mocks.read.mockResolvedValue(new Uint8Array([1]));
      const calls: string[] = [];
      expect(await sendTemporarySportsPost(client(calls, { verify }), target, "tok", post)).toBe(false);
      expect(calls).toContain("record_sports_image_skip");
      expect(calls).not.toContain("claim_sports_auto_publish");
    });
  }
});

describe("FN11-B2 Auto pre-claim image gate", () => {
  for (const [label, setup, ] of [["no image", () => mocks.read.mockResolvedValue(null)], ["crop failure", () => mocks.read.mockRejectedValue(new Error("x"))]] as const) {
    it(`${label}: logs a skip and never reaches the claim RPC`, async () => {
      setup();
      const calls: string[] = [];
      expect(await sendTemporarySportsPost(client(calls), target, "tok", post)).toBe(false);
      expect(calls).toContain("record_sports_image_skip");
      expect(calls).not.toContain("claim_sports_auto_publish");
    });
  }
  it("a failing skip-log RPC still fails closed", async () => {
    mocks.read.mockResolvedValue(null);
    const calls: string[] = [];
    expect(await sendTemporarySportsPost(client(calls, { skipFails: true }), target, "tok", post)).toBe(false);
    expect(calls).not.toContain("claim_sports_auto_publish");
  });
});

describe("FN12-D measured send outcomes (observability only)", () => {
  it("reports image_rejected before any claim, and a throwing observer never changes the result", async () => {
    mocks.read.mockResolvedValue(null);
    const seen: string[] = [];
    expect(await sendTemporarySportsPost(client([]), target, "tok", post, (o) => seen.push(o))).toBe(false);
    expect(seen).toEqual(["image_rejected"]);
    expect(await sendTemporarySportsPost(client([]), target, "tok", post, () => { throw new Error("observer"); })).toBe(false);
  });
  it("reports claim_denied when the claim returns no lease", async () => {
    mocks.read.mockResolvedValue(new Uint8Array([1]));
    const seen: string[] = [];
    expect(await sendTemporarySportsPost(client([]), target, "tok", post, (o) => seen.push(o))).toBe(false);
    expect(seen).toEqual(["claim_denied"]);
  });
});
