import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({ loadWorkspace: vi.fn(), loadOverview: vi.fn() }));
vi.mock("server-only", () => ({}));
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh: vi.fn() }), usePathname: () => "/w/workspace-1" }));
vi.mock("@/app/w/_lib/load", () => ({ loadWorkspace: mocks.loadWorkspace }));
vi.mock("@/app/w/_lib/overview", () => ({ loadOverview: mocks.loadOverview }));

import Overview from "./[workspaceId]/page";

const base = { fn12Configured: true, collectedToday: 5, pending: 2, news: [], modeRow: { mode: "semi", lastScanAt: "2026-12-01T08:00:00Z", intervalHours: 2, dailyQuota: 20, postsPerScan: 2 }, monitor: null, analytics: null, events: [] };

async function render(data: unknown) {
  mocks.loadWorkspace.mockResolvedValue({ workspace: { id: "workspace-1", name: "Tin" } });
  mocks.loadOverview.mockResolvedValue(data);
  return renderToStaticMarkup(await Overview({ params: Promise.resolve({ workspaceId: "workspace-1" }) } as never));
}

describe("Operations Overview", () => {
  it("renders the four KPIs and never turns unknown into 0", async () => {
    const html = await render(base);
    for (const id of ["kpi-collected", "kpi-pending", "kpi-published", "kpi-failed"]) expect(html).toContain(`data-testid="${id}"`);
    expect(html).toMatch(/data-testid="kpi-published" data-known="no"/);
    expect(html).toMatch(/data-testid="kpi-failed" data-known="no"/);
    expect(html).toMatch(/data-testid="kpi-collected" data-known="yes"/);
    expect(html).toContain("Chưa có dữ liệu");
    expect(html).not.toContain("38");
  });
  it("shows a real zero as 0 and links pending approvals", async () => {
    const html = await render({ ...base, collectedToday: 0, pending: 3 });
    expect(html).toMatch(/data-testid="kpi-collected" data-known="yes"[\s\S]*?cp-kpi-value">0</);
    expect(html).toContain('href="/w/workspace-1/approvals"');
  });
  it("handles an unconfigured Auto Post and does not offer mode toggles", async () => {
    const html = await render({ ...base, fn12Configured: false, modeRow: null });
    expect(html).toContain("chưa được cấu hình");
    expect(html).not.toContain('name="mode"');
    expect(html).not.toContain("<form");
  });
  it("shows an error state when monitor reads fail and an empty state without data", async () => {
    expect(await render(base)).toContain("Không đọc được dữ liệu giám sát");
    const html = await render({ ...base, news: null });
    expect(html).toContain("Không đọc được danh sách tin");
  });
  it("lists recent news from real rows", async () => {
    const html = await render({ ...base, news: [{ source_url: "https://a.vn/x", title: "Tin thật", created_at: "2026-12-01T01:00:00Z", score: 8, has_image: false, assessment: null, post_id: null }] });
    expect(html).toContain("Tin thật");
  });
});
