import { describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
import { assertSafeImageUrl, createPinnedFetch, guardedLookup } from "./safe-image-fetch";

const run = (resolve: Parameters<typeof guardedLookup>[0], all = false) =>
  new Promise<{ err: Error | null; address?: unknown }>((done) => guardedLookup(resolve)("img.example.test", { all }, (err, address) => done({ err, address })));

describe("connect-time guarded lookup", () => {
  it("returns the validated public address for the socket to connect to", async () => {
    const r = await run(async () => [{ address: "93.184.216.34", family: 4 }]);
    expect(r.err).toBeNull();
    expect(r.address).toBe("93.184.216.34");
    expect((await run(async () => [{ address: "93.184.216.34", family: 4 }], true)).address).toEqual([{ address: "93.184.216.34", family: 4 }]);
  });
  it.each(["127.0.0.1", "10.0.0.5", "169.254.169.254", "::1", "fd00::1", "::ffff:10.0.0.1", "::ffff:7f00:1", "100.64.0.1", "192.0.0.1", "64:ff9b::a00:1", "2002:7f00:1::", "ff02::1", "fe80::1", "0.0.0.0", "255.255.255.255", "240.0.0.1"])("rejects private/loopback/link-local %s", async (address) => {
    expect((await run(async () => [{ address, family: address.includes(":") ? 6 : 4 }])).err?.message).toBe("unsafe_address");
  });
  it("rejects a mixed public+private answer and empty/failed DNS", async () => {
    expect((await run(async () => [{ address: "93.184.216.34", family: 4 }, { address: "10.0.0.1", family: 4 }])).err?.message).toBe("unsafe_address");
    expect((await run(async () => [])).err?.message).toBe("unsafe_address");
    expect((await run(async () => { throw new Error("x"); })).err?.message).toBe("dns_failed");
  });
  it("validates every connection attempt (rebinding: public first, private second)", async () => {
    let n = 0;
    const resolve = async () => [{ address: n++ === 0 ? "93.184.216.34" : "127.0.0.1", family: 4 }];
    expect((await run(resolve)).err).toBeNull();
    expect((await run(resolve)).err?.message).toBe("unsafe_address");
  });
});

describe("url + request gate (no network)", () => {
  it.each(["http://a.example.test/x.jpg", "https://u:p@a.example.test/x.jpg", "https://a.example.test:8443/x.jpg", "https://127.0.0.1/x.jpg", "https://[::1]/x.jpg", "https://localhost/x.jpg", "https://db.internal/x.jpg"])("refuses %s before any socket", async (u) => {
    expect(() => assertSafeImageUrl(new URL(u))).toThrow("unsafe_url");
    const request = vi.fn();
    await expect(createPinnedFetch({ request: request as never })(u)).rejects.toThrow("unsafe_url");
    expect(request).not.toHaveBeenCalled();
  });
  it("passes the guarded lookup to the socket, never follows redirects and disables the agent pool", async () => {
    const request = vi.fn((_u: URL, o: { lookup: unknown; agent: unknown }, cb: (r: unknown) => void) => {
      const handlers: Record<string, () => void> = {};
      queueMicrotask(() => cb({ statusCode: 302, headers: { location: "https://elsewhere.example.test/" }, resume() {}, destroy() {}, on() {}, pipe() {} }));
      return { on: (e: string, h: () => void) => { handlers[e] = h; }, end() {}, destroy() {} };
    });
    const res = await createPinnedFetch({ request: request as never })("https://img.example.test/a.jpg", { redirect: "manual" });
    expect(res.status).toBe(302);
    expect(res.headers.get("location")).toBe("https://elsewhere.example.test/");
    expect(request.mock.calls[0][1]).toMatchObject({ agent: false, lookup: expect.any(Function) });
    expect(request).toHaveBeenCalledTimes(1);
  });
});

describe("resolver output validation", () => {
  it.each([["not-an-ip", 4], ["93.184.216.34", 6], ["", 4]])("fails closed on invalid answer %s family %s", async (address, family) => {
    expect((await run(async () => [{ address, family }])).err?.message).toBe("unsafe_address");
  });
});

describe("request lifecycle (injected request double; not a live TLS peer)", () => {
  const fake = (res: Record<string, unknown> | null, opts: { onDestroy?: (e?: Error) => void } = {}) => {
    const listeners: Record<string, ((...a: unknown[]) => void)[]> = {};
    const req = { on: (e: string, h: (...a: unknown[]) => void) => { (listeners[e] ??= []).push(h); return req; }, end() {}, destroy(e?: Error) { opts.onDestroy?.(e); if (e) listeners.error?.forEach((h) => h(e)); listeners.close?.forEach((h) => h()); } };
    const request = vi.fn((_u: URL, o: unknown, cb: (r: unknown) => void) => { void o; if (res) queueMicrotask(() => cb(res)); return req; });
    return { request, req };
  };
  const body = (headers: Record<string, string>) => ({ statusCode: 200, headers, resume() {}, destroy() {}, on() {}, once() {}, pipe: (t: unknown) => t, complete: true });
  it("refuses an already-aborted signal before any socket", async () => {
    const { request } = fake(null);
    const c = new AbortController(); c.abort();
    await expect(createPinnedFetch({ request: request as never })("https://img.example.test/a.jpg", { signal: c.signal })).rejects.toThrow("aborted");
    expect(request).not.toHaveBeenCalled();
  });
  it("requests identity encoding, refuses compressed responses and oversize image / html by content-type", async () => {
    let sent: Record<string, string> = {};
    const enc = fake(body({ "content-type": "image/jpeg", "content-encoding": "gzip" }));
    enc.request.mockImplementationOnce(((_u: URL, o: { headers: Record<string, string> }, cb: (r: unknown) => void) => { sent = o.headers; queueMicrotask(() => cb(body({ "content-type": "image/jpeg", "content-encoding": "gzip" }))); return enc.req; }) as never);
    await expect(createPinnedFetch({ request: enc.request as never })("https://img.example.test/a.jpg")).rejects.toThrow("unsupported_encoding");
    expect(sent["accept-encoding"]).toBe("identity");
    const big = fake(body({ "content-type": "image/jpeg", "content-length": "2000001" }));
    await expect(createPinnedFetch({ request: big.request as never })("https://img.example.test/a.jpg")).rejects.toThrow("too_large");
    const html = fake(body({ "content-type": "text/html", "content-length": "1500" }));
    await expect(createPinnedFetch({ request: html.request as never, maxHtmlBytes: 1000 })("https://img.example.test/p")).rejects.toThrow("too_large");
  });
  it("applies ONE shared deadline across requests", async () => {
    let t = 0;
    const { request } = fake(body({ "content-type": "text/html" }));
    const f = createPinnedFetch({ request: request as never, totalBudgetMs: 1000, now: () => t });
    t = 1001;
    await expect(f("https://img.example.test/p")).rejects.toThrow("deadline");
    expect(request).not.toHaveBeenCalled();
  });
  it("removes the abort listener when the request closes", async () => {
    const c = new AbortController();
    const spy = vi.spyOn(c.signal, "removeEventListener");
    const { request, req } = fake({ statusCode: 302, headers: { location: "https://e.example.test/" }, resume() {}, destroy() {}, on() {}, pipe() {} });
    await createPinnedFetch({ request: request as never })("https://img.example.test/a.jpg", { signal: c.signal });
    req.destroy();
    expect(spy).toHaveBeenCalledWith("abort", expect.any(Function));
  });
});

describe("TLS verification is never relaxed (offline, injected request)", () => {
  it("passes the URL (hostname => SNI + cert check) and no rejectUnauthorized/checkServerIdentity/ca override", async () => {
    const seen: { url?: URL; opts?: Record<string, unknown> } = {};
    const request = vi.fn((u: URL, o: Record<string, unknown>, cb: (r: unknown) => void) => {
      seen.url = u; seen.opts = o;
      queueMicrotask(() => cb({ statusCode: 302, headers: {}, resume() {}, destroy() {}, on() {}, pipe() {} }));
      return { on() {}, end() {}, destroy() {} };
    });
    await createPinnedFetch({ request: request as never })("https://img.example.test/a.jpg");
    expect(seen.url?.hostname).toBe("img.example.test");
    for (const k of ["rejectUnauthorized", "checkServerIdentity", "ca", "servername", "secureContext", "minVersion"]) expect(seen.opts).not.toHaveProperty(k);
  });
});
