import { randomBytes } from "node:crypto";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const rpc = vi.hoisted(() => vi.fn());
const from = vi.hoisted(() => vi.fn());
vi.mock("server-only", () => ({}));
vi.mock("@/lib/supabase/server", () => ({ createClient: async () => ({ rpc, from }) }));
const health = vi.hoisted(() => vi.fn());
vi.mock("./health", () => ({ checkChannelHealth: health }));

import { decryptCredential } from "./crypto";
import { runChannelHealthCheck, saveChannelCredential, toChannelWriteError } from "./queries";

const WS = "w", HUB = "h", CH = "c";
const TOKEN = "123456:ABC-secret";

beforeEach(() => { vi.clearAllMocks(); process.env.CHANNEL_CREDENTIAL_KEY = randomBytes(32).toString("base64"); });
afterEach(() => { delete process.env.CHANNEL_CREDENTIAL_KEY; });

describe("saveChannelCredential", () => {
  it("encrypts on the server and sends ciphertext only to the database", async () => {
    rpc.mockImplementation(async (name: string) => (name === "next_credential_version" ? { data: 1, error: null } : { data: null, error: null }));
    expect(await saveChannelCredential(WS, HUB, CH, TOKEN)).toEqual({ version: 1 });
    const store = rpc.mock.calls.find((c) => c[0] === "store_channel_credential")![1];
    expect(JSON.stringify(store)).not.toContain("ABC-secret");
    expect(decryptCredential(store.p_ciphertext, { workspaceId: WS, hubId: HUB, channelId: CH, version: 1 })).toBe(TOKEN);
  });
  it("fails closed without a key: nothing is stored", async () => {
    delete process.env.CHANNEL_CREDENTIAL_KEY;
    rpc.mockResolvedValue({ data: 1, error: null });
    expect(await saveChannelCredential(WS, HUB, CH, TOKEN)).toEqual({ error: "key_missing" });
    expect(rpc.mock.calls.some((c) => c[0] === "store_channel_credential")).toBe(false);
  });
  it("propagates database denial (no HUB grant) without touching crypto/store", async () => {
    rpc.mockResolvedValue({ data: null, error: { code: "42501", message: "Not allowed" } });
    expect(await saveChannelCredential(WS, HUB, CH, TOKEN)).toEqual({ error: "forbidden" });
    expect(rpc).toHaveBeenCalledTimes(1);
  });
});

describe("runChannelHealthCheck", () => {
  const chain = (row: unknown) => ({ select: () => ({ eq: () => ({ eq: () => ({ eq: () => ({ maybeSingle: async () => ({ data: row, error: null }) }) }) }) }) });
  it("decrypts only inside the call, runs the read-only check and records only safe fields", async () => {
    const { encryptCredential } = await import("./crypto");
    const sealed = encryptCredential(TOKEN, { workspaceId: WS, hubId: HUB, channelId: CH, version: 2 });
    from.mockReturnValue(chain({ platform: "telegram", target_ref: "-1001234567", status: "active", last_health_at: null }));
    rpc.mockImplementation(async (name: string) => name === "read_channel_credential_ciphertext"
      ? { data: [{ version: 2, key_id: sealed.keyId, ciphertext: sealed.ciphertext }], error: null } : { data: null, error: null });
    health.mockResolvedValue({ health: "ok", code: null, identity: "ok", target: "ok", publishPermission: "unverified" });
    const r = await runChannelHealthCheck(WS, HUB, CH);
    expect(r.result?.health).toBe("ok");
    expect(health).toHaveBeenCalledWith(expect.objectContaining({ token: TOKEN, platform: "telegram" }));
    const rec = rpc.mock.calls.find((c) => c[0] === "record_channel_health")![1];
    expect(rec.p_credential_version).toBe(2);
    expect(JSON.stringify(rec)).not.toContain("ABC-secret");
    expect(JSON.stringify(r)).not.toContain("ABC-secret");
  });
  it("FB3: a Facebook check gets the Meta app (debug_token) only when it is configured", async () => {
    const { encryptCredential } = await import("./crypto");
    const sealed = encryptCredential(TOKEN, { workspaceId: WS, hubId: HUB, channelId: CH, version: 1 });
    from.mockReturnValue(chain({ platform: "facebook", target_ref: "100000000001", status: "active", last_health_at: null }));
    rpc.mockImplementation(async (name: string) => name === "read_channel_credential_ciphertext"
      ? { data: [{ version: 1, key_id: sealed.keyId, ciphertext: sealed.ciphertext }], error: null } : { data: null, error: null });
    health.mockResolvedValue({ health: "ok", code: null, identity: "ok", target: "ok", publishPermission: "indicated" });
    const env = { FACEBOOK_APP_ID: "1234567890", FACEBOOK_APP_SECRET: "s".repeat(32), NEXT_PUBLIC_SITE_URL: "https://app.example.com" };
    Object.assign(process.env, env);
    try {
      await runChannelHealthCheck(WS, HUB, CH);
      expect(health).toHaveBeenLastCalledWith(expect.objectContaining({ facebookApp: { appId: env.FACEBOOK_APP_ID, appSecret: env.FACEBOOK_APP_SECRET } }));
      expect(rpc.mock.calls.find((c) => c[0] === "record_channel_health")![1].p_publish).toBe("indicated");
    } finally { for (const k of Object.keys(env)) delete process.env[k]; }
    from.mockReturnValue(chain({ platform: "facebook", target_ref: "100000000001", status: "active", last_health_at: null, publish_permission: "indicated" }));
    health.mockResolvedValue({ health: "ok", code: null, identity: "ok", target: "ok", publishPermission: "unverified" });
    await runChannelHealthCheck(WS, HUB, CH);
    expect(health).toHaveBeenLastCalledWith(expect.objectContaining({ facebookApp: undefined }));
    const pub = () => rpc.mock.calls.filter((c) => c[0] === "record_channel_health").at(-1)![1].p_publish;
    expect(pub()).toBe("indicated"); // undecided check keeps the stored permission
    health.mockResolvedValue({ health: "failing", code: "unauthorized", identity: "failed", target: "failed", publishPermission: "unverified" });
    await runChannelHealthCheck(WS, HUB, CH);
    expect(pub()).toBe("unverified"); // a failing token does not keep it
  });
  it("applies a cooldown and does not decrypt for a revoked/absent credential", async () => {
    from.mockReturnValue(chain({ platform: "telegram", target_ref: "-1001234567", status: "active", last_health_at: new Date().toISOString() }));
    expect(await runChannelHealthCheck(WS, HUB, CH)).toEqual({ error: "cooldown" });
    from.mockReturnValue(chain({ platform: "telegram", target_ref: "-1001234567", status: "active", last_health_at: null }));
    rpc.mockResolvedValue({ data: [], error: null });
    expect(await runChannelHealthCheck(WS, HUB, CH)).toEqual({ error: "not_found" });
    expect(health).not.toHaveBeenCalled();
  });
});

describe("stale health result", () => {
  it("maps a database version conflict to a safe 'conflict' and returns no result", async () => {
    const { encryptCredential } = await import("./crypto");
    const sealed = encryptCredential(TOKEN, { workspaceId: WS, hubId: HUB, channelId: CH, version: 2 });
    const row = { platform: "telegram", target_ref: "-1001234567", status: "active", last_health_at: null };
    from.mockReturnValue({ select: () => ({ eq: () => ({ eq: () => ({ eq: () => ({ maybeSingle: async () => ({ data: row, error: null }) }) }) }) }) });
    rpc.mockImplementation(async (name: string) => name === "read_channel_credential_ciphertext"
      ? { data: [{ version: 2, key_id: sealed.keyId, ciphertext: sealed.ciphertext }], error: null }
      : { data: null, error: { code: "40001", message: "Stale health result" } });
    health.mockResolvedValue({ health: "ok", code: null, identity: "ok", target: "ok", publishPermission: "unverified" });
    expect(await runChannelHealthCheck(WS, HUB, CH)).toEqual({ error: "conflict" });
  });
});

describe("error mapping", () => {
  it("maps database codes to safe categories", () => {
    expect(toChannelWriteError({ code: "42501" })).toBe("forbidden");
    expect(toChannelWriteError({ code: "CP404" })).toBe("not_found");
    expect(toChannelWriteError({ code: "22023" })).toBe("invalid");
    expect(toChannelWriteError({ code: "XX000" })).toBe("failed");
    expect(toChannelWriteError(null)).toBe("failed");
  });
});
