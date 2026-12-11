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
  it.each(["127.0.0.1", "10.0.0.5", "169.254.169.254", "::1", "fd00::1", "::ffff:10.0.0.1"])("rejects private/loopback/link-local %s", async (address) => {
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
      queueMicrotask(() => cb({ statusCode: 302, headers: { location: "https://elsewhere.example.test/" }, resume() {}, on() {}, pipe() {} }));
      return { on: (e: string, h: () => void) => { handlers[e] = h; }, end() {}, destroy() {} };
    });
    const res = await createPinnedFetch({ request: request as never })("https://img.example.test/a.jpg", { redirect: "manual" });
    expect(res.status).toBe(302);
    expect(res.headers.get("location")).toBe("https://elsewhere.example.test/");
    expect(request.mock.calls[0][1]).toMatchObject({ agent: false, lookup: expect.any(Function) });
    expect(request).toHaveBeenCalledTimes(1);
  });
});
