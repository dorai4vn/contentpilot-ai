import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";

import { feedKey, sportsFeeds } from "@/lib/sports-news/sources";

import { NewsroomTabs, SourcesTable } from "./sources-tab";

vi.mock("next/link", () => ({ default: ({ href, children, ...rest }: { href: string; children: React.ReactNode }) => <a href={href} {...rest}>{children}</a> }));

const none = { configured: false, scan: null, readFailed: false };
const scanData = {
  configured: true, readFailed: false,
  scan: { startedAt: "2026-12-01T09:00:00Z", finishedAt: "2026-12-01T09:01:00Z", rows: new Map([
    [feedKey(sportsFeeds[0].url), { id: feedKey(sportsFeeds[0].url), label: "a", state: "ok" as const, accepted: 3, durationMs: 5, failure: null }],
    [feedKey(sportsFeeds[1].url), { id: feedKey(sportsFeeds[1].url), label: "b", state: "failed" as const, accepted: null, durationMs: 5, failure: "timeout" }],
  ]) },
};

describe("RSS Sources tab", () => {
  it("renders tabs with aria-current", () => {
    const html = renderToStaticMarkup(<NewsroomTabs base="/w/ws1/news" active="sources" />);
    expect(html).toContain('href="/w/ws1/news?tab=sources"');
    expect(html).toMatch(/aria-current="page"[^>]*>RSS Sources/);
  });
  it("lists every configured source with dashes when no scan is recorded", () => {
    const html = renderToStaticMarkup(<SourcesTable data={none} search="" workspaceId="ws1" />);
    expect(html.match(/data-source=/g)).toHaveLength(sportsFeeds.length);
    expect(html).toContain("Last scan: —");
    expect(html).not.toContain(">OK<");
  });
  it("separates configured state from observed health", () => {
    const html = renderToStaticMarkup(<SourcesTable data={scanData} search="" workspaceId="ws1" />);
    expect(html).toContain(">OK<");
    expect(html).toContain(">Failed<");
    expect(html).toContain("Hết thời gian chờ");
    expect(html).not.toContain("Add source");
  });
  it("filters by search and never renders images", () => {
    const html = renderToStaticMarkup(<SourcesTable data={none} search="tuoitre" workspaceId="ws1" />);
    expect(html.match(/data-source=/g)).toHaveLength(1);
    expect(html).not.toContain("<img");
  });
});
