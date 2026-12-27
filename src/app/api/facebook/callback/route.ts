import { NextResponse, type NextRequest } from "next/server";

import { requireUser } from "@/lib/auth/dal";
import { CredentialKeyError, encryptCredential } from "@/lib/channels/crypto";
import { connectFacebook, facebookConfig, FACEBOOK_OAUTH_COOKIE, parseOAuthCookie, stateMatches } from "@/lib/channels/facebook-connect";
import { createFacebookConnectSession, getHubRole } from "@/lib/channels/queries";

export const dynamic = "force-dynamic";
// up to 4 Graph calls x 8 s plus RPCs: keep the fixed ?fb= error path instead of a platform timeout
export const maxDuration = 60;

/**
 * GET /api/facebook/callback — Facebook returns here (FB2). The state cookie is consumed first (one use), then: same user,
 * state match, HUB manager, Graph exchange (connectFacebook), Page tokens encrypted (fbconnect scope) into an FB1 pending
 * session, redirect to the Page picker. The user token is never stored. Failures go back with a fixed ?fb= code.
 */
export async function GET(request: NextRequest) {
  const cookie = parseOAuthCookie(request.cookies.get(FACEBOOK_OAUTH_COOKIE)?.value);
  const back = cookie ? `/w/${cookie.ws}/hubs/${cookie.hub}/channels` : "/dashboard";
  const user = await requireUser(back);
  const go = (path: string) => {
    const res = NextResponse.redirect(new URL(path, request.url));
    res.cookies.set(FACEBOOK_OAUTH_COOKIE, "", { httpOnly: true, secure: process.env.NODE_ENV === "production", sameSite: "lax", path: "/api/facebook", maxAge: 0 });
    return res;
  };
  const q = request.nextUrl.searchParams;
  if (!cookie || !stateMatches(cookie, q.get("state"), user.id)) return go(cookie ? `${back}?fb=state_invalid` : back);
  const code = q.get("code");
  if (!code) return go(`${back}?fb=cancelled`);
  const cfg = facebookConfig();
  if (!cfg) return go(`${back}?fb=not_configured`);
  if ((await getHubRole(cookie.ws, cookie.hub)) !== "manager") return go(`${back}?fb=forbidden`);

  const result = await connectFacebook(cfg, code);
  if (!result.ok) return go(`${back}?fb=${result.code}`);
  let sealed: { keyId: string; ciphertext: string };
  try {
    sealed = encryptCredential(JSON.stringify(result.tokens), { purpose: "fbconnect", workspaceId: cookie.ws, hubId: cookie.hub, userId: user.id });
  } catch (e) {
    return go(`${back}?fb=${e instanceof CredentialKeyError ? "not_configured" : "failed"}`);
  }
  const session = await createFacebookConnectSession(cookie.ws, cookie.hub, result.pages, sealed.keyId, sealed.ciphertext);
  return go(session.id ? `${back}/facebook?session=${session.id}` : `${back}?fb=failed`);
}
