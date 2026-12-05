import { describe, expect, it } from "vitest";

import { createGuardedLookup, guardedFetchText, type Resolver } from "./safe-fetch";

const resolving = (...addresses: string[]): Resolver => (_host, _opts, cb) => cb(null, addresses.map((address) => ({ address, family: address.includes(":") ? 6 : 4 })));
const call = (lookup: ReturnType<typeof createGuardedLookup>, all = false) => new Promise<{ error: Error | null; value: unknown }>((resolve) => lookup("feed.example.com", { all }, (error, value) => resolve({ error, value })));

describe("guarded DNS lookup (SSRF)", () => {
  it("passes public addresses (single and all form)", async () => {
    expect((await call(createGuardedLookup(resolving("93.184.216.34")))).value).toBe("93.184.216.34");
    expect((await call(createGuardedLookup(resolving("93.184.216.34")), true)).value).toEqual([{ address: "93.184.216.34", family: 4 }]);
  });
  it.each([["127.0.0.1"], ["10.0.0.7"], ["169.254.169.254"], ["::1"], ["fd00::1"], ["::ffff:192.168.0.1"]])("blocks a hostname resolving to %s", async (address) => {
    const { error } = await call(createGuardedLookup(resolving(address)));
    expect(error).toBeInstanceOf(TypeError);
  });
  it("blocks when ANY resolved address is private (mixed answer / rebinding)", async () => {
    expect((await call(createGuardedLookup(resolving("93.184.216.34", "10.0.0.1")), true)).error).toBeInstanceOf(TypeError);
  });
  it("fails closed on resolver error or empty answer", async () => {
    expect((await call(createGuardedLookup((_h, _o, cb) => cb(new Error("ENOTFOUND"), [])))).error).toBeInstanceOf(TypeError);
    expect((await call(createGuardedLookup(resolving()))).error).toBeInstanceOf(TypeError);
  });
});

describe("guardedFetchText", () => {
  it.each(["http://example.com/f.xml", "https://127.0.0.1/f.xml", "https://user:pw@example.com/f.xml", "https://localhost/f.xml", "https://example.com:8080/f.xml"])("rejects %s before any network I/O", async (url) => {
    await expect(guardedFetchText(url, 1000)).rejects.toBeInstanceOf(TypeError);
  });
  it("never connects to a private address even for a valid-looking host (no external fetch happens)", async () => {
    const lookup = createGuardedLookup(resolving("10.1.1.1"));
    await expect(guardedFetchText("https://feed.example.com/f.xml", 1000, 2000, lookup)).rejects.toBeInstanceOf(TypeError);
  });
});
