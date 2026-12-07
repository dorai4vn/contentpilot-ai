import { describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
import { ALLOWED_ORIGINS, checkChannelHealth, MAX_HEALTH_REQUESTS } from "./health";

const TG = "123456:ABC_def-ghi";
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status });

function mock(handler: (url: string) => Response | Promise<Response>) {
  const calls: { url: string; init: RequestInit }[] = [];
  const fn = vi.fn(async (url: string, init: RequestInit) => { calls.push({ url, init }); return handler(url); });
  return { fn, calls };
}
/** The hard guarantee of this milestone: no send/post/edit call of any kind, only read-only GETs on allowed origins. */
function assertReadOnly(calls: { url: string; init: RequestInit }[]) {
  expect(calls.length).toBeLessThanOrEqual(MAX_HEALTH_REQUESTS);
  for (const c of calls) {
    expect(c.init.method).toBe("GET");
    expect(c.init.redirect).toBe("error");
    expect(c.init.signal).toBeDefined();
    expect(c.init.body).toBeUndefined();
    expect(ALLOWED_ORIGINS as readonly string[]).toContain(new URL(c.url).origin);
    expect(c.url).not.toMatch(/send|post|photo|messages$|feed|forward|copy|delete|edit/i);
  }
}

describe("channel health check", () => {
  it("telegram: identity + target + admin rights, zero send calls", async () => {
    const m = mock((url) => url.includes("getMe") ? json({ ok: true, result: { id: 42 } })
      : url.includes("getChatMember") ? json({ ok: true, result: { status: "administrator", can_post_messages: true } }) : json({ ok: true, result: { id: -100123456 } }));
    const r = await checkChannelHealth({ platform: "telegram", targetRef: "-1001234567", token: TG }, m.fn);
    expect(r).toEqual({ health: "ok", code: null, identity: "ok", target: "ok", publishPermission: "indicated" });
    expect(m.calls.map((c) => new URL(c.url).pathname.split("/").pop())).toEqual(["getMe", "getChat", "getChatMember"]);
    assertReadOnly(m.calls);
  });
  it("telegram: a plain member is flagged and rights stay distinct from identity", async () => {
    const m = mock((url) => url.includes("getMe") ? json({ ok: true, result: { id: 42 } })
      : url.includes("getChatMember") ? json({ ok: true, result: { status: "member" } }) : json({ ok: true, result: {} }));
    const r = await checkChannelHealth({ platform: "telegram", targetRef: "-1001234567", token: TG }, m.fn);
    expect(r).toMatchObject({ identity: "ok", target: "ok", publishPermission: "denied", health: "degraded", code: "publish_not_permitted" });
    assertReadOnly(m.calls);
  });
  it("telegram: bad token stops after one request; maps to a safe code", async () => {
    const m = mock(() => json({ ok: false, description: "Unauthorized secret detail" }, 401));
    const r = await checkChannelHealth({ platform: "telegram", targetRef: "-1001234567", token: TG }, m.fn);
    expect(r).toMatchObject({ health: "failing", code: "unauthorized", identity: "failed" });
    expect(JSON.stringify(r)).not.toContain("secret detail");
    expect(m.calls).toHaveLength(1);
  });
  it("discord: identity + channel read, publish permission unverified", async () => {
    const m = mock((url) => url.endsWith("/users/@me") ? json({ id: "9", bot: true }) : json({ id: "123456789012" }));
    const r = await checkChannelHealth({ platform: "discord", targetRef: "123456789012", token: "dc-token" }, m.fn);
    expect(r).toEqual({ health: "ok", code: null, identity: "ok", target: "ok", publishPermission: "unverified" });
    expect(m.calls[0].init.headers).toEqual({ authorization: "Bot dc-token" });
    assertReadOnly(m.calls);
  });
  it("discord: missing channel access is reported as target failure, identity ok", async () => {
    const m = mock((url) => url.endsWith("/users/@me") ? json({ id: "9" }) : json({ message: "Missing Access" }, 403));
    const r = await checkChannelHealth({ platform: "discord", targetRef: "123456789012", token: "dc-token" }, m.fn);
    expect(r).toMatchObject({ identity: "ok", target: "failed", code: "target_forbidden" });
  });
  it("facebook: reads the Page only; publish permission/App Review stay unverified; token only in the header", async () => {
    const m = mock(() => json({ id: "100000000001", name: "Page" }));
    const r = await checkChannelHealth({ platform: "facebook", targetRef: "100000000001", token: "fb-token", graphVersion: "v25.0" }, m.fn);
    expect(r).toEqual({ health: "ok", code: null, identity: "ok", target: "ok", publishPermission: "unverified" });
    expect(m.calls[0].url).toBe("https://graph.facebook.com/v25.0/100000000001?fields=id,name");
    expect(m.calls[0].url).not.toContain("fb-token");
    assertReadOnly(m.calls);
  });
  it("facebook: invalid version falls back to the default, never to user-controlled path", async () => {
    const m = mock(() => json({ id: "100000000001" }));
    await checkChannelHealth({ platform: "facebook", targetRef: "100000000001", token: "t", graphVersion: "../evil" }, m.fn);
    expect(m.calls[0].url.startsWith("https://graph.facebook.com/v25.0/")).toBe(true);
  });
  it("network failure, redirect refusal and oversized bodies return safe codes, never throw", async () => {
    const boom = mock(() => { throw new Error("secret-token-in-error https://x"); });
    const r = await checkChannelHealth({ platform: "discord", targetRef: "123456789012", token: "dc-token" }, boom.fn);
    expect(r.code).toBe("network_error");
    expect(JSON.stringify(r)).not.toContain("secret");
    const big = mock(() => new Response("x".repeat(70_000), { status: 200 }));
    expect((await checkChannelHealth({ platform: "facebook", targetRef: "100000000001", token: "t" }, big.fn)).code).toBe("unexpected_response");
  });
  it("rejects malformed targets/tokens without any request", async () => {
    const m = mock(() => json({}));
    expect((await checkChannelHealth({ platform: "telegram", targetRef: "@name", token: TG }, m.fn)).code).toBe("invalid_credential");
    expect((await checkChannelHealth({ platform: "discord", targetRef: "123456789012", token: "a/b" }, m.fn)).code).toBe("invalid_credential");
    expect(m.fn).not.toHaveBeenCalled();
  });
});
