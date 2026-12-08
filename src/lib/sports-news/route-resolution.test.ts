import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
const mocks = vi.hoisted(() => ({ publish: vi.fn() }));
vi.mock("@/lib/publishing/registry", () => ({ getPublisher: () => ({ render: (s: unknown) => s, publish: mocks.publish }) }));
vi.mock("./photo-snapshot", () => ({ readSportsPhoto: async () => null, readSportsPhotoWithDigest: async () => null }));
vi.mock("@/lib/supabase/server", () => ({ AGENT_ACTOR_HEADER: "x-agent" }));

import { encryptCredential } from "@/lib/channels/crypto";
import { resolveDeliveryTokens, sendApproved, type Config } from "./delivery-worker";
import { resolveDeliveryRoute, revalidateRouteSend, telegramTargetId, type RouteBinding } from "./route-resolution";

const WS = "22222222-2222-4222-8222-222222222222";
const PROJECT = "33333333-3333-4333-8333-333333333333";
const HUB = "44444444-4444-4444-8444-444444444444";
const CH = "55555555-5555-4555-8555-555555555555";
const DEST = "66666666-6666-4666-8666-666666666666";
const LEGACY = "88888888-8888-4888-8888-888888888888";
const OTHER = "99999999-9999-4999-8999-999999999999";
const KEY = Buffer.alloc(32, 7).toString("base64");
const ENV = { CHANNEL_CREDENTIAL_KEY: KEY };
const config: Config = { workspaceId: WS, projectId: PROJECT, email: "w@example.com", password: "pw", threshold: 8, telegramDestinationId: LEGACY, tokens: { [OTHER]: "other-token" } };
const binding: RouteBinding = { routeVersion: 3, credentialVersion: 2, channelId: CH, destinationId: DEST, targetRef: "-1003000000001" };

function credentialRow(token = "123456:CHANNEL-SECRET") {
  const { ciphertext, keyId } = encryptCredential(token, { workspaceId: WS, hubId: HUB, channelId: CH, version: 2 }, ENV);
  return { route_version: 3, channel_id: CH, hub_id: HUB, destination_id: DEST, target_ref: "-1003000000001", credential_version: 2, key_id: keyId, ciphertext };
}
type Rpc = (name: string, args: Record<string, unknown>) => Promise<{ data: unknown; error: unknown }>;
const clientOf = (rpc: Rpc, extra: Record<string, unknown> = {}) => ({ rpc, ...extra }) as never;
const legacyRoute = { data: [{ route: "legacy", channel_id: null, version: 0 }], error: null };
const dynamicRoute = { data: [{ route: "dynamic", channel_id: CH, version: 3 }], error: null };

describe("resolveDeliveryRoute (CP04.1)", () => {
  it("legacy (default) reads no credential at all", async () => {
    const rpc = vi.fn(async () => legacyRoute);
    expect(await resolveDeliveryRoute(clientOf(rpc), config, ENV)).toEqual({ mode: "legacy" });
    expect(rpc).toHaveBeenCalledTimes(1);
  });
  it("dynamic decrypts only the selected channel credential and binds route/credential versions", async () => {
    const rpc = vi.fn(async (name: string) => name === "get_sports_delivery_route" ? dynamicRoute : { data: [credentialRow()], error: null });
    const route = await resolveDeliveryRoute(clientOf(rpc), config, ENV);
    expect(route).toEqual({ mode: "dynamic", token: "123456:CHANNEL-SECRET", binding });
    expect(telegramTargetId(route, LEGACY)).toBe(DEST);
    expect(telegramTargetId({ mode: "legacy" }, LEGACY)).toBe(LEGACY);
  });
  it.each([
    ["no credential row (revoked/disabled/archived/not eligible)", { data: [], error: null }, ENV, "sports_route_credential_unavailable"],
    ["credential RPC error", { data: null, error: { message: "x" } }, ENV, "sports_route_credential_unavailable"],
    ["missing master key", { data: [credentialRow()], error: null }, {}, "sports_route_credential_undecryptable"],
    ["wrong master key", { data: [credentialRow()], error: null }, { CHANNEL_CREDENTIAL_KEY: Buffer.alloc(32, 9).toString("base64") }, "sports_route_credential_undecryptable"],
    ["ciphertext bound to another version", { data: [{ ...credentialRow(), credential_version: 3 }], error: null }, ENV, "sports_route_credential_undecryptable"],
  ])("fails closed (no ENV/legacy fallback): %s", async (_label, credential, env, code) => {
    const rpc = vi.fn(async (name: string) => name === "get_sports_delivery_route" ? dynamicRoute : credential);
    await expect(resolveDeliveryRoute(clientOf(rpc), config, env as Record<string, string>)).rejects.toThrow(code);
  });
  it("an unreadable route fails closed instead of assuming legacy", async () => {
    await expect(resolveDeliveryRoute(clientOf(async () => ({ data: null, error: { message: "x" } })), config, ENV)).rejects.toThrow("sports_route_read_failed");
  });
});

describe("resolveDeliveryTokens (CP04.1)", () => {
  beforeEach(() => { vi.stubEnv("CHANNEL_CREDENTIAL_KEY", KEY); });
  afterEach(() => { vi.unstubAllEnvs(); });
  it("dynamic: only the channel token for its destination; the legacy Telegram destination and bot token are never used", async () => {
    const rpc = vi.fn(async (name: string) => name === "get_sports_delivery_route" ? dynamicRoute : { data: [credentialRow()], error: null });
    const from = vi.fn(() => { throw new Error("legacy destination lookup must not happen"); });
    const cfg = { ...config, tokens: { ...config.tokens, [LEGACY]: "legacy-env-token" } };
    const { tokens, route } = await resolveDeliveryTokens(clientOf(rpc, { from }), cfg, { botToken: "review-bot", chatId: "1" } as never);
    expect(tokens).toEqual({ [OTHER]: "other-token", [DEST]: "123456:CHANNEL-SECRET" });
    expect(route.mode).toBe("dynamic");
    expect(from).not.toHaveBeenCalled();
  });
  it("dynamic with an unavailable credential throws and never returns the legacy token", async () => {
    const rpc = vi.fn(async (name: string) => name === "get_sports_delivery_route" ? dynamicRoute : { data: [], error: null });
    await expect(resolveDeliveryTokens(clientOf(rpc), { ...config, tokens: { [LEGACY]: "legacy-env-token" } }, null as never)).rejects.toThrow("sports_route_credential_unavailable");
  });
});

describe("revalidateRouteSend (CP04.1)", () => {
  it("legacy run or another destination needs no call", async () => {
    const rpc = vi.fn();
    expect(await revalidateRouteSend(clientOf(rpc), WS, LEGACY, null)).toBe("ok");
    expect(await revalidateRouteSend(clientOf(rpc), WS, OTHER, binding)).toBe("ok");
    expect(rpc).not.toHaveBeenCalled();
  });
  it("passes the bound versions and returns the database verdict; error or odd value is a refusal", async () => {
    const rpc = vi.fn(async () => ({ data: "automation_off", error: null }));
    expect(await revalidateRouteSend(clientOf(rpc), WS, DEST, binding)).toBe("automation_off");
    expect(rpc).toHaveBeenCalledWith("revalidate_route_send", { p_workspace_id: WS, p_destination_id: DEST, p_route_version: 3, p_credential_version: 2 });
    expect(await revalidateRouteSend(clientOf(async () => ({ data: null, error: { message: "x" } })), WS, DEST, binding)).toBe("route_revalidation_failed");
    expect(await revalidateRouteSend(clientOf(async () => ({ data: "Bad Code!", error: null })), WS, DEST, binding)).toBe("route_revalidation_failed");
  });
});

describe("sendApproved on the dynamic route (CP04.1)", () => {
  const row = { id: "d1", destination_id: DEST, kind: "telegram", target_ref: "-1003000000001", idempotency_key: "k1", post_id: "p1", post_version: 1, title: "T", body: "B" };
  const finished: Array<{ err: unknown; ext: unknown }> = [];
  function client(verdict: string, delivery = row) {
    const chain: Record<string, unknown> = {};
    for (const m of ["select", "eq", "is"]) chain[m] = () => chain;
    chain.maybeSingle = async () => ({ data: null, error: null });
    return clientOf(async (name, args) => {
      if (name === "claim_social_deliveries") return { data: [delivery], error: null };
      if (name === "revalidate_route_send") return { data: verdict, error: null };
      if (name === "finish_social_delivery") { finished.push({ err: args.p_error_code, ext: args.p_external_id }); return { data: true, error: null }; }
      throw new Error(`unexpected rpc ${name}`);
    }, { from: () => chain });
  }
  beforeEach(() => { finished.length = 0; mocks.publish.mockReset(); mocks.publish.mockResolvedValue({ ok: true, externalId: "x1" }); });

  it("sends with the channel token and the claimed target only after the database revalidated the route", async () => {
    const result = await sendApproved(client("ok"), config, { [DEST]: "channel-token" }, binding);
    expect(result).toMatchObject({ claimed: 1, delivered: 1 });
    expect(mocks.publish).toHaveBeenCalledTimes(1);
    expect(mocks.publish.mock.calls[0][1]).toMatchObject({ targetRef: "-1003000000001", idempotencyKey: "k1" });
  });
  it.each(["automation_off", "route_changed", "credential_changed", "channel_unavailable", "credential_unavailable", "route_not_selected", "route_revalidation_failed"])(
    "refuses to send when revalidation says %s (stop / version / credential): no external call, safe code stored", async (verdict) => {
      const result = await sendApproved(client(verdict), config, { [DEST]: "channel-token" }, binding);
      expect(result).toMatchObject({ claimed: 1, delivered: 0, deliveryFailures: 1 });
      expect(mocks.publish).not.toHaveBeenCalled();
      expect(finished).toEqual([{ err: verdict, ext: null }]);
    });
  it("refuses a claimed row whose target differs from the bound channel target", async () => {
    await sendApproved(client("ok", { ...row, target_ref: "-1003999999999" }), config, { [DEST]: "channel-token" }, binding);
    expect(mocks.publish).not.toHaveBeenCalled();
    expect(finished).toEqual([{ err: "route_target_mismatch", ext: null }]);
  });
});

describe("telegramTargetId (CP04.1 adapter target)", () => {
  it("dynamic route targets only the channel destination; legacy keeps the configured one; no fallback when unset", () => {
    expect(telegramTargetId({ mode: "legacy" }, LEGACY)).toBe(LEGACY);
    expect(telegramTargetId({ mode: "legacy" }, undefined)).toBeUndefined();
    expect(telegramTargetId({ mode: "dynamic", token: "t", binding }, LEGACY)).toBe(binding.destinationId);
    expect(telegramTargetId({ mode: "dynamic", token: "t", binding }, undefined)).toBe(binding.destinationId);
  });
});
