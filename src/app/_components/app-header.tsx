import { LogOut, UserRound } from "lucide-react";
import Link from "next/link";

import logo from "@/lib/brand/logo-geometry.json";
import { signOut } from "@/app/(auth)/actions";
import { DubaiClock } from "./dubai-clock";
import { ThemeControl } from "./theme-control";

/**
 * Owner-approved logo (CP02.2 / CP02.2.1): a broad filled isometric diamond above two thick solid
 * downward chevron bands. One canonical geometry (src/lib/brand/logo-geometry.json) is shared with
 * icon.svg and favicon.ico (scripts/generate-brand-assets.mjs). Identical in Light and Dark.
 */
export function LogoSymbol({ size = 34 }: { size?: number }) {
  return (
    <svg width={size} height={size} viewBox={logo.viewBox} fill="none" aria-hidden="true" focusable="false" data-testid="brand-symbol">
      {logo.paths.map((d) => (
        <path key={d} d={d} fill={logo.color} stroke={logo.color} strokeWidth={logo.strokeWidth} strokeLinejoin="round" />
      ))}
    </svg>
  );
}

/** Brand mark used by the top bar, the auth pages and the home page. */
export function BrandMark({ className = "" }: { className?: string }) {
  return (
    <span className={`brand-mark ${className}`}>
      <LogoSymbol size={34} />
      <span className="max-[400px]:sr-only">ContentPilot <span className="brand-ai">AI</span></span>
    </span>
  );
}

/** Sticky top bar shared by the dashboard and the content pages. */
export function AppHeader({ email, workspaceName }: { email: string | null; workspaceName?: string }) {
  const initial = (email ?? "?").trim().charAt(0).toUpperCase() || "?";
  return (
    <header className="football-topbar sticky top-0 z-30 border-b border-slate-200">
      <div className="mx-auto flex h-16 max-w-screen-2xl items-center justify-between gap-2 px-4 sm:gap-4 sm:px-6">
        <Link href="/dashboard" className="rounded-lg" aria-label="ContentPilot AI — Trang chủ">
          <BrandMark />
        </Link>
        {workspaceName ? (
          <p className="hidden min-w-0 flex-1 items-center gap-2 truncate text-sm text-slate-600 md:flex" data-testid="header-workspace">
            <span className="text-xs uppercase tracking-wide text-slate-500">Workspace</span>
            <span className="truncate font-semibold text-slate-900">{workspaceName}</span>
          </p>
        ) : null}
        <div className="flex items-center gap-1.5 text-sm sm:gap-2">
          <DubaiClock />
          <ThemeControl />
          <span className="hidden items-center gap-2 rounded-full border border-slate-200 bg-slate-50 py-1 pl-1 pr-3 lg:inline-flex">
            <span
              className="inline-flex h-6 w-6 items-center justify-center rounded-full bg-indigo-100 text-xs font-semibold text-indigo-700"
              aria-hidden
            >
              {initial}
            </span>
            <span className="max-w-[14rem] truncate text-slate-600" data-testid="user-email">
              {email}
            </span>
          </span>
          <Link
            href="/account"
            className="inline-flex items-center gap-1.5 rounded-lg px-2.5 py-1.5 font-medium text-slate-700 hover:bg-slate-100 hover:text-slate-900"
            data-testid="account-link"
          >
            <UserRound className="h-4 w-4" aria-hidden />
            <span className="max-sm:sr-only">Tài khoản</span>
          </Link>
          <form action={signOut}>
            <button
              type="submit"
              className="inline-flex items-center gap-1.5 rounded-lg border border-slate-200 bg-white px-2.5 py-1.5 font-medium text-slate-700 shadow-xs hover:bg-slate-50 hover:text-slate-900"
            >
              <LogOut className="h-4 w-4" aria-hidden />
              <span className="max-sm:sr-only">Đăng xuất</span>
            </button>
          </form>
        </div>
      </div>
    </header>
  );
}
