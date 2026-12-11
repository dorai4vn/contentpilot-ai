import "server-only";
import { lookup as dnsLookup } from "node:dns/promises";
import https from "node:https";
import { Readable, Transform } from "node:stream";
import { isPrivateAddress } from "../sports-news/image-acquisition";

/**
 * CP06 isolated fetch for image acquisition: a `fetch`-compatible function (plug into FN12 `acquireSourceImage({ fetchImpl })`; FN12 is unmodified
 * and keeps its own manual-redirect loop, so EVERY hop passes through here again). Differences from FN12's resolve-then-fetch:
 *  - the address is validated INSIDE the socket's connect-time `lookup`, and the socket connects to exactly that validated address
 *    (no second resolution => no DNS-rebinding window between check and connect);
 *  - strict HTTPS, default port, no credentials, no IP literals; no redirects followed here; a hard total deadline and a streamed byte cap.
 * Limits: header-level only; pixel/MIME checks stay in FN12 + the DB (cv_image_blobs). Not exercised against a live TLS peer in tests.
 */
export type Resolve = (hostname: string) => Promise<{ address: string; family: number }[]>;
const defaultResolve: Resolve = (h) => dnsLookup(h, { all: true });

export function guardedLookup(resolve: Resolve = defaultResolve) {
  return (hostname: string, options: { all?: boolean }, cb: (err: Error | null, address?: unknown, family?: number) => void) => {
    resolve(hostname).then((list) => {
      if (list.length === 0 || list.some((a) => isPrivateAddress(a.address))) return cb(new Error("unsafe_address"));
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

export function createPinnedFetch(opts: { resolve?: Resolve; maxBytes?: number; deadlineMs?: number; request?: typeof https.request } = {}): typeof fetch {
  const { resolve, maxBytes = 5_000_000, deadlineMs = 8000, request = https.request } = opts;
  return (async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(input instanceof Request ? input.url : String(input));
    assertSafeImageUrl(url);
    return new Promise<Response>((ok, fail) => {
      const req = request(url, { method: "GET", agent: false, lookup: guardedLookup(resolve) as never, headers: Object.fromEntries(new Headers(init?.headers)) }, (res) => {
        const headers = new Headers();
        for (const [k, v] of Object.entries(res.headers)) if (typeof v === "string") headers.set(k, v);
        const status = res.statusCode ?? 502;
        if (Number(headers.get("content-length") ?? 0) > maxBytes) { req.destroy(); return fail(new Error("too_large")); }
        let seen = 0;
        const cap = new Transform({ transform(chunk, _e, next) { seen += chunk.length; next(seen > maxBytes ? new Error("too_large") : null, chunk); } });
        res.on("error", (e) => cap.destroy(e));
        const body = status >= 300 && status < 400 ? null : (Readable.toWeb(res.pipe(cap)) as ReadableStream);
        if (!body) res.resume();
        ok(new Response(body, { status, headers }));
      });
      const timer = setTimeout(() => req.destroy(new Error("deadline")), deadlineMs);
      req.on("close", () => clearTimeout(timer));
      req.on("error", fail);
      init?.signal?.addEventListener("abort", () => req.destroy(new Error("aborted")), { once: true });
      req.end();
    });
  }) as typeof fetch;
}
