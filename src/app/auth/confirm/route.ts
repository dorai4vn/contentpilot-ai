import type { EmailOtpType } from "@supabase/supabase-js";
import { NextResponse, type NextRequest } from "next/server";

import { safeRedirectPath } from "@/lib/auth/routes";
import { ensureProfileFromSignup } from "@/lib/profiles/profiles";
import { createClient } from "@/lib/supabase/server";

const OTP_TYPES: readonly EmailOtpType[] = ["signup", "invite", "magiclink", "recovery", "email_change", "email"];

/**
 * Landing route for Supabase auth emails (sign-up confirmation).
 * Supports both the PKCE `?code=` redirect and the `?token_hash=&type=` template.
 */
/** Redirects that carry a fresh session must never be cached (browser, CDN or proxy). */
function redirectNoStore(url: URL) {
  const res = NextResponse.redirect(url);
  res.headers.set("Cache-Control", "no-store");
  return res;
}

export async function GET(request: NextRequest) {
  const { searchParams, origin } = request.nextUrl;
  const next = safeRedirectPath(searchParams.get("next"));
  const code = searchParams.get("code");
  const tokenHash = searchParams.get("token_hash");
  const type = searchParams.get("type") as EmailOtpType | null;

  try {
    const supabase = await createClient();

    if (code) {
      const { error } = await supabase.auth.exchangeCodeForSession(code);
      if (!error) {
        await ensureProfileFromSignup(supabase);
        return redirectNoStore(new URL(next, origin));
      }
    } else if (tokenHash && type && OTP_TYPES.includes(type)) {
      const { error } = await supabase.auth.verifyOtp({ token_hash: tokenHash, type });
      if (!error) {
        await ensureProfileFromSignup(supabase);
        return redirectNoStore(new URL(next, origin));
      }
    }
  } catch {
    // fall through to the error redirect
  }

  return redirectNoStore(new URL("/login?error=confirm_failed", origin));
}
