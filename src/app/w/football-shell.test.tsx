import { renderToStaticMarkup } from "react-dom/server";
import { expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({ loadWorkspace: vi.fn(), listNewsroom: vi.fn(), recentEventDecisions: vi.fn() }));
vi.mock("server-only", () => ({}));
vi.mock("@/app/w/_lib/load", () => ({ loadWorkspace: mocks.loadWorkspace }));
vi.mock("@/app/w/_lib/football-news", () => ({ listNewsroom: mocks.listNewsroom, recentEventDecisions: mocks.recentEventDecisions }));

import NewsFeedPage from "./[workspaceId]/news/page";

it("shows real workspace news and dedup evidence in the Newsroom view", async () => {
  mocks.loadWorkspace.mockResolvedValue({ workspace: { id: "workspace-1", name: "Tin thể thao" } });
  // CP02: the Newsroom page now reads one server page via listNewsroom (replaces the fixed "30 recent" list).
  mocks.listNewsroom.mockResolvedValue({ atFirstPage: true, hasOlder: false, hasNewer: false, rows: [{
    source_url: "https://thanhnien.vn/fixture.htm", project_id: "7c100000-0000-0000-0000-000000000001", host: "thanhnien.vn", title: "Nam Định gặp CAHN", score: 8.6,
    created_at: "2026-11-27T01:00:00Z", post_id: null, has_image: false, event_key: null, evidence: null, publication: [], dedup: [], publicationComplete: true, dedupTotal: 0, dedupComplete: true,
  }] });
  mocks.recentEventDecisions.mockResolvedValue([{
    source_url: "https://b.vn/dup", decision: "duplicate", created_at: "2026-11-27T02:00:00Z",
    reasons: [{ code: "same_team_pair", detail: "bayern vs lille" }, { code: "same_event_key", detail: null }],
    matchedSourceUrl: "https://a.vn/orig", matchedTitle: "Lille hạ Bayern 1-0",
  }]);
  const params = Promise.resolve({ workspaceId: "workspace-1" });
  const feed = renderToStaticMarkup(await NewsFeedPage({ params, searchParams: Promise.resolve({}) } as never));

  // CP01: the Overview page is covered by overview.test.tsx; this test keeps the Newsroom (news route) assertions.
  expect(feed).toContain("https://thanhnien.vn/fixture.htm");
  expect(mocks.listNewsroom).toHaveBeenCalledWith("workspace-1", expect.objectContaining({ days: 7, cursor: null }), { projectId: null });
  expect(feed).toContain("7 ngày gần nhất");
  expect(feed).toContain("Trùng tin");
  expect(feed).not.toContain("Bỏ qua (trùng sự kiện)");
  expect(feed).toContain("Cùng cặp đội");
  expect(feed).toContain("Lille hạ Bayern 1-0");
});
