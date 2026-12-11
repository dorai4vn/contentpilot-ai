import "server-only";
import { lookup as dnsLookup } from "node:dns/promises";
import { isIP } from "node:net";
import https from "node:https";
import { Readable, Transform } from "node:stream";
import { isPrivateAddress } from "../sports-news/image-acquisition";

/**
 * CP06 isolated fetch for image acquisition: a `fetch`-compatible function (plug into FN12 `acquireSourceImage({ fetchImpl })`; FN12 is unmodified
 * and keeps its own manual-redirect loop, so EVERY hop passes through here again). Differences from FN12's resolve-then-fetch:
 *  - the address is validated INSIDE the socket's connect-time `lookup`, and the socket connects to exactly that validated address
 *    (no second resolution => no DNS-rebinding window between check and connect);
 *  - strict HTTPS, default port, no credentials, no IP literals; no redirects followed here; shared + per-request deadlines and streamed byte caps.
 * Limits: byte/deadline/address only; decode, pixel and MIME checks live in process.ts + the DB. Tested with injected request/resolver doubles, NOT a live TLS peer.
 */
export type Resolve = (hostname: string) => Promise<{ address: string; family: number }[]>;
const defaultResolve: Resolve = (h) => dnsLookup(h, { all: true });

export function guardedLookup(resolve: Resolve = defaultResolve) {
  return (hostname: string, options: { all?: boolean }, cb: (err: Error | null, address?: unknown, family?: number) => void) => {
    resolve(hostname).then((list) => {
      // invalid resolver output (non-IP, family mismatch) fails closed, like a private address
      if (!Array.isArray(list) || list.length === 0 || list.some((a) => typeof a?.address !== "string" || isIP(a.address) !== a.family || isPrivateAddress(a.address))) return cb(new Error("unsafe_address"));
      return options.all ? cb(null, list.map((a) => ({ address: a.address, family: a.family }))) : cb(null, list[0].address, list[0].family);
    }, () => cb(new Error("dns_failed")));
  };
}

export function assertSafeImageUrl(url: URL): void {
  const h = url.hostname;
  if (url.protocol !== "https:" || url.port || url.username || url.password || /^[\d.]+$/.test(h) || h.includes(":") || h === "localhost" || h.endsWith(".local") || h.endsWith(".internal")) {
    throw new Error("unsafe_url");
  }
}

/**
 * Bounds: images <= maxImageBytes (approved original cap, 2 MB), non-image bodies (article HTML) <= maxHtmlBytes, chosen from the response
 * content-type. `totalBudgetMs` is ONE shared deadline for every request made through this fetch instance (create one per acquisition, 90 s per
 * the design); `deadlineMs` bounds each request. Compressed bodies are refused (identity only), so the byte cap is the real decoded size.
 */
export function createPinnedFetch(opts: { resolve?: Resolve; maxImageBytes?: number; maxHtmlBytes?: number; deadlineMs?: number; totalBudgetMs?: number; request?: typeof https.request; now?: () => number } = {}): typeof fetch {
  const { resolve, maxImageBytes = 2_000_000, maxHtmlBytes = 2_000_000, deadlineMs = 8000, totalBudgetMs = 90_000, request = https.request, now = Date.now } = opts;
  const budgetEnd = now() + totalBudgetMs;
  return (async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(input instanceof Request ? input.url : String(input));
    assertSafeImageUrl(url);
    const signal = init?.signal;
    if (signal?.aborted) throw new Error("aborted");
    const remaining = budgetEnd - now();
    if (remaining <= 0) throw new Error("deadline");
    return new Promise<Response>((ok, fail) => {
      const headers0 = Object.fromEntries(new Headers(init?.headers));
      headers0["accept-encoding"] = "identity";
      const req = request(url, { method: "GET", agent: false, lookup: guardedLookup(resolve) as never, headers: headers0 }, (res) => {
        const headers = new Headers();
        for (const [k, v] of Object.entries(res.headers)) if (typeof v === "string") headers.set(k, v);
        const status = res.statusCode ?? 502;
        const redirect = status >= 300 && status < 400;
        const enc = (headers.get("content-encoding") ?? "identity").toLowerCase();
        if (!redirect && enc !== "identity") { req.destroy(); return fail(new Error("unsupported_encoding")); }
        const cap = headers.get("content-type")?.toLowerCase().startsWith("image/") ? maxImageBytes : maxHtmlBytes;
        if (Number(headers.get("content-length") ?? 0) > cap) { req.destroy(); return fail(new Error("too_large")); }
        if (redirect) { res.resume(); res.destroy(); return ok(new Response(null, { status, headers })); } // redirect bodies are never read
        let seen = 0;
        const limit = new Transform({ transform(chunk, _e, next) { seen += chunk.length; next(seen > cap ? new Error("too_large") : null, chunk); } });
        res.on("error", (e) => limit.destroy(e));
        res.on("close", () => { if (!res.complete) limit.destroy(new Error("truncated")); }); // connection dropped / deadline mid-body
        limit.on("close", () => req.destroy()); // consumer cancelled or finished: release the socket
        ok(new Response(Readable.toWeb(res.pipe(limit)) as ReadableStream, { status, headers }));
      });
      const onAbort = () => req.destroy(new Error("aborted"));
      const timer = setTimeout(() => req.destroy(new Error("deadline")), Math.min(deadlineMs, remaining));
      req.on("close", () => { clearTimeout(timer); signal?.removeEventListener("abort", onAbort); });
      req.on("error", fail);
      signal?.addEventListener("abort", onAbort, { once: true });
      req.end();
    });
  }) as typeof fetch;
}
