/** Generic, non-leaking messages for the passkey ceremony (never show server/SDK text). */
export const PASSKEY_MESSAGES = {
  unsupported: "Trình duyệt này không hỗ trợ khóa bảo mật/passkey. Hãy dùng mật khẩu.",
  cancelled: "Bạn đã hủy thao tác. Thử lại khi sẵn sàng.",
  failed: "Không thể hoàn tất bằng khóa bảo mật. Hãy thử lại hoặc dùng mật khẩu.",
} as const;

export function isPasskeySupported(): boolean {
  return typeof window !== "undefined" && typeof window.PublicKeyCredential !== "undefined";
}

/** Maps an SDK/WebAuthn error to one of three safe messages. */
export function passkeyErrorMessage(error: unknown): string {
  const e = error as { name?: string; code?: string; cause?: { name?: string } } | null;
  const cancelled =
    e?.code === "ERROR_CEREMONY_ABORTED" || e?.name === "NotAllowedError" || e?.cause?.name === "NotAllowedError";
  return cancelled ? PASSKEY_MESSAGES.cancelled : PASSKEY_MESSAGES.failed;
}

/** Rollout flag, OFF by default. Inlined at build time: change it, then redeploy. Rollback = unset/false + redeploy. */
export function isPasskeyRolloutEnabled(): boolean {
  return process.env.NEXT_PUBLIC_PASSKEY_ROLLOUT === "true";
}

export type PasskeyResult = { ok: true } | { ok: false; message: string };

type AuthLike = {
  signInWithPasskey(): Promise<{ data: { session: unknown } | null; error: unknown }>;
  registerPasskey(): Promise<{ error: unknown }>;
};

async function guarded(run: () => Promise<boolean | unknown>): Promise<PasskeyResult> {
  if (!isPasskeySupported()) return { ok: false, message: PASSKEY_MESSAGES.unsupported };
  try {
    const failed = await run();
    return failed ? { ok: false, message: passkeyErrorMessage(failed === true ? null : failed) } : { ok: true };
  } catch (e) {
    return { ok: false, message: passkeyErrorMessage(e) };
  }
}

/** Sign-in succeeds only with a real session (no session = failure, never a silent redirect). */
export function runPasskeySignIn(auth: AuthLike): Promise<PasskeyResult> {
  return guarded(async () => {
    const { data, error } = await auth.signInWithPasskey();
    return error ?? (data?.session ? null : true);
  });
}

/** Needs an existing authenticated session; the SDK rejects otherwise. */
export function runPasskeyEnroll(auth: AuthLike): Promise<PasskeyResult> {
  return guarded(async () => (await auth.registerPasskey()).error ?? null);
}
