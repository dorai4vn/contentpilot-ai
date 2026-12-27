import { NextResponse, type NextRequest } from "next/server";

import { requireUser } from "@/lib/auth/dal";
import { credentialKeyConfigured } from "@/lib/channels/crypto";
import { authorizeUrl, facebookConfig, FACEBOOK_OAUTH_COOKIE, newOAuthState } from "@/lib/channels/facebook-connect";
import { getHubRole } from "@/lib/channels/queries";
import { uuidSchema } from "@/lib/validation/content";

export const dynamic = "force-dynamic";

/**
 * GET /api/facebook/connect?ws=&hub= — starts "Kết nối Facebook" (FB2). HUB manager only; sets a one-use state cookie bound
 * to the user and HUB, then sends the browser to Facebook's consent dialog. Every failure returns to the channel page with
 * a fixed code (?fb=…), never a Meta or database message.
 */
export async function GET(request: NextRequest) {
  const ws = uuidSchema.safeParse(request.nextUrl.searchParams.get("ws"));
  const hub = uuidSchema.safeParse(request.nextUrl.searchParams.get("hub"));
  if (!ws.success || !hub.success) return NextResponse.redirect(new URL("/dashboard", request.url));
  const back = `/w/${ws.data}/hubs/${hub.data}/channels`;
  const user = await requireUser(back);
  const fail = (code: string) => NextResponse.redirect(new URL(`${back}?fb=${code}`, request.url));
  const cfg = facebookConfig();
  if (!cfg || !credentialKeyConfigured()) return fail("not_configured");
  if ((await getHubRole(ws.data, hub.data)) !== "manager") return fail("forbidden");
  const state = newOAuthState();
  const res = NextResponse.redirect(authorizeUrl(cfg, state));
  res.cookies.set(FACEBOOK_OAUTH_COOKIE, JSON.stringify({ s: state, ws: ws.data, hub: hub.data, u: user.id }), {
    httpOnly: true, secure: process.env.NODE_ENV === "production", sameSite: "lax", path: "/api/facebook", maxAge: 600,
  });
  return res;
}
