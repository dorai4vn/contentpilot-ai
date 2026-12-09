import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({
  loadWorkspace: vi.fn(), getHub: vi.fn(), getHubRole: vi.fn(), listChannels: vi.fn(), listProfiles: vi.fn(), currentRules: vi.fn(), getProfile: vi.fn(),
  listRevisions: vi.fn(), listBrandAssignments: vi.fn(), previewChannel: vi.fn(),
}));
vi.mock("server-only", () => ({}));
vi.mock("next/navigation", () => ({ notFound: () => { throw new Error("NEXT_NOT_FOUND"); } }));
vi.mock("../../../../_lib/load", () => ({ loadWorkspace: mocks.loadWorkspace, routeId: (v: string) => v }));
vi.mock("@/lib/hubs/queries", () => ({ getHub: mocks.getHub }));
vi.mock("@/lib/channels/queries", () => ({ getHubRole: mocks.getHubRole, listChannels: mocks.listChannels }));
vi.mock("@/lib/content-profiles/queries", () => ({
  listProfiles: mocks.listProfiles, currentRules: mocks.currentRules, getProfile: mocks.getProfile, listRevisions: mocks.listRevisions,
  listBrandAssignments: mocks.listBrandAssignments, previewChannel: mocks.previewChannel,
}));
vi.mock("./profile-manager", () => ({
  BrandForm: () => null, CreateProfileForm: () => <span data-testid="create-form" />, HubEditorialSwitch: () => <span data-testid="owner-switch" />, ProfileEditor: () => null,
  ScopeLink: ({ children }: { children: React.ReactNode }) => <a>{children}</a>, FIELD_LABELS: { tone: "Giọng điệu" },
}));

import HubProfilesPage from "./page";
import { resolveEffectiveProfile } from "@/lib/content-profiles/resolver";

const WS = "22222222-2222-4222-8222-222222222222";
const HUB = "33333333-3333-4333-8333-333333333333";
const CH = "55555555-5555-4555-8555-555555555555";
const hub = (o = {}) => ({ id: HUB, workspaceId: WS, projectId: "p", name: "Tennis", slug: "tennis", description: null, status: "active", inert: true, createdAt: "", ...o });
const render = async (sp: Record<string, string> = {}) => renderToStaticMarkup(await HubProfilesPage({ params: Promise.resolve({ workspaceId: WS, hubId: HUB }), searchParams: Promise.resolve(sp) } as never));

beforeEach(() => {
  vi.clearAllMocks();
  mocks.getHubRole.mockResolvedValue("viewer");
  mocks.getHub.mockResolvedValue(hub());
  mocks.loadWorkspace.mockResolvedValue({ workspace: { id: WS, name: "W", role: "member" } });
  mocks.listProfiles.mockResolvedValue({ items: [], hasMore: false });
  mocks.listChannels.mockResolvedValue({ items: [{ id: CH, name: "TG", platform: "telegram", status: "active" }], hasMore: false });
  mocks.listBrandAssignments.mockResolvedValue(new Map());
  mocks.currentRules.mockResolvedValue(null);
});

describe("HUB content profiles page", () => {
  it("is a 404 without a HUB role (no hint that the HUB exists)", async () => {
    mocks.getHubRole.mockResolvedValue(null);
    await expect(render()).rejects.toThrow("NEXT_NOT_FOUND");
  });
  it("viewer: read-only (no create form, no Owner switch), names the HUB with the canonical resolver, separates editorial from locked system rules", async () => {
    const html = await render();
    expect(html).toMatch(/data-testid="profiles-hub-context"[^>]*>Tennis<\/a>/);
    expect(html).not.toContain("HUB: Tennis"); // no duplicate HUB line next to the breadcrumb
    expect(html).toContain("Bạn chỉ có quyền xem");
    expect(html).not.toContain('data-testid="create-form"');
    expect(html).not.toContain('data-testid="owner-switch"');
    expect(html).toContain('data-testid="system-rules"');
    expect(html).toContain('data-testid="system-rule-sensitive_topic_no_emoji"');
    expect(html).toContain("[U] Chưa xác minh");
    expect(html).toContain("không phải khả năng đăng bài");
    expect(mocks.listProfiles).toHaveBeenCalledWith(WS, HUB, { scope: null, page: 1 });
  });
  it("simplified layout: one H1, collapsed advanced + system panels, grouped Vietnamese summaries with official sources and [U] retained", async () => {
    mocks.loadWorkspace.mockResolvedValue({ workspace: { id: WS, name: "W", role: "owner" } });
    mocks.getHubRole.mockResolvedValue("manager");
    const html = await render();
    expect(html.match(/<h1/g)).toHaveLength(1);
    expect(html).toContain("Thiết lập nội dung");
    expect(html).not.toContain("Quy tắc biên tập và quy tắc hệ thống"); // bulky explainer card removed
    expect(html).toMatch(/<details class="module-disclosure" data-testid="advanced-settings"(?![^>]*\sopen)/);
    expect(html).toMatch(/<details class="module-disclosure" data-testid="system-rules-panel"(?![^>]*\sopen)/);
    expect(html).toContain('data-testid="owner-switch"'); // Owner-only switch lives inside the collapsed advanced panel
    expect(html.indexOf('data-testid="advanced-settings"')).toBeLessThan(html.indexOf('data-testid="owner-switch"'));
    expect(html).toContain("Telegram"); // platform group
    expect(html).toContain("Bảo vệ nội bộ");
    expect(html).toContain("Chủ đề nhạy cảm");
    expect(html).toContain('href="https://core.telegram.org/bots/api#sendmessage"');
    expect(html).toContain("Nguồn chính thức");
    expect((html.match(/\[U\] Chưa xác minh/g) ?? []).length).toBe(3); // exactly the unverified rules, no repeated badges on verified ones
    expect(html).toContain("CHƯA được đọc");
  });
  it("non-owner sees the editorial state (no switch) inside advanced settings", async () => {
    const html = await render();
    expect(html).toContain('data-testid="hub-editorial-state"');
    expect(html).not.toContain('data-testid="owner-switch"');
  });
  it("uses the canonical Football HUB label for the legacy HUB", async () => {
    mocks.getHub.mockResolvedValue(hub({ name: "legacy", inert: false }));
    expect(await render()).toMatch(/data-testid="profiles-hub-context"[^>]*>Football HUB<\/a>/);
  });
  it("manager sees the create form; Owner additionally sees the master editorial switch", async () => {
    mocks.getHubRole.mockResolvedValue("manager");
    const admin = await render();
    expect(admin).toContain('data-testid="create-form"');
    expect(admin).not.toContain('data-testid="owner-switch"');
    mocks.loadWorkspace.mockResolvedValue({ workspace: { id: WS, name: "W", role: "owner" } });
    expect(await render()).toContain('data-testid="owner-switch"');
  });
  it("renders the effective preview with provenance, blocked entries and the technical limit; fails closed on an invalid binding", async () => {
    const layer = (scope: "hub" | "platform" | "channel", fields: object) => ({ scope, profileId: scope, revision: 2, rulesHash: "h", rules: { schema: 1, fields } as never });
    const layers = [layer("platform", { tone: { value: "direct", mandatory: true, enabled: true } }), layer("channel", { tone: { value: "careful", mandatory: false, enabled: true } })];
    mocks.previewChannel.mockResolvedValue({ ok: true, effective: resolveEffectiveProfile(layers, { platform: "telegram", hasImage: true, sensitiveTopic: false }), layers, brandKey: null, policyVersion: "cp05-2026-12-08" });
    const html = await render({ channel: CH, image: "1" });
    expect(html).toContain('data-testid="effective-preview"');
    expect(html).toMatch(/Bắt buộc \(Owner\)/);
    expect(html).toContain("bị rule bắt buộc chặn");
    expect(html).toContain("1024");
    expect(html).toContain("chính sách cp05-2026-12-08");
    mocks.previewChannel.mockResolvedValue({ ok: false, reason: "archived_or_invalid" });
    const bad = await render({ channel: CH });
    expect(bad).toContain('data-testid="preview-error"');
    expect(bad).not.toContain('data-testid="preview-table"');
  });
});
