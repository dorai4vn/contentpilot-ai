# Magic Link login (issue #135)

Flow: `/login` → `sendMagicLink` (`signInWithOtp`, `shouldCreateUser:false`, `emailRedirectTo=<origin>/auth/confirm?next=<safe path>`) → email → `/auth/confirm` → `exchangeCodeForSession(code)` (PKCE) or `verifyOtp({token_hash,type})` → `safeRedirectPath(next)` → `/dashboard` → single workspace is entered directly (`resolveWorkspaceEntry`), else picker/create. Password login is unchanged.

Membership/RLS are unchanged: a session only grants existing workspace memberships; a user without membership gets the create/help screen, never a workspace or the Football HUB.

## Behaviour (checked against supabase.com/docs/guides/auth/auth-email-passwordless, redirect-urls, auth-smtp)

- **PKCE `?code=`**: only works in the same browser that requested the link (code verifier cookie). Cross-device → `confirm_failed`.
- **`token_hash` template** (cross-device capable): Supabase docs use `{{ .SiteURL }}/auth/confirm?token_hash={{ .TokenHash }}&type=email` (also accepted: `type=magiclink`). Route accepts both.
- **Email scanners/prefetch**: a link is one-time. A corporate scanner that opens it first burns the token and the user sees `confirm_failed` (they just request a new link). The `token_hash` GET is not scanner-proof; the OTP 6-digit code alternative is out of scope.
- **Redirect allowlist**: `emailRedirectTo` must match Auth > URL Configuration > Redirect URLs, otherwise Supabase falls back to the Site URL. Use exact entries (`https://<prod-domain>/auth/confirm`), not `**`; `*` does not cross `/`, `**` does. Query string (`?next=`) matching is provider-dependent: verify once on a preview.
- **Default SMTP**: only sends to pre-authorized (project team) addresses and has a very low hourly limit (2/h; 30/h only after enabling custom SMTP in the dashboard). Production requires custom SMTP.
- **Enumeration**: unknown email (`otp_disabled`) and sent email return the same generic message. Only `over_request_rate_limit` (per-IP, account-independent) is shown; `over_email_send_rate_limit` fires only for known accounts, so it is also shown generically. Provider behaviour: timing/other codes may still differ; untested live.
- **Callback**: every redirect has `Cache-Control: no-store`; no code/token is logged (tests cover it).

## Production checklist (owner, Supabase dashboard — not applied by this PR)

1. Auth > URL Configuration: Site URL = production origin; Redirect URLs include `https://<prod-domain>/auth/confirm` (add preview/localhost only if needed).
2. Auth > SMTP: custom SMTP configured, sender domain verified (SPF/DKIM); raise `rate_limit_email_sent` if set via API.
3. Auth > Email Templates > Magic Link: `{{ .SiteURL }}/auth/confirm?token_hash={{ .TokenHash }}&type=email&next=/dashboard` for cross-device (optional; PKCE works same-browser without it).
4. Providers > Email enabled; "Allow new users to sign up" policy unchanged (`shouldCreateUser:false` already blocks signup).
5. Vercel `NEXT_PUBLIC_SITE_URL` = production origin (already used by `getSiteOrigin`).
6. Smoke test with one owner-controlled mailbox.

Rollback: hide/remove `MagicLinkForm` from `login/page.tsx` (password login independent); restore the previous email template; no migration involved.

Not tested live: real email delivery, scanner behaviour, template rendering (no local mail sandbox used in this session).
