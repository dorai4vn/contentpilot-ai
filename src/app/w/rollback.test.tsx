import { renderToStaticMarkup } from "react-dom/server";
import { afterEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({ loadWorkspace: vi.fn(), loadOverview: vi.fn(), recentFootballNews: vi.fn(), pending: vi.fn() }));
vi.mock("server-only", () => ({}));
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh: vi.fn() }), usePathname: () => "/w/ws1" }));
vi.mock("@/app/w/_lib/load", () => ({ loadWorkspace: mocks.loadWorkspace }));
vi.mock("@/app/w/_lib/overview", () => ({ loadOverview: mocks.loadOverview, pendingApprovalCount: mocks.pending }));
vi.mock("@/app/w/_lib/football-news", () => ({ recentFootballNews: mocks.recentFootballNews }));
vi.mock("@/app/_components/app-header", () => ({ AppHeader: ({ workspaceName }: { workspaceName?: string }) => <header data-testid="hdr" data-ws={workspaceName ?? "none"} /> }));

import Layout from "./[workspaceId]/layout";
import Page from "./[workspaceId]/page";

const params = Promise.resolve({ workspaceId: "ws1" });
const workspace = { id: "ws1", name: "Tin", role: "owner" };

afterEach(() => { delete process.env.CONTROL_CENTER_ENTRY; vi.clearAllMocks(); });

async function renderBoth() {
  mocks.loadWorkspace.mockResolvedValue({ user: { email: "a@b.c" }, workspace });
  mocks.pending.mockResolvedValue(0);
  mocks.recentFootballNews.mockResolvedValue([]);
  mocks.loadOverview.mockResolvedValue({ fn12Configured: false, collectedToday: 0, pending: 0, news: [], modeRow: null, monitor: null, analytics: null, events: [] });
  const layout = renderToStaticMarkup(await Layout({ params, children: <i /> } as never));
  const page = renderToStaticMarkup(await Page({ params } as never));
  return { layout, page };
}

describe("CP01 rollback scope (QC07)", () => {
  it("default: Control Center shell + Operations Overview", async () => {
    const { layout, page } = await renderBoth();
    expect(layout).toContain("cp-v2");
    expect(layout).toContain('data-ws="Tin"');
    expect(layout).toContain("nav-menu-button");
    expect(page).toContain('data-testid="operations-overview"');
    expect(mocks.loadOverview).toHaveBeenCalled();
  });
  it("CONTROL_CENTER_ENTRY=off restores the old shell AND the old Overview, with no new overview reads", async () => {
    process.env.CONTROL_CENTER_ENTRY = "off";
    const { layout, page } = await renderBoth();
    expect(layout).not.toContain("cp-v2");
    expect(layout).toContain('data-ws="none"');
    expect(layout).not.toContain("nav-menu-button");
    expect(layout).toContain("Luồng tin");
    expect(page).toContain('data-testid="legacy-overview"');
    expect(page).not.toContain("operations-overview");
    expect(mocks.loadOverview).not.toHaveBeenCalled();
    expect(mocks.recentFootballNews).toHaveBeenCalledWith("ws1", 6);
  });
  it("any other flag value keeps the Control Center on", async () => {
    process.env.CONTROL_CENTER_ENTRY = "on";
    expect((await renderBoth()).page).toContain("operations-overview");
  });
});
