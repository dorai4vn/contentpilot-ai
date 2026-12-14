import { NextRequest } from "next/server";
import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
const mocks = vi.hoisted(() => ({ exchange: vi.fn(), verify: vi.fn(), ensure: vi.fn() }));
vi.mock("@/lib/supabase/server", () => ({
  createClient: async () => ({ auth: { exchangeCodeForSession: mocks.exchange, verifyOtp: mocks.verify } }),
}));
vi.mock("@/lib/profiles/profiles", () => ({ ensureProfileFromSignup: mocks.ensure }));

import { resolveWorkspaceEntry, workspaceHomePath } from "@/lib/workspaces/entry";

import { GET } from "./route";

const WS = "11111111-1111-4111-8111-111111111111";

const get = (qs: string) => GET(new NextRequest(`http://localhost:3000/auth/confirm?${qs}`));
const loc = (r: Response) => new URL(r.headers.get("location")!).pathname + new URL(r.headers.get("location")!).search;

beforeEach(() => {
  vi.clearAllMocks();
  mocks.ensure.mockResolvedValue(undefined);
});

describe("/auth/confirm for magic links", () => {
  it("PKCE code: signs in and goes to next", async () => {
    mocks.exchange.mockResolvedValue({ error: null });
    expect(loc(await get("code=abc&next=/w/x"))).toBe("/w/x");
  });

  it("token_hash + type=magiclink: signs in", async () => {
    mocks.verify.mockResolvedValue({ error: null });
    expect(loc(await get("token_hash=h&type=magiclink&next=/dashboard"))).toBe("/dashboard");
    expect(mocks.verify).toHaveBeenCalledWith({ token_hash: "h", type: "magiclink" });
  });

  it("every redirect is no-store, and tokens are never logged", async () => {
    const spies = [vi.spyOn(console, "log"), vi.spyOn(console, "error"), vi.spyOn(console, "warn")];
    mocks.exchange.mockResolvedValue({ error: null });
    mocks.verify.mockResolvedValue({ error: { code: "otp_expired" } });
    const ok = await get("code=SECRETCODE&next=/dashboard");
    const bad = await get("token_hash=SECRETHASH&type=magiclink");
    expect(ok.headers.get("cache-control")).toBe("no-store");
    expect(bad.headers.get("cache-control")).toBe("no-store");
    expect(JSON.stringify(spies.map((s) => s.mock.calls))).not.toMatch(/SECRET/);
    spies.forEach((s) => s.mockRestore());
  });

  it("callback session -> /dashboard -> admin with one workspace enters it; no membership never reaches a workspace", async () => {
    mocks.exchange.mockResolvedValue({ error: null });
    expect(loc(await get("code=abc"))).toBe("/dashboard");
    const base = { remembered: undefined, enabled: true };
    const admin = resolveWorkspaceEntry({ ...base, workspaces: [{ id: WS }] });
    expect(admin).toEqual({ kind: "enter", workspaceId: WS, reason: "single" });
    expect(workspaceHomePath(WS)).toBe(`/w/${WS}`);
    // unauthorized: empty membership list (RLS) -> create/help screen, even with a forged remembered workspace cookie
    expect(resolveWorkspaceEntry({ ...base, workspaces: [], remembered: WS }).kind).toBe("create");
  });

  it("expired / invalid / replayed link goes to the login error", async () => {
    mocks.exchange.mockResolvedValue({ error: { code: "otp_expired" } });
    mocks.verify.mockResolvedValue({ error: { code: "otp_expired" } });
    expect(loc(await get("code=old"))).toBe("/login?error=confirm_failed");
    expect(loc(await get("token_hash=old&type=magiclink"))).toBe("/login?error=confirm_failed");
    expect(mocks.ensure).not.toHaveBeenCalled();
  });

  it("unsafe next is ignored after a valid sign-in", async () => {
    mocks.exchange.mockResolvedValue({ error: null });
    expect(loc(await get("code=abc&next=//evil.com"))).toBe("/dashboard");
    expect(loc(await get("code=abc&next=https://evil.com"))).toBe("/dashboard");
  });

  it("unknown OTP type or no params is rejected", async () => {
    expect(loc(await get("token_hash=h&type=bogus"))).toBe("/login?error=confirm_failed");
    expect(loc(await get(""))).toBe("/login?error=confirm_failed");
    expect(mocks.verify).not.toHaveBeenCalled();
  });
});
