import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({ loadWorkspace: vi.fn(), getHub: vi.fn(), getHubRole: vi.fn() }));
vi.mock("server-only", () => ({}));
vi.mock("next/navigation", () => ({ notFound: () => { throw new Error("NEXT_NOT_FOUND"); } }));
vi.mock("../../../../_lib/load", () => ({ loadWorkspace: mocks.loadWorkspace, routeId: (v: string) => v }));
vi.mock("@/lib/hubs/queries", () => ({ getHub: mocks.getHub }));
vi.mock("@/lib/channels/queries", () => ({
  getHubRole: mocks.getHubRole, listChannels: vi.fn().mockResolvedValue({ items: [], hasMore: false }),
  listGroups: vi.fn().mockResolvedValue([]), listGrants: vi.fn().mockResolvedValue([]), listMemberIdentities: vi.fn().mockResolvedValue(new Map()),
  countEnabledChannels: vi.fn().mockResolvedValue(0),
  getFacebookAppReview: vi.fn().mockResolvedValue(false),
}));
vi.mock("@/lib/channels/crypto", () => ({ credentialKeyConfigured: () => false }));
vi.mock("@/lib/workspaces/queries", () => ({ listWorkspaceMembers: vi.fn().mockResolvedValue([]) }));
// The CP08 summary is an async server component (own tests in channel-automation); a static render cannot await it.
vi.mock("../../../channel-automation/summary", () => ({ AutomationSummary: () => <aside data-testid="ca-summary" /> }));
vi.mock("./channel-manager", () => ({ ChannelManager: () => null, AccessManager: () => null }));

import HubChannelsPage from "./page";

const WS = "22222222-2222-4222-8222-222222222222";
const HUB = "33333333-3333-4333-8333-333333333333";
const hub = (o = {}) => ({ id: HUB, workspaceId: WS, projectId: "p", name: "Tennis", slug: "tennis", description: null, status: "active", inert: true, createdAt: "", ...o });
const render = async () => renderToStaticMarkup(await HubChannelsPage({ params: Promise.resolve({ workspaceId: WS, hubId: HUB }), searchParams: Promise.resolve({}) } as never));

beforeEach(() => {
  vi.clearAllMocks();
  mocks.getHubRole.mockResolvedValue("viewer");
  mocks.loadWorkspace.mockResolvedValue({ workspace: { id: WS, name: "W", role: "member" } });
});

describe("HUB channels page labels", () => {
  it("uses the canonical Football HUB label only for the existing Football HUB", async () => {
    mocks.getHub.mockResolvedValue(hub({ name: "legacy", inert: false }));
    const html = await render();
    expect(html).toContain("Football HUB");
    expect(html).toMatch(/data-testid="channels-hub-context"[^>]*>Football HUB<\/a>/);
    expect(html).toContain("Channel Management");
  });
  it("uses the actual HUB name for a non-Football HUB (breadcrumb and context line)", async () => {
    mocks.getHub.mockResolvedValue(hub());
    const html = await render();
    expect(html).not.toContain("Football HUB");
    expect(html).toMatch(/data-testid="channels-hub-context"[^>]*>Tennis<\/a>/);
    expect(html).not.toContain("HUB: Tennis"); // no duplicate HUB line next to the breadcrumb
    expect(html).toMatch(/<a [^>]*>Tennis<\/a>/);
  });
});
