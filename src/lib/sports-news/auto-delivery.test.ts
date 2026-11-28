import { describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
const mocks = vi.hoisted(() => ({ read: vi.fn() }));
vi.mock("./photo-snapshot", () => ({ readSportsPhoto: mocks.read }));

import { sendTemporarySportsPost } from "./auto-delivery";

const target = { workspaceId: "w", projectId: "p", destinationId: "d" };
const post = { id: "post1", title: "T", body: "B", publishedAt: Date.now() };

function client(calls: string[], opts: { skipFails?: boolean } = {}) {
  return {
    rpc: async (n: string) => {
      calls.push(n);
      if (n === "get_sports_automation_mode") return { data: [{ mode: "auto", daily_quota: 5 }], error: null };
      if (n === "record_sports_image_skip" && opts.skipFails) throw new Error("down");
      return { data: [], error: null };
    },
  } as never;
}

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
