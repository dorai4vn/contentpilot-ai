"use client";

import { useRouter } from "next/navigation";
import { useState } from "react";

import { safeRedirectPath } from "@/lib/auth/routes";
import { PASSKEY_MESSAGES, isPasskeySupported, passkeyErrorMessage } from "@/lib/auth/passkey";
import { createBrowserSupabase } from "@/lib/supabase/browser";

export function PasskeySignIn({ next }: { next?: string }) {
  const router = useRouter();
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string>();

  async function onClick() {
    setError(undefined);
    if (!isPasskeySupported()) return setError(PASSKEY_MESSAGES.unsupported);
    setPending(true);
    try {
      const { data, error: err } = await createBrowserSupabase().auth.signInWithPasskey();
      if (err || !data?.session) return setError(passkeyErrorMessage(err));
      router.replace(safeRedirectPath(next));
      router.refresh();
    } catch (e) {
      setError(passkeyErrorMessage(e));
    } finally {
      setPending(false);
    }
  }

  return (
    <div className="mt-6 flex flex-col gap-3 border-t border-slate-200 pt-6">
      <p className="text-sm text-slate-600">Hoặc đăng nhập bằng khóa bảo mật (YubiKey) / passkey đã đăng ký.</p>
      {error ? (
        <p role="alert" className="rounded-lg border border-red-200 bg-red-50 px-3 py-2 text-sm text-red-700">
          {error}
        </p>
      ) : null}
      <button
        type="button"
        onClick={onClick}
        disabled={pending}
        data-testid="passkey-sign-in"
        className="h-10 rounded-lg border border-slate-200 bg-white px-4 font-medium text-slate-800 transition hover:bg-slate-50 disabled:cursor-not-allowed disabled:opacity-60"
      >
        {pending ? "Đang chờ khóa bảo mật…" : "Đăng nhập bằng khóa bảo mật"}
      </button>
    </div>
  );
}
