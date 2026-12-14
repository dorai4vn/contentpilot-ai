"use client";

import { useState } from "react";

import { PASSKEY_MESSAGES, isPasskeySupported, passkeyErrorMessage } from "@/lib/auth/passkey";
import { createBrowserSupabase } from "@/lib/supabase/browser";

/** Enrolls a passkey for the ALREADY signed-in user (registerPasskey needs the session). */
export function PasskeyEnroll() {
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string>();
  const [done, setDone] = useState(false);

  async function onClick() {
    setError(undefined);
    setDone(false);
    if (!isPasskeySupported()) return setError(PASSKEY_MESSAGES.unsupported);
    setPending(true);
    try {
      const { error: err } = await createBrowserSupabase().auth.registerPasskey();
      if (err) setError(passkeyErrorMessage(err));
      else setDone(true);
    } catch (e) {
      setError(passkeyErrorMessage(e));
    } finally {
      setPending(false);
    }
  }

  return (
    <div className="space-y-3">
      {error ? (
        <p role="alert" className="rounded-lg border border-red-200 bg-red-50 px-3 py-2 text-sm text-red-700">
          {error}
        </p>
      ) : null}
      {done ? (
        <p role="status" className="rounded-lg border border-emerald-200 bg-emerald-50 px-3 py-2 text-sm text-emerald-700">
          Đã đăng ký khóa bảo mật. Từ nay bạn có thể đăng nhập bằng khóa này.
        </p>
      ) : null}
      <button
        type="button"
        onClick={onClick}
        disabled={pending}
        data-testid="passkey-enroll"
        className="h-10 rounded-lg bg-indigo-600 px-4 font-medium text-white transition hover:bg-indigo-500 disabled:cursor-not-allowed disabled:opacity-60"
      >
        {pending ? "Đang chờ khóa bảo mật…" : "Đăng ký khóa bảo mật (YubiKey)"}
      </button>
    </div>
  );
}
