import { isIP } from "node:net";

import { z } from "zod";

import { feedKey, sportsFeeds } from "./sources";

/** CP02.1: pure validation of a user-supplied RSS URL (no I/O). DNS/IP checks happen at fetch time (safe-fetch.ts). */
export const SOURCE_URL_MAX = 200;
const BLOCKED_SUFFIXES = ["localhost", "local", "internal", "lan", "home", "corp", "intranet", "onion", "arpa", "invalid"];

export type SourceUrlResult = { ok: true; url: string; key: string } | { ok: false; reason: "invalid" | "not_https" | "credentials" | "port" | "host" | "private_host" };

export function validateSourceUrl(raw: string): SourceUrlResult {
  const value = raw.trim();
  if (!value || value.length > SOURCE_URL_MAX || /\s/.test(value)) return { ok: false, reason: "invalid" };
  let url: URL;
  try { url = new URL(value); } catch { return { ok: false, reason: "invalid" }; }
  if (url.protocol !== "https:") return { ok: false, reason: "not_https" };
  if (url.username || url.password) return { ok: false, reason: "credentials" };
  if (url.port) return { ok: false, reason: "port" };
  const host = url.hostname.toLowerCase();
  // IP literals (v4/v6, incl. decimal/hex forms that WHATWG URL normalises to dotted quads) are never accepted.
  if (host.startsWith("[") || isIP(host) !== 0 || /^[0-9.]+$/.test(host)) return { ok: false, reason: "private_host" };
  if (!/^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$/.test(host) || !host.includes(".") || host.includes("..")) return { ok: false, reason: "host" };
  const tld = host.slice(host.lastIndexOf(".") + 1);
  if (BLOCKED_SUFFIXES.includes(tld) || /^[0-9]+$/.test(tld)) return { ok: false, reason: "private_host" };
  url.hash = "";
  const normalized = url.href;
  if (normalized.length > SOURCE_URL_MAX || /[@#]/.test(normalized.slice("https://".length))) return { ok: false, reason: "invalid" };
  return { ok: true, url: normalized, key: feedKey(normalized) };
}

export const sourceNameSchema = z.string().trim().min(1).max(60);
export const sourceSectionSchema = z.string().trim().max(60).optional().transform((value) => value || undefined);

const builtinKeys = new Set(sportsFeeds.map((feed) => feedKey(feed.url)));
export const isBuiltinKey = (key: string) => builtinKeys.has(key);

/** Duplicate = same normalized URL as a built-in or an existing non-archived source (compared by stable feed key). */
export function isDuplicateSource(key: string, existingKeys: Iterable<string>, exceptKey?: string): boolean {
  if (builtinKeys.has(key)) return true;
  for (const existing of existingKeys) if (existing === key && existing !== exceptKey) return true;
  return false;
}

function ipv4Octets(value: string): number[] | null {
  const parts = value.split(".");
  if (parts.length !== 4) return null;
  const octets = parts.map((part) => (/^\d{1,3}$/.test(part) ? Number(part) : NaN));
  return octets.every((octet) => octet >= 0 && octet <= 255) ? octets : null;
}

function privateV4(o: number[]): boolean {
  const [a, b, c] = o;
  return a === 0 || a === 10 || a === 127 || a >= 224 ||
    (a === 100 && b >= 64 && b <= 127) || (a === 169 && b === 254) || (a === 172 && b >= 16 && b <= 31) ||
    (a === 192 && b === 0 && c === 0) || (a === 192 && b === 0 && c === 2) || (a === 192 && b === 168) ||
    (a === 198 && (b === 18 || b === 19)) || (a === 198 && b === 51 && c === 100) || (a === 203 && b === 0 && c === 113);
}

function expandV6(value: string): number[] | null {
  let text = value.toLowerCase().split("%")[0];
  const tail = /(\d+\.\d+\.\d+\.\d+)$/.exec(text);
  if (tail) {
    const o = ipv4Octets(tail[1]);
    if (!o) return null;
    text = text.slice(0, -tail[1].length) + ((o[0] << 8) | o[1]).toString(16) + ":" + ((o[2] << 8) | o[3]).toString(16);
  }
  const halves = text.split("::");
  if (halves.length > 2) return null;
  const head = halves[0] ? halves[0].split(":") : [];
  const rest = halves.length === 2 && halves[1] ? halves[1].split(":") : [];
  const fill = halves.length === 2 ? 8 - head.length - rest.length : 0;
  if (fill < 0 || (halves.length === 1 && head.length !== 8)) return null;
  const groups = [...head, ...Array<string>(fill).fill("0"), ...rest].map((group) => (/^[0-9a-f]{1,4}$/.test(group) ? parseInt(group, 16) : NaN));
  return groups.length === 8 && groups.every((group) => Number.isFinite(group)) ? groups : null;
}

/** True for any address that is not a public unicast address. Unparseable input is treated as private (fail closed). */
export function isPrivateAddress(address: string): boolean {
  const kind = isIP(address);
  if (kind === 4) { const o = ipv4Octets(address); return !o || privateV4(o); }
  if (kind !== 6) return true;
  const g = expandV6(address);
  if (!g) return true;
  const embedded = [g[6] >> 8, g[6] & 255, g[7] >> 8, g[7] & 255];
  if (g.slice(0, 5).every((x) => x === 0) && (g[5] === 0xffff || g[5] === 0)) return g[5] === 0 && g[6] === 0 && g[7] <= 1 ? true : privateV4(embedded); // ::, ::1, ::ffff:a.b.c.d, ::a.b.c.d
  if (g[0] === 0x64 && g[1] === 0xff9b) return true; // NAT64
  if ((g[0] & 0xfe00) === 0xfc00 || (g[0] & 0xffc0) === 0xfe80 || (g[0] & 0xffc0) === 0xfec0 || (g[0] & 0xff00) === 0xff00) return true;
  if (g[0] === 0x2001 && (g[1] === 0x0db8 || g[1] === 0)) return true; // documentation, Teredo
  if (g[0] === 0x2002) return true; // 6to4 (embeds an arbitrary v4 address)
  return false;
}
