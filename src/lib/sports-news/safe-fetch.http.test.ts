import { EventEmitter } from "node:events";

import { beforeEach, describe, expect, it, vi } from "vitest";

import { classifyFeedFailure } from "./feeds";

type Scenario = { status?: number; chunks?: string[]; never?: boolean };
const h = vi.hoisted(() => ({ scenario: { status: 200, chunks: ["<rss/>"] } as { status?: number; chunks?: string[]; never?: boolean }, calls: [] as string[] }));

vi.mock("node:https", () => ({
  request: (url: URL, _options: unknown, onResponse: (res: unknown) => void) => {
    h.calls.push(url.href);
    const req = new EventEmitter() as EventEmitter & { end: () => void; destroy: () => void };
    req.destroy = () => undefined;
    req.end = () => {
      if (h.scenario.never) return;
      const res = new EventEmitter() as EventEmitter & { statusCode: number; resume: () => void; destroy: () => void };
      res.statusCode = h.scenario.status ?? 200;
      res.resume = () => undefined;
      res.destroy = () => undefined;
      queueMicrotask(() => {
        onResponse(res);
        for (const chunk of h.scenario.chunks ?? []) res.emit("data", Buffer.from(chunk));
        res.emit("end");
      });
    };
    return req;
  },
}));

import { guardedFetchText } from "./safe-fetch";

const set = (scenario: Scenario) => { h.scenario = { status: 200, chunks: [], ...scenario }; };

describe("guardedFetchText transport limits (mocked https, no network)", () => {
  beforeEach(() => { h.calls.length = 0; });

  it("returns the body of a 200 response", async () => {
    set({ chunks: ["<rss>", "</rss>"] });
    await expect(guardedFetchText("https://feed.example.com/f.xml", 1000)).resolves.toBe("<rss></rss>");
  });
  it.each([301, 302, 307, 308])("never follows a %i redirect (exactly one request, failure)", async (status) => {
    set({ status, chunks: [] });
    await expect(guardedFetchText("https://feed.example.com/f.xml", 1000)).rejects.toThrow("sports_feed_unavailable");
    expect(h.calls).toEqual(["https://feed.example.com/f.xml"]);
  });
  it("fails a 404/500 response", async () => {
    set({ status: 500 });
    await expect(guardedFetchText("https://feed.example.com/f.xml", 1000)).rejects.toThrow("sports_feed_unavailable");
  });
  it("enforces the byte cap across chunks and maps to too_large", async () => {
    set({ chunks: ["x".repeat(600), "x".repeat(600)] });
    const error = await guardedFetchText("https://feed.example.com/f.xml", 1000).catch((e) => e);
    expect(error).toBeInstanceOf(Error);
    expect(classifyFeedFailure(error)).toBe("too_large");
  });
  it("times out a response that never arrives and maps to timeout", async () => {
    set({ never: true });
    const error = await guardedFetchText("https://feed.example.com/f.xml", 1000, 30).catch((e) => e);
    expect(classifyFeedFailure(error)).toBe("timeout");
  });
});
