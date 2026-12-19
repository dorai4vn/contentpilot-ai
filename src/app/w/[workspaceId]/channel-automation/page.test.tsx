import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({ loadWorkspace: vi.fn(), listHubs: vi.fn(), authorized: vi.fn(), rows: vi.fn() }));
vi.mock("server-only", () => ({}));
vi.mock("next/navigation", () => ({ notFound: () => { throw new Error("NEXT_NOT_FOUND"); } }));
vi.mock("../../_lib/load", () => ({ loadWorkspace: mocks.loadWorkspace }));
vi.mock("@/lib/hubs/queries", () => ({ listHubs: mocks.listHubs }));
vi.mock("@/lib/channel-automation/queries", () => ({ listAuthorizedHubs: mocks.authorized, listAutomationRows: mocks.rows, saveChannelConfig: vi.fn() }));
vi.mock("./actions", () => ({ saveChannelAutomationAction: vi.fn(), setStopAction: vi.fn(), bulkLowerAction: vi.fn() }));

import ChannelAutomationPage from "./page";

const WS = "22222222-2222-4222-8222-222222222222";
const HUB = "33333333-3333-4333-8333-333333333333";
const row = { id: "44444444-4444-4444-8444-444444444444", name: "Kênh A", platform: "telegram", status: "active", enabled: true, credentialStatus: "active",
  config: { participates: true, configured_mode: "auto", auto_persistent_opt_in: false, window_start_min: null, window_end_min: null, days_mask: 0, min_gap_minutes: 60, daily_quota: 5, version: 2 },
  stop: { hub: true, group: false, channel: false }, channelStop: { scopeId: "44444444-4444-4444-8444-444444444444", active: false, version: 1, reasonCode: null, setAt: "2026-12-19T00:00:00Z" } };
const hubStop = { scopeId: "33333333-3333-4333-8333-333333333333", active: true, version: 2, reasonCode: "incident", setAt: "2026-12-19T00:00:00Z" };
const render = async (sp: Record<string, string> = {}) => renderToStaticMarkup(await ChannelAutomationPage({ params: Promise.resolve({ workspaceId: WS }), searchParams: Promise.resolve(sp) } as never));

beforeEach(() => {
  vi.clearAllMocks();
  mocks.loadWorkspace.mockResolvedValue({ workspace: { id: WS, name: "W", role: "owner" } });
  mocks.listHubs.mockResolvedValue([{ id: HUB, name: "Tennis", status: "active", inert: true }]);
  mocks.authorized.mockResolvedValue([{ id: HUB, name: "Tennis", role: "manager" }]);
  mocks.rows.mockResolvedValue({ items: [row], hasMore: true, hubStop });
});

describe("Channel Automation page", () => {
  it("renders the three separate layers; configured Auto + stop => Blocked, no 'running'", async () => {
    const html = await render();
    expect(html).toContain('data-testid="ca-layer-config"');
    expect(html).toContain('data-testid="ca-layer-effective"');
    expect(html).toContain('data-testid="ca-layer-blocks"');
    expect(html).toContain("Hiệu lực: Bị chặn");
    expect(html).toContain("Bị chặn bởi Emergency Stop HUB");
    expect(html).toContain("Auto có thời hạn");
    expect(html).not.toMatch(/đang chạy/i);
    expect(html).toContain("Trang sau");
    expect(html).toContain("Mở trong Channel Management");
  });
  it("empty HUB page still renders the HUB stop control", async () => {
    mocks.rows.mockResolvedValue({ items: [], hasMore: false, hubStop });
    const html = await render();
    expect(html).toContain("Chưa có kênh");
    expect(html).toContain('data-testid="ca-hub-stop"');
    expect(html).toContain("Stop HUB");
  });
  it("empty non-first page keeps the previous-page escape and no bulk bar", async () => {
    mocks.rows.mockResolvedValue({ items: [], hasMore: false, hubStop });
    const html = await render({ page: "3" });
    expect(html).toContain('data-testid="ca-empty-page"');
    expect(html).toContain('data-testid="ca-pagination"');
    expect(html).toContain("page=2");
    expect(html).not.toContain('data-testid="ca-bulk"');
  });
  it("bulk checkbox carries the displayed config version (stale page => RPC conflict, not a silent re-base)", async () => {
    const html = await render();
    expect(html).toContain(`value="${row.id}|2"`);
  });
  it("viewer is read-only: no form/controls, notice shown", async () => {
    mocks.authorized.mockResolvedValue([{ id: HUB, name: "Tennis", role: "viewer" }]);
    const html = await render();
    expect(html).toContain('data-testid="ca-readonly"');
    expect(html).not.toContain("<form");
    expect(html).not.toContain("Lưu cấu hình");
  });
  it("manager (non-Owner) is not offered Auto; no channel CRUD/credential controls exist", async () => {
    mocks.loadWorkspace.mockResolvedValue({ workspace: { id: WS, name: "W", role: "admin" } });
    mocks.rows.mockResolvedValue({ items: [{ ...row, config: { ...row.config, configured_mode: "semi" } }], hasMore: false });
    const html = await render();
    expect(html).toContain("Lưu cấu hình");
    expect(html).not.toContain('<option value="auto">');
    expect(html).not.toMatch(/token|credential-input|Thêm kênh/i);
  });
  it("empty and error states; 404 without HUB access or for an unauthorized ?hub=", async () => {
    mocks.rows.mockResolvedValueOnce({ items: [], hasMore: false });
    expect(await render()).toContain("Chưa có kênh");
    mocks.rows.mockRejectedValueOnce(new Error("db detail"));
    const err = await render();
    expect(err).toContain('data-testid="ca-error"');
    expect(err).not.toContain("db detail");
    await expect(render({ hub: "55555555-5555-4555-8555-555555555555" })).rejects.toThrow("NEXT_NOT_FOUND");
    mocks.authorized.mockResolvedValue([]);
    await expect(render()).rejects.toThrow("NEXT_NOT_FOUND");
  });

  it("Checkpoint B: HUB stop is clearable only by the Owner, channel stop settable by manager, current-page bulk + approvals link", async () => {
    const owner = await render();
    expect(owner).toContain('data-testid="ca-stop-hub"');
    expect(owner).toContain("Gỡ Stop");
    expect(owner).toContain("Đặt Stop");
    expect(owner).toContain('data-testid="ca-bulk"');
    expect(owner).toContain("tối đa 50");
    expect(owner).not.toMatch(/chọn tất cả|select all/i);
    expect(owner).toContain('data-testid="ca-open-approvals"');
    mocks.loadWorkspace.mockResolvedValue({ workspace: { id: WS, name: "W", role: "editor" } });
    const manager = await render();
    expect(manager).not.toContain("Gỡ Stop");
    expect(manager).toContain("Chỉ Owner gỡ được Stop này.");
  });
  it("OD-3: HUB Stop set/clear is Owner-only; manager/viewer see none (channel scope unaffected)", async () => {
    const hubBlock = (h: string) => h.slice(h.indexOf('data-testid="ca-hub-stop"'), h.indexOf('data-testid="ca-hub-stop"') + 1500);
    mocks.rows.mockResolvedValue({ items: [], hasMore: false, hubStop: { ...hubStop, active: false } });
    expect(hubBlock(await render())).toContain("Đặt Stop");
    mocks.rows.mockResolvedValue({ items: [], hasMore: false, hubStop });
    expect(hubBlock(await render())).toContain("Gỡ Stop");
    mocks.loadWorkspace.mockResolvedValue({ workspace: { id: WS, name: "W", role: "editor" } });
    mocks.rows.mockResolvedValue({ items: [], hasMore: false, hubStop: { ...hubStop, active: false } });
    const inactive = hubBlock(await render());
    expect(inactive).not.toContain("Đặt Stop");
    expect(inactive).not.toContain("Gỡ Stop");
    mocks.rows.mockResolvedValue({ items: [], hasMore: false, hubStop });
    const active = hubBlock(await render());
    expect(active).not.toContain("Gỡ Stop");
    expect(active).toContain("Chỉ Owner gỡ được Stop này.");
    mocks.rows.mockResolvedValue({ items: [row], hasMore: false, hubStop });
    expect(await render()).toContain("Đặt Stop"); // manager keeps channel-scope control
  });
  it("links to the CP08 queue view; mobile/desktop structure: stacked list, >=44px targets, dark classes", async () => {
    const html = await render();
    expect(html).toContain("/approvals?view=cp08");
    expect(html).toContain('data-testid="ca-list"');
    expect(html).toContain("min-h-11");
    expect(html).toContain("dark:");
    expect(html).not.toMatch(/<table/);
  });
  it("viewer: no stop/bulk/select controls (read-only)", async () => {
    mocks.authorized.mockResolvedValue([{ id: HUB, name: "Tennis", role: "viewer" }]);
    const html = await render();
    expect(html).not.toContain("Đặt Stop");
    expect(html).not.toContain('data-testid="ca-bulk"');
    expect(html).not.toContain("ca-select-");
  });
  it("unreadable hub stop => 'không xác định', no control", async () => {
    mocks.rows.mockResolvedValue({ items: [row], hasMore: false, hubStop: null });
    expect(await render()).toContain('data-testid="ca-stop-hub-unknown"');
  });
});
