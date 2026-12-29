import "server-only";

import { randomBytes, timingSafeEqual } from "node:crypto";

import { readBounded } from "./health";

/**
 * Facebook Connect (FB2, design docs/architecture/FACEBOOK_CONNECT_DESIGN.md §3.2/§3.4). Server-only.
 *  - One Meta app for the whole web app (FACEBOOK_APP_ID / FACEBOOK_APP_SECRET); fixed scopes; fixed redirect URI from
 *    NEXT_PUBLIC_SITE_URL. Missing or malformed config => null => the feature is hidden (fail closed).
 *  - Graph calls: GET only, https://graph.facebook.com only, 8 s timeout, redirects refused, body capped, only fixed codes
 *    come back (never a Meta message, URL or token). Nothing here logs.
 *  - The user token is used inside connectFacebook() only and never returned or stored. Page tokens are returned separately
 *    from the Page list, so the list (stored in clear by FB1) can never carry a token.
 */
export const FACEBOOK_SCOPES = ["pages_show_list", "pages_read_engagement", "pages_manage_posts"] as const;
export const FACEBOOK_OAUTH_COOKIE = "cp_fb_oauth";
const GRAPH = "https://graph.facebook.com";
const TIMEOUT_MS = 8_000;
const MAX_BODY = 512 * 1024;
const MAX_PAGES = 100;
const TOKEN = /^[A-Za-z0-9_-]{20,1024}$/;
const PAGE_ID = /^[0-9]{5,25}$/;

export type FacebookConfig = { appId: string; appSecret: string; version: string; redirectUri: string };
type Env = Record<string, string | undefined>;

export function facebookConfig(env: Env = process.env): FacebookConfig | null {
  const appId = env.FACEBOOK_APP_ID?.trim() ?? "";
  const appSecret = env.FACEBOOK_APP_SECRET?.trim() ?? "";
  if (!/^[0-9]{5,25}$/.test(appId) || !/^[A-Za-z0-9]{16,64}$/.test(appSecret)) return null;
  let origin: string;
  try {
    const site = new URL(env.NEXT_PUBLIC_SITE_URL?.trim() ?? "");
    if (site.protocol !== "https:" && site.hostname !== "localhost") return null;
    origin = site.origin;
  } catch {
    return null;
  }
  const version = /^v[0-9]+\.[0-9]+$/.test(env.FACEBOOK_GRAPH_VERSION ?? "") ? (env.FACEBOOK_GRAPH_VERSION as string) : "v25.0";
  return { appId, appSecret, version, redirectUri: `${origin}/api/facebook/callback` };
}

export const newOAuthState = () => randomBytes(32).toString("base64url");

export function authorizeUrl(cfg: FacebookConfig, state: string): string {
  const q = new URLSearchParams({ client_id: cfg.appId, redirect_uri: cfg.redirectUri, state, response_type: "code", scope: FACEBOOK_SCOPES.join(",") });
  return `https://www.facebook.com/${cfg.version}/dialog/oauth?${q}`;
}

/** The OAuth state cookie: one use, bound to the user and the HUB that started the flow. */
export type OAuthCookie = { s: string; ws: string; hub: string; u: string };
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export function parseOAuthCookie(raw: string | undefined): OAuthCookie | null {
  if (!raw || raw.length > 512) return null;
  try {
    const v = JSON.parse(raw) as Record<string, unknown>;
    const ok = typeof v.s === "string" && /^[A-Za-z0-9_-]{43}$/.test(v.s) && [v.ws, v.hub, v.u].every((x) => typeof x === "string" && UUID.test(x));
    return ok ? { s: v.s as string, ws: v.ws as string, hub: v.hub as string, u: v.u as string } : null;
  } catch {
    return null;
  }
}
/** Constant-time state comparison plus same user. */
export function stateMatches(cookie: OAuthCookie | null, state: string | null, userId: string): boolean {
  if (!cookie || !state || cookie.u !== userId) return false;
  const a = Buffer.from(cookie.s), b = Buffer.from(state);
  return a.length === b.length && timingSafeEqual(a, b);
}

export type ConnectReason = "token_invalid" | "scope_missing" | "page_task_missing";
export type ConnectPage = { page_id: string; name: string; eligible: boolean; reason: ConnectReason | null };
export type ConnectResult = { ok: true; pages: ConnectPage[]; tokens: Record<string, string> } | { ok: false; code: "exchange_failed" | "network_error" };

type FetchLike = (url: string, init: RequestInit) => Promise<Response>;
const obj = (v: unknown): Record<string, unknown> => (v && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : {});

async function graphGet(fetchImpl: FetchLike, path: string, params: Record<string, string>, bearer?: string): Promise<Record<string, unknown> | null | "network"> {
  const url = `${GRAPH}${path}?${new URLSearchParams(params)}`;
  try {
    const res = await fetchImpl(url, { method: "GET", redirect: "error", cache: "no-store", signal: AbortSignal.timeout(TIMEOUT_MS),
      headers: bearer ? { authorization: `Bearer ${bearer}` } : {} });
    const text = await readBounded(res, MAX_BODY);
    if (!res.ok || !text) return null;
    return obj(JSON.parse(text));
  } catch {
    return "network";
  }
}

/**
 * code -> short-lived user token -> long-lived user token -> debug_token (must be OUR app; granted scopes per Page) ->
 * /me/accounts (Pages, their tasks and Page tokens). At most 4 Graph requests.
 * A Page may post when: it has a Page token, pages_manage_posts is granted for it (granular target_ids absent or listing
 * it) and its tasks include CREATE_CONTENT or MANAGE.
 */
export async function connectFacebook(cfg: FacebookConfig, code: string, fetchImpl: FetchLike = fetch as FetchLike): Promise<ConnectResult> {
  if (!/^[A-Za-z0-9_#-]{10,2048}$/.test(code)) return { ok: false, code: "exchange_failed" };
  const v = `/${cfg.version}`;
  const short = await graphGet(fetchImpl, `${v}/oauth/access_token`, { client_id: cfg.appId, client_secret: cfg.appSecret, redirect_uri: cfg.redirectUri, code });
  if (short === "network") return { ok: false, code: "network_error" };
  if (!short || typeof short.access_token !== "string" || !TOKEN.test(short.access_token)) return { ok: false, code: "exchange_failed" };
  const long = await graphGet(fetchImpl, `${v}/oauth/access_token`,
    { grant_type: "fb_exchange_token", client_id: cfg.appId, client_secret: cfg.appSecret, fb_exchange_token: short.access_token });
  if (long === "network") return { ok: false, code: "network_error" };
  if (!long || typeof long.access_token !== "string" || !TOKEN.test(long.access_token)) return { ok: false, code: "exchange_failed" };
  const userToken = long.access_token;

  const dbg = await graphGet(fetchImpl, `${v}/debug_token`, { input_token: userToken }, `${cfg.appId}|${cfg.appSecret}`);
  if (dbg === "network") return { ok: false, code: "network_error" };
  const d = obj(dbg?.data);
  if (d.is_valid !== true || String(d.app_id) !== cfg.appId) return { ok: false, code: "exchange_failed" };
  const scopes = Array.isArray(d.scopes) ? d.scopes.filter((x): x is string => typeof x === "string") : [];
  const granular = (Array.isArray(d.granular_scopes) ? d.granular_scopes : []).map(obj).find((g) => g.scope === "pages_manage_posts");
  const targets = Array.isArray(granular?.target_ids) ? granular.target_ids.map(String) : null;
  const canPost = (pageId: string) => scopes.includes("pages_manage_posts") && (targets === null || targets.includes(pageId));

  const acc = await graphGet(fetchImpl, `${v}/me/accounts`, { fields: "id,name,tasks,access_token", limit: String(MAX_PAGES) }, userToken);
  if (acc === "network") return { ok: false, code: "network_error" };
  if (!acc || !Array.isArray(acc.data)) return { ok: false, code: "exchange_failed" };

  // shortcut: first 100 Pages only (no paging), upgrade when someone manages more than 100 Pages.
  const pages: ConnectPage[] = [];
  const tokens: Record<string, string> = {};
  for (const raw of acc.data.slice(0, MAX_PAGES).map(obj)) {
    const id = String(raw.id ?? "");
    const name = typeof raw.name === "string" ? raw.name.trim().slice(0, 200) : "";
    if (!PAGE_ID.test(id) || pages.some((p) => p.page_id === id)) continue;
    const tasks = Array.isArray(raw.tasks) ? raw.tasks : [];
    const token = typeof raw.access_token === "string" && TOKEN.test(raw.access_token) ? raw.access_token : null;
    const reason: ConnectReason | null = !token ? "token_invalid" : !canPost(id) ? "scope_missing"
      : !tasks.includes("CREATE_CONTENT") && !tasks.includes("MANAGE") ? "page_task_missing" : null;
    pages.push({ page_id: id, name: name || `Facebook Page ${id}`, eligible: reason === null, reason });
    if (token && reason === null) tokens[id] = token;
  }
  return { ok: true, pages, tokens };
}
