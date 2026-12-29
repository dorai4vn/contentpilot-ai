import { describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
import { authorizeUrl, connectFacebook, facebookConfig, newOAuthState, parseOAuthCookie, stateMatches, type FacebookConfig } from "./facebook-connect";

const cfg: FacebookConfig = { appId: "1234567890", appSecret: "abcdef0123456789abcdef", version: "v25.0", redirectUri: "https://app.example/api/facebook/callback" };
const SHORT = "EAAshort000000000000000000";
const LONG = "EAAlong0000000000000000000";
const PT1 = "EAApage1aaaaaaaaaaaaaaaaaa";
const PT2 = "EAApage2bbbbbbbbbbbbbbbbbb";
const U = "00000000-0000-0000-0000-000000000001";

type Graph = { short?: unknown; long?: unknown; debug?: unknown; accounts?: unknown; fail?: string };
function fakeGraph(g: Graph) {
  const urls: string[] = [];
  const fetchImpl = vi.fn(async (url: string, init: RequestInit) => {
    urls.push(url);
    expect(init.method).toBe("GET");
    expect(init.redirect).toBe("error");
    const u = new URL(url);
    if (g.fail && u.pathname.includes(g.fail)) throw new Error("boom");
    const body = u.pathname.endsWith("/oauth/access_token") ? (u.searchParams.get("grant_type") ? g.long : g.short)
      : u.pathname.endsWith("/debug_token") ? g.debug : g.accounts;
    return new Response(body === undefined ? "{}" : JSON.stringify(body), { status: body === undefined ? 400 : 200 });
  });
  return { fetchImpl, urls };
}
const debug = (over: Record<string, unknown> = {}) => ({ data: { is_valid: true, app_id: cfg.appId, scopes: ["pages_show_list", "pages_manage_posts"], ...over } });
const accounts = { data: [
  { id: "50000000001", name: "Page A", tasks: ["CREATE_CONTENT", "ANALYZE"], access_token: PT1 },
  { id: "50000000002", name: "Page B", tasks: ["ANALYZE"], access_token: PT2 },
  { id: "50000000003", name: "Page C", tasks: ["MANAGE"] },
] };
const happy: Graph = { short: { access_token: SHORT }, long: { access_token: LONG }, debug: debug(), accounts };

describe("facebookConfig", () => {
  const env = { FACEBOOK_APP_ID: "1234567890", FACEBOOK_APP_SECRET: "abcdef0123456789abcdef", NEXT_PUBLIC_SITE_URL: "https://app.example/x" };
  it("builds a fixed redirect URI from the site origin", () => {
    expect(facebookConfig(env)).toEqual({ ...cfg, redirectUri: "https://app.example/api/facebook/callback" });
  });
  it("fails closed on missing or malformed values", () => {
    expect(facebookConfig({ ...env, FACEBOOK_APP_SECRET: "" })).toBeNull();
    expect(facebookConfig({ ...env, FACEBOOK_APP_ID: "abc" })).toBeNull();
    expect(facebookConfig({ ...env, NEXT_PUBLIC_SITE_URL: "http://evil.example" })).toBeNull();
    expect(facebookConfig({ ...env, NEXT_PUBLIC_SITE_URL: undefined })).toBeNull();
  });
});

describe("OAuth state", () => {
  it("authorize URL carries only the fixed scopes, our redirect URI and the state", () => {
    const u = new URL(authorizeUrl(cfg, "st"));
    expect(u.origin).toBe("https://www.facebook.com");
    expect(u.searchParams.get("scope")).toBe("pages_show_list,pages_read_engagement,pages_manage_posts");
    expect(u.searchParams.get("redirect_uri")).toBe(cfg.redirectUri);
    expect(u.searchParams.get("state")).toBe("st");
    expect(u.toString()).not.toContain(cfg.appSecret);
  });
  it("matches only the same state and the same user", () => {
    const s = newOAuthState();
    const c = parseOAuthCookie(JSON.stringify({ s, ws: U, hub: U, u: U }));
    expect(stateMatches(c, s, U)).toBe(true);
    expect(stateMatches(c, `${s.slice(0, -1)}x`, U)).toBe(false);
    expect(stateMatches(c, s, "00000000-0000-0000-0000-000000000002")).toBe(false);
    expect(stateMatches(c, null, U)).toBe(false);
    expect(stateMatches(null, s, U)).toBe(false);
  });
  it("rejects malformed cookies", () => {
    expect(parseOAuthCookie(undefined)).toBeNull();
    expect(parseOAuthCookie("not json")).toBeNull();
    expect(parseOAuthCookie(JSON.stringify({ s: "short", ws: U, hub: U, u: U }))).toBeNull();
    expect(parseOAuthCookie(JSON.stringify({ s: newOAuthState(), ws: "../x", hub: U, u: U }))).toBeNull();
  });
});

describe("connectFacebook", () => {
  it("lists Pages with eligibility and keeps tokens out of the Page list", async () => {
    const { fetchImpl, urls } = fakeGraph(happy);
    const r = await connectFacebook(cfg, "code-0123456789", fetchImpl);
    expect(r).toEqual({ ok: true, tokens: { "50000000001": PT1 }, pages: [
      { page_id: "50000000001", name: "Page A", eligible: true, reason: null },
      { page_id: "50000000002", name: "Page B", eligible: false, reason: "page_task_missing" },
      { page_id: "50000000003", name: "Page C", eligible: false, reason: "token_invalid" },
    ] });
    if (!r.ok) return;
    for (const t of [SHORT, LONG, PT1, PT2, cfg.appSecret]) expect(JSON.stringify(r.pages)).not.toContain(t);
    expect(urls).toHaveLength(4);
    expect(urls.every((u) => u.startsWith("https://graph.facebook.com/v25.0/"))).toBe(true);
  });
  it("refuses a token issued for another app", async () => {
    const { fetchImpl } = fakeGraph({ ...happy, debug: debug({ app_id: "999999999" }) });
    expect(await connectFacebook(cfg, "code-0123456789", fetchImpl)).toEqual({ ok: false, code: "exchange_failed" });
  });
  it("honours granular pages_manage_posts targets", async () => {
    const { fetchImpl } = fakeGraph({ ...happy, debug: debug({ granular_scopes: [{ scope: "pages_manage_posts", target_ids: ["50000000009"] }] }) });
    const r = await connectFacebook(cfg, "code-0123456789", fetchImpl);
    expect(r.ok && r.pages[0]).toEqual({ page_id: "50000000001", name: "Page A", eligible: false, reason: "scope_missing" });
    expect(r.ok && r.tokens).toEqual({});
  });
  it("marks every Page scope_missing when pages_manage_posts was declined", async () => {
    const { fetchImpl } = fakeGraph({ ...happy, debug: debug({ scopes: ["pages_show_list"] }) });
    const r = await connectFacebook(cfg, "code-0123456789", fetchImpl);
    expect(r.ok && r.pages.map((p) => p.reason)).toEqual(["scope_missing", "scope_missing", "token_invalid"]);
  });
  it("maps exchange and network failures to fixed codes", async () => {
    expect(await connectFacebook(cfg, "code-0123456789", fakeGraph({ ...happy, short: undefined }).fetchImpl)).toEqual({ ok: false, code: "exchange_failed" });
    expect(await connectFacebook(cfg, "code-0123456789", fakeGraph({ ...happy, fail: "/me/accounts" }).fetchImpl)).toEqual({ ok: false, code: "network_error" });
    expect(await connectFacebook(cfg, "code-0123456789", fakeGraph({ ...happy, debug: debug({ is_valid: false }) }).fetchImpl)).toEqual({ ok: false, code: "exchange_failed" });
    expect(await connectFacebook(cfg, "bad code!", fakeGraph(happy).fetchImpl)).toEqual({ ok: false, code: "exchange_failed" });
  });
  it("drops malformed and duplicate Page ids", async () => {
    const { fetchImpl } = fakeGraph({ ...happy, accounts: { data: [{ id: "12", name: "x" }, accounts.data[0], accounts.data[0]] } });
    const r = await connectFacebook(cfg, "code-0123456789", fetchImpl);
    expect(r.ok && r.pages.map((p) => p.page_id)).toEqual(["50000000001"]);
  });
});
