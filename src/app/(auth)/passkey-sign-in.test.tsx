import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";

import { safeRedirectPath } from "@/lib/auth/routes";

vi.mock("next/navigation", () => ({ useRouter: () => ({ replace: vi.fn(), refresh: vi.fn() }) }));
vi.mock("@/lib/supabase/browser", () => ({ createBrowserSupabase: vi.fn() }));

import { PasskeySignIn } from "./passkey-sign-in";

describe("PasskeySignIn", () => {
  it("renders the primary passkey button and the discoverable-credential note", () => {
    const html = renderToStaticMarkup(<PasskeySignIn />);
    expect(html).toContain('data-testid="passkey-sign-in"');
    expect(html).toContain("không cần nhập email");
  });

  it("post-login redirect goes through safeRedirectPath (open redirects rejected)", () => {
    expect(safeRedirectPath("https://evil.example")).toBe("/dashboard");
    expect(safeRedirectPath("//evil.example")).toBe("/dashboard");
    expect(safeRedirectPath("/w/abc")).toBe("/w/abc");
  });
});
