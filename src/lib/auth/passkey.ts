/** Generic, non-leaking messages for the passkey ceremony (never show server/SDK text). */
export const PASSKEY_MESSAGES = {
  unsupported: "Trình duyệt này không hỗ trợ khóa bảo mật/passkey. Hãy dùng mật khẩu hoặc liên kết email.",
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
