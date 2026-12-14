import { createBrowserClient } from "@supabase/ssr";

import { getSupabaseEnv } from "@/lib/env";

/**
 * Browser Supabase client, used ONLY for the WebAuthn ceremony (it needs
 * navigator.credentials). The session lands in the same cookies the server reads.
 * Passkeys are enabled by default in auth-js 2.119; the server must still have them
 * turned on (Authentication → Passkeys), otherwise calls fail with `passkey_disabled`.
 */
export function createBrowserSupabase() {
  const { url, key } = getSupabaseEnv();
  return createBrowserClient(url, key);
}
