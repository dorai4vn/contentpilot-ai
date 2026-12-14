"use client";

import { useActionState } from "react";

import type { FormState } from "@/lib/validation/auth";

type Props = {
  action: (state: FormState, formData: FormData) => Promise<FormState>;
  next?: string;
};

export function MagicLinkForm({ action, next }: Props) {
  const [state, formAction, pending] = useActionState(action, {});

  return (
    <form action={formAction} className="mt-6 flex flex-col gap-3 border-t border-slate-200 pt-6" noValidate>
      <p className="text-sm text-slate-600">Hoặc nhận liên kết đăng nhập qua email, không cần mật khẩu.</p>
      {next ? <input type="hidden" name="next" value={next} /> : null}
      <label className="flex flex-col gap-1.5 text-sm font-medium text-slate-700">
        Email
        <input
          name="email"
          type="email"
          autoComplete="email"
          required
          defaultValue={state.values?.email}
          aria-invalid={Boolean(state.fieldErrors?.email)}
          data-testid="magic-link-email"
          className="h-10 rounded-lg border border-slate-200 bg-white px-3 text-base font-normal text-slate-900 shadow-xs outline-none transition hover:border-slate-300 focus:border-indigo-500 focus:ring-4 focus:ring-indigo-500/15 sm:text-sm"
        />
        {state.fieldErrors?.email ? <span className="text-xs text-red-600">{state.fieldErrors.email}</span> : null}
      </label>
      {state.error ? (
        <p role="alert" className="rounded-lg border border-red-200 bg-red-50 px-3 py-2 text-sm text-red-700">
          {state.error}
        </p>
      ) : null}
      {state.message ? (
        <p role="status" className="rounded-lg border border-emerald-200 bg-emerald-50 px-3 py-2 text-sm text-emerald-700">
          {state.message}
        </p>
      ) : null}
      <button
        type="submit"
        disabled={pending}
        className="h-10 rounded-lg border border-slate-200 bg-white px-4 font-medium text-slate-800 transition hover:bg-slate-50 disabled:cursor-not-allowed disabled:opacity-60"
      >
        {pending ? "Đang gửi…" : "Gửi liên kết đăng nhập"}
      </button>
    </form>
  );
}
