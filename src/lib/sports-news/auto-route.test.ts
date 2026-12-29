import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
const mocks = vi.hoisted(() => ({ publish: vi.fn(), kinds: [] as string[] }));
vi.mock("@/lib/publishing/registry", () => ({ getPublisher: (kind: string) => { mocks.kinds.push(kind); return { render: (s: unknown) => s, publish: mocks.publish }; } }));
vi.mock("./photo-snapshot", () => ({ readSportsPhoto: async () => new Uint8Array([1]), readSportsPhotoWithDigest: async () => ({ image: new Uint8Array([1]), sha256: "ab".repeat(32) }) }));

import { sendTemporarySportsPost } from "./auto-delivery";
import type { RouteBinding } from "./route-resolution";

const WS = "22222222-2222-4222-8222-222222222222";
const PROJECT = "33333333-3333-4333-8333-333333333333";
const DEST = "66666666-6666-4666-8666-666666666666";
const target = { workspaceId: WS, projectId: PROJECT, destinationId: DEST };
const binding: RouteBinding = { routeVersion: 3, credentialVersion: 2, channelId: "c", destinationId: DEST, targetRef: "-1003000000001" };
const post = () => ({ id: "post1", title: "T", body: "B", publishedAt: Date.now() - 1000 });

function client(calls: string[], verdict: string, mode = "auto") {
  return {
    rpc: async (n: string, args: Record<string, unknown>) => {
      calls.push(n);
      if (n === "get_sports_automation_mode") return { data: [{ mode, daily_quota: 5 }], error: null };
      if (n === "verify_sports_image") return { data: true, error: null };
      if (n === "claim_sports_auto_publish") {
        return { data: [{ id: "lease1", target_ref: "-1003000000001", starts_at: new Date(Date.now() - 60_000).toISOString(), ends_at: null, persistent: true, created_at: new Date(Date.now() - 30_000).toISOString() }], error: null };
      }
      if (n === "revalidate_route_send") { expect(args).toMatchObject({ p_destination_id: DEST, p_route_version: 3, p_credential_version: 2 }); return { data: verdict, error: null }; }
      if (n === "finish_sports_auto_publish") return { data: true, error: null, args };
      return { data: [], error: null };
    },
  } as never;
}

describe("Auto send on a dynamic route (CP04.1)", () => {
  beforeEach(() => { mocks.publish.mockReset(); mocks.kinds.length = 0; mocks.publish.mockResolvedValue({ ok: true, externalId: "x1" }); });

  it("sends with the channel token to the claimed target after the database revalidation said ok", async () => {
    const calls: string[] = [];
    expect(await sendTemporarySportsPost(client(calls, "ok"), target, "channel-token", post(), undefined, binding)).toBe(true);
    expect(calls.indexOf("revalidate_route_send")).toBeGreaterThan(calls.indexOf("claim_sports_auto_publish"));
    expect(calls.indexOf("revalidate_route_send")).toBeLessThan(calls.indexOf("finish_sports_auto_publish"));
    expect(mocks.publish).toHaveBeenCalledTimes(1);
    expect(mocks.publish.mock.calls[0][1]).toMatchObject({ targetRef: "-1003000000001" });
  });
  it.each(["automation_off", "route_changed", "credential_changed", "channel_unavailable", "credential_unavailable", "route_not_selected", "route_revalidation_failed"])(
    "revalidation %s => no external call, outcome delivery_failed", async (verdict) => {
      const calls: string[] = [];
      const seen: string[] = [];
      expect(await sendTemporarySportsPost(client(calls, verdict), target, "channel-token", post(), (o) => seen.push(o), binding)).toBe(false);
      expect(mocks.publish).not.toHaveBeenCalled();
      expect(seen).toEqual(["delivery_failed"]);
      expect(calls).toContain("finish_sports_auto_publish");
    });
  it("mode Off (emergency stop) is refused before any route call or send", async () => {
    const calls: string[] = [];
    await expect(sendTemporarySportsPost(client(calls, "ok", "off"), target, "channel-token", post(), undefined, binding)).rejects.toThrow("automation_off");
    expect(calls).not.toContain("revalidate_route_send");
    expect(mocks.publish).not.toHaveBeenCalled();
  });
  it("multi-channel P3c: a Discord fan-out destination is sent with the Discord adapter; legacy callers stay Telegram", async () => {
    expect(await sendTemporarySportsPost(client([], "ok"), { ...target, kind: "discord" }, "discord-token", post(), undefined, binding)).toBe(true);
    expect(await sendTemporarySportsPost(client([], "ok"), target, "legacy-token", post())).toBe(true);
    expect(mocks.kinds).toEqual(["discord", "telegram"]);
  });
  it("multi-channel P3c: an unauthorized send reports E1 (D3) before the finish; a refused revalidation reports nothing", async () => {
    mocks.publish.mockResolvedValue({ ok: false, code: "unauthorized", retryable: false });
    const calls: string[] = [];
    expect(await sendTemporarySportsPost(client(calls, "ok"), target, "channel-token", post(), undefined, binding)).toBe(false);
    expect(calls.indexOf("report_channel_failure")).toBeGreaterThan(-1);
    expect(calls.indexOf("report_channel_failure")).toBeLessThan(calls.indexOf("finish_sports_auto_publish"));
    const refused: string[] = [];
    expect(await sendTemporarySportsPost(client(refused, "channel_unavailable"), target, "channel-token", post(), undefined, binding)).toBe(false);
    expect(refused).not.toContain("report_channel_failure");
  });
  it("legacy run (no binding) performs no route revalidation call: behaviour unchanged", async () => {
    const calls: string[] = [];
    expect(await sendTemporarySportsPost(client(calls, "ok"), target, "legacy-token", post())).toBe(true);
    expect(calls).not.toContain("revalidate_route_send");
  });
});
