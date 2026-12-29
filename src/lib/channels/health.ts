import "server-only";

/**
 * Server-only, read-only channel health check (CP04). It NEVER sends, edits or deletes anything.
 *  - Only three fixed, official HTTPS origins are ever contacted; the origin is not derived from user input.
 *  - Only GET requests to read-only identity/target endpoints (Telegram getMe/getChat/getChatMember, Discord users/@me and
 *    channels/{id}, Graph /{page-id}?fields=id,name + debug_token), at most 3 requests per check, 8 s timeout each, redirects refused,
 *    response bodies capped, and only fixed safe codes are returned (never a platform message, URL or token).
 *  - "Identity/read OK" does NOT mean "may publish". publishPermission is 'indicated' only when the platform itself reports
 *    posting rights (Telegram admin can_post_messages; Facebook debug_token of the Page token, FB3: valid for OUR app, issued
 *    for this Page, pages_manage_posts granted for it); otherwise 'unverified'. Discord SEND_MESSAGES (roles/overwrites) is not
 *    provable without sending and stays 'unverified'; so does Facebook when the Meta app is not configured.
 * Endpoint sources and verification gaps: docs/architecture/CP04_CHANNELS_AND_HUB_ACCESS.md.
 */
export type HealthPlatform = "telegram" | "discord" | "facebook";
export type HealthResult = {
  health: "ok" | "degraded" | "failing";
  code: string | null;
  identity: "ok" | "failed";
  target: "ok" | "failed";
  publishPermission: "unverified" | "indicated" | "denied";
};

export const ALLOWED_ORIGINS = ["https://api.telegram.org", "https://discord.com", "https://graph.facebook.com"] as const;
const TIMEOUT_MS = 8_000;
const MAX_BODY = 64 * 1024;
export const MAX_HEALTH_REQUESTS = 3;
const GRAPH_VERSION = /^v[0-9]+\.[0-9]+$/;

type FetchLike = (url: string, init: RequestInit) => Promise<Response>;
type Step = { status: number; json: unknown } | { error: "network_error" | "unexpected_response" };

/** Reads at most `max` bytes of a response body; null when larger (also used by the Facebook Connect Graph client). */
export async function readBounded(response: Response, max = MAX_BODY): Promise<string | null> {
  const reader = response.body?.getReader();
  if (!reader) return "";
  const chunks: Uint8Array[] = [];
  let size = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.length;
    if (size > max) { await reader.cancel().catch(() => undefined); return null; }
    chunks.push(value);
  }
  return Buffer.concat(chunks).toString("utf8");
}

function makeCaller(fetchImpl: FetchLike) {
  let used = 0;
  return async (url: string, headers: Record<string, string> = {}): Promise<Step> => {
    const origin = new URL(url).origin;
    if (!(ALLOWED_ORIGINS as readonly string[]).includes(origin) || used >= MAX_HEALTH_REQUESTS) return { error: "network_error" };
    used += 1;
    try {
      const response = await fetchImpl(url, { method: "GET", headers, redirect: "error", signal: AbortSignal.timeout(TIMEOUT_MS), cache: "no-store" });
      const text = await readBounded(response);
      if (text === null) return { error: "unexpected_response" };
      let json: unknown = null;
      try { json = text ? JSON.parse(text) : null; } catch { if (response.ok) return { error: "unexpected_response" }; }
      return { status: response.status, json };
    } catch {
      return { error: "network_error" };
    }
  };
}

const fail = (code: string, identity: HealthResult["identity"], target: HealthResult["target"]): HealthResult =>
  ({ health: "failing", code, identity, target, publishPermission: "unverified" });

function statusCode(step: Step, role: "identity" | "target"): string | null {
  if ("error" in step) return step.error;
  if (step.status === 429) return "rate_limited";
  if (step.status === 401) return "unauthorized";
  if (step.status === 403) return role === "identity" ? "unauthorized" : "target_forbidden";
  if (step.status === 404 || step.status === 400) return role === "identity" ? "unauthorized" : "target_not_found";
  if (step.status >= 500) return "platform_error";
  return step.status >= 200 && step.status < 300 ? null : "platform_error";
}
const obj = (v: unknown): Record<string, unknown> => (v && typeof v === "object" ? (v as Record<string, unknown>) : {});

export type HealthInput = { platform: HealthPlatform; targetRef: string; token: string; graphVersion?: string; facebookApp?: { appId: string; appSecret: string } };

export async function checkChannelHealth(input: HealthInput, fetchImpl: FetchLike = fetch as FetchLike): Promise<HealthResult> {
  const call = makeCaller(fetchImpl);
  const { platform, targetRef, token } = input;
  if (!token || /[\s/?#]/.test(token)) return fail("invalid_credential", "failed", "failed");

  if (platform === "telegram") {
    if (!/^[0-9]+:[A-Za-z0-9_-]+$/.test(token) || !/^-100[0-9]{5,18}$/.test(targetRef)) return fail("invalid_credential", "failed", "failed");
    const base = `https://api.telegram.org/bot${token}`;
    const me = await call(`${base}/getMe`);
    const meCode = statusCode(me, "identity");
    const meBody = "status" in me ? obj(me.json) : {};
    if (meCode || meBody.ok !== true) return fail(meCode ?? "unauthorized", "failed", "failed");
    const botId = obj(meBody.result).id;
    const chat = await call(`${base}/getChat?chat_id=${encodeURIComponent(targetRef)}`);
    const chatCode = statusCode(chat, "target");
    if (chatCode || obj("status" in chat ? chat.json : null).ok !== true) return fail(chatCode ?? "target_not_found", "ok", "failed");
    let publish: HealthResult["publishPermission"] = "unverified";
    if (typeof botId === "number" && Number.isSafeInteger(botId)) {
      const member = await call(`${base}/getChatMember?chat_id=${encodeURIComponent(targetRef)}&user_id=${botId}`);
      if ("status" in member && member.status === 200) {
        const r = obj(obj(member.json).result);
        if (r.status === "creator" || (r.status === "administrator" && r.can_post_messages === true)) publish = "indicated";
        else if (typeof r.status === "string") publish = "denied";
      }
    }
    return { health: publish === "denied" ? "degraded" : "ok", code: publish === "denied" ? "publish_not_permitted" : null, identity: "ok", target: "ok", publishPermission: publish };
  }

  if (platform === "discord") {
    if (!/^[0-9]{5,25}$/.test(targetRef)) return fail("invalid_credential", "failed", "failed");
    const headers = { authorization: `Bot ${token}` };
    const me = await call("https://discord.com/api/v10/users/@me", headers);
    const meCode = statusCode(me, "identity");
    if (meCode) return fail(meCode, "failed", "failed");
    const channel = await call(`https://discord.com/api/v10/channels/${targetRef}`, headers);
    const chCode = statusCode(channel, "target");
    if (chCode || String(obj("status" in channel ? channel.json : null).id) !== targetRef) return fail(chCode ?? "target_not_found", "ok", "failed");
    return { health: "ok", code: null, identity: "ok", target: "ok", publishPermission: "unverified" };
  }

  if (!/^[0-9]{5,25}$/.test(targetRef)) return fail("invalid_credential", "failed", "failed");
  const version = GRAPH_VERSION.test(input.graphVersion ?? "") ? (input.graphVersion as string) : "v25.0";
  const page = await call(`https://graph.facebook.com/${version}/${targetRef}?fields=id,name`, { authorization: `Bearer ${token}` });
  const pageCode = statusCode(page, "identity");
  if (pageCode) return fail(pageCode, "failed", "failed");
  if (String(obj("status" in page ? page.json : null).id) !== targetRef) return fail("target_not_found", "ok", "failed");
  const app = input.facebookApp;
  if (!app) return { health: "ok", code: null, identity: "ok", target: "ok", publishPermission: "unverified" };
  // FB3: the app token goes in the header, the Page token as input_token (the Facebook Connect check, here per Page)
  const dbg = await call(`https://graph.facebook.com/${version}/debug_token?input_token=${encodeURIComponent(token)}`, { authorization: `Bearer ${app.appId}|${app.appSecret}` });
  const d = obj(obj("status" in dbg && dbg.status === 200 ? dbg.json : null).data);
  let publish: HealthResult["publishPermission"] = "unverified";
  if (d.is_valid === true && String(d.app_id) === app.appId && String(d.profile_id) === targetRef) {
    const scopes = Array.isArray(d.scopes) ? d.scopes : [];
    const granular = (Array.isArray(d.granular_scopes) ? d.granular_scopes : []).map(obj).find((g) => g.scope === "pages_manage_posts");
    const targets = Array.isArray(granular?.target_ids) ? granular.target_ids.map(String) : null;
    publish = scopes.includes("pages_manage_posts") && (targets === null || targets.includes(targetRef)) ? "indicated" : "denied";
  }
  return { health: publish === "denied" ? "degraded" : "ok", code: publish === "denied" ? "publish_not_permitted" : null, identity: "ok", target: "ok", publishPermission: publish };
}
