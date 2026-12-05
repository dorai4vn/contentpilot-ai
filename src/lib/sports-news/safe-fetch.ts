import { lookup as dnsLookup } from "node:dns";
import { request } from "node:https";

import { isPrivateAddress, validateSourceUrl } from "./source-url";

/**
 * CP02.1 SSRF-safe GET for user-added RSS sources. Defences, all enforced per request:
 *  - the URL is re-validated (https, no credentials/port, no IP literal, no internal suffix);
 *  - every address the hostname resolves to must be public: the check runs inside the socket's own `lookup`, so the
 *    address that is validated is the address that is connected to (no DNS-rebinding window);
 *  - redirects are never followed (any 3xx is a failure); body is size-capped and the request time-boxed.
 * Errors map onto the existing fixed failure codes (TypeError -> network, TimeoutError -> timeout, ...). No URL or
 * error text is ever put into a message.
 */
export type Resolver = (hostname: string, options: { all: true; verbatim: true }, cb: (error: Error | null, addresses: { address: string; family: number }[]) => void) => void;
export type GuardedLookup = (hostname: string, options: { all?: boolean }, cb: (error: Error | null, address?: unknown, family?: number) => void) => void;

export function createGuardedLookup(resolve: Resolver = dnsLookup as unknown as Resolver): GuardedLookup {
  return (hostname, options, cb) => {
    resolve(hostname, { all: true, verbatim: true }, (error, addresses) => {
      if (error || !addresses?.length) return cb(new TypeError("blocked_address"));
      if (addresses.some(({ address }) => isPrivateAddress(address))) return cb(new TypeError("blocked_address"));
      return options.all ? cb(null, addresses) : cb(null, addresses[0].address, addresses[0].family);
    });
  };
}

export async function guardedFetchText(
  rawUrl: string, maxBytes: number, timeoutMs = 8000, lookup: GuardedLookup = createGuardedLookup(),
): Promise<string> {
  const checked = validateSourceUrl(rawUrl);
  if (!checked.ok) throw new TypeError("blocked_url");
  const url = new URL(checked.url);
  return new Promise<string>((resolve, reject) => {
    const req = request(url, {
      method: "GET", lookup: lookup as never, timeout: timeoutMs, agent: false,
      headers: { accept: "application/rss+xml, application/xml, text/xml" },
    }, (res) => {
      const status = res.statusCode ?? 0;
      if (status < 200 || status > 299) { res.resume(); reject(new Error("sports_feed_unavailable")); return; }
      const chunks: Buffer[] = [];
      let bytes = 0;
      res.on("data", (chunk: Buffer) => {
        bytes += chunk.byteLength;
        if (bytes > maxBytes) { res.destroy(); reject(new Error("sports_feed_too_large")); return; }
        chunks.push(chunk);
      });
      res.on("end", () => resolve(Buffer.concat(chunks).toString("utf8")));
      res.on("error", () => reject(new TypeError("network")));
    });
    const timer = setTimeout(() => { const e = new Error("timeout"); e.name = "TimeoutError"; req.destroy(); reject(e); }, timeoutMs);
    req.on("timeout", () => { const e = new Error("timeout"); e.name = "TimeoutError"; req.destroy(); reject(e); });
    req.on("error", () => reject(new TypeError("network")));
    req.on("close", () => clearTimeout(timer));
    req.end();
  });
}
