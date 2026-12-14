import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
const mocks = vi.hoisted(() => ({ signInWithOtp: vi.fn() }));
vi.mock("next/navigation", () => ({ redirect: vi.fn() }));
vi.mock("@/lib/site-url", () => ({ getSiteOrigin: async () => "http://localhost:3000" }));
vi.mock("@/lib/supabase/server", () => ({ createClient: async () => ({ auth: { signInWithOtp: mocks.signInWithOtp } }) }));

import { sendMagicLink } from "./actions";

function form(values: Record<string, string>) {
  const fd = new FormData();
  for (const [k, v] of Object.entries(values)) fd.append(k, v);
  return fd;
}

beforeEach(() => vi.clearAllMocks());

describe("sendMagicLink", () => {
  it("never creates users and uses the confirm callback with a safe next", async () => {
    mocks.signInWithOtp.mockResolvedValue({ error: null });
    const r = await sendMagicLink({}, form({ email: " An@Example.test ", next: "/w/abc" }));
    expect(mocks.signInWithOtp).toHaveBeenCalledWith({
      email: "an@example.test",
      options: { shouldCreateUser: false, emailRedirectTo: "http://localhost:3000/auth/confirm?next=%2Fw%2Fabc" },
    });
    expect(r.message).toMatch(/Nếu email này/);
  });

  it("unsafe next falls back to /dashboard", async () => {
    mocks.signInWithOtp.mockResolvedValue({ error: null });
    await sendMagicLink({}, form({ email: "an@example.test", next: "//evil.com" }));
    expect(mocks.signInWithOtp.mock.calls[0]![0].options.emailRedirectTo).toBe(
      "http://localhost:3000/auth/confirm?next=%2Fdashboard",
    );
  });

  it("unknown email (provider error) gets the same generic response", async () => {
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    mocks.signInWithOtp.mockResolvedValue({ error: { code: "otp_disabled", message: "Signups not allowed for otp" } });
    const r = await sendMagicLink({}, form({ email: "nobody@example.test" }));
    expect(r.error).toBeUndefined();
    expect(r.message).toMatch(/Nếu email này/);
    expect(JSON.stringify(log.mock.calls)).not.toMatch(/nobody|Signups/);
    log.mockRestore();
  });

  it("surfaces only the account-independent per-IP rate limit", async () => {
    mocks.signInWithOtp.mockResolvedValue({ error: { code: "over_request_rate_limit" } });
    const r = await sendMagicLink({}, form({ email: "an@example.test" }));
    expect(r.error).toMatch(/quá nhiều/);
  });

  it("email-send limit stays generic (it only fires for known accounts, so it would enumerate)", async () => {
    mocks.signInWithOtp.mockResolvedValue({ error: { code: "over_email_send_rate_limit" } });
    const r = await sendMagicLink({}, form({ email: "an@example.test" }));
    expect(r.error).toBeUndefined();
    expect(r.message).toMatch(/Nếu email này/);
  });

  it("invalid email is a field error and nothing is sent", async () => {
    const r = await sendMagicLink({}, form({ email: "nope" }));
    expect(r.fieldErrors?.email).toBeTruthy();
    expect(mocks.signInWithOtp).not.toHaveBeenCalled();
  });
});
