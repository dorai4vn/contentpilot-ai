"use client";

import { useRouter } from "next/navigation";
import { useState } from "react";

import { safeRedirectPath } from "@/lib/auth/routes";
import { runPasskeySignIn } from "@/lib/auth/passkey";
import { createBrowserSupabase } from "@/lib/supabase/browser";

export function PasskeySignIn({ next }: { next?: string }) {
  const router = useRouter();
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string>();

  async function onClick() {
    setError(undefined);
    setPending(true);
    const result = await runPasskeySignIn(createBrowserSupabase().auth);
    setPending(false);
    if (!result.ok) return setError(result.message);
    router.replace(safeRedirectPath(next));
    router.refresh();
  }

  return (
    <div className="mb-6 flex flex-col gap-3 border-b border-slate-200 pb-6">
      <p className="text-sm text-slate-600">Đăng nhập bằng khóa bảo mật (YubiKey) / passkey đã đăng ký — không cần nhập email. Khóa phải được đăng ký trước, khi bạn đã đăng nhập.</p>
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
        className="h-10 rounded-lg bg-indigo-600 px-4 font-medium text-white transition hover:bg-indigo-500 disabled:cursor-not-allowed disabled:opacity-60"
      >
        {pending ? "Đang chờ khóa bảo mật…" : "Đăng nhập bằng khóa bảo mật"}
      </button>
    </div>
  );
}
