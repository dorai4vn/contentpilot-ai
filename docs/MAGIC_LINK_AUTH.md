# Magic Link login (issue #135)

Flow: `/login` → `sendMagicLink` (`signInWithOtp`, `shouldCreateUser:false`, `emailRedirectTo=<origin>/auth/confirm?next=<safe path>`) → email → `/auth/confirm` → `exchangeCodeForSession(code)` (PKCE) or `verifyOtp({token_hash,type:"magiclink"})` → `safeRedirectPath(next)`.

The route handles both contracts; the PKCE `code` path needs the same browser (code verifier cookie). For cross-device use, set the Magic Link template to
`{{ .SiteURL }}/auth/confirm?token_hash={{ .TokenHash }}&type=magiclink` (owner action, Supabase dashboard; not changed by this PR).

Required dashboard config (not applied here): Site URL and Redirect URLs must include `<origin>/auth/confirm**`; email provider enabled; OTP expiry/rate limits reviewed.
Unknown emails get the same generic response (no enumeration, no auto-signup). Membership/RLS are unchanged: a session grants only existing workspace memberships.
