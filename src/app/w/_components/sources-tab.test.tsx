import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";

import { listSources } from "@/lib/sports-news/rss-sources";
import { feedKey, sportsFeeds } from "@/lib/sports-news/sources";

import { NewsroomTabs, SourcesTable } from "./sources-tab";

vi.mock("../[workspaceId]/news/source-actions", () => ({ addSource: vi.fn(), editSource: vi.fn(), setSourceStatus: vi.fn() }));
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

  describe("CP02.1 management", () => {
    const listing = listSources([
      { kind: "custom", feed_key: "aaaaaaa1", name: "My Blog", section: "News", url: "https://blog.example.com/f.xml", status: "active", version: 3, updated_at: "2026-12-05T00:00:00Z" },
      { kind: "custom", feed_key: "aaaaaaa2", name: "Old Blog", section: null, url: "https://old.example.com/f.xml", status: "archived", version: 2, updated_at: "2026-12-05T00:00:00Z" },
      { kind: "builtin", feed_key: feedKey(sportsFeeds[0].url), name: null, section: null, url: null, status: "disabled", version: 1, updated_at: "2026-12-05T00:00:00Z" },
    ]);
    const base = { configured: true, scan: null, readFailed: false, listing };
    it("shows + Add Source, edit, enable/disable and archive only to Owner/Admin, and never a scan button", () => {
      const html = renderToStaticMarkup(<SourcesTable data={{ ...base, canManage: true }} search="" workspaceId="ws1" />);
      expect(html).toContain("+ Add Source");
      expect(html).toContain(">Edit<");
      expect(html).toContain(">Archive<");
      expect(html).toContain(">Enable<");
      expect(html).toContain(">Disable<");
      expect(html).toContain('type="url"');
      expect(html).not.toMatch(/scan now|manual scan|run scan/i);
      const viewer = renderToStaticMarkup(<SourcesTable data={{ ...base, canManage: false }} search="" workspaceId="ws1" />);
      expect(viewer).not.toContain("+ Add Source");
      expect(viewer).not.toContain(">Archive<");
      expect(viewer).not.toContain('name="url"');
    });
    it("keeps all 11 built-ins, shows disabled/archived state and no fabricated health", () => {
      const html = renderToStaticMarkup(<SourcesTable data={{ ...base, canManage: false }} search="" workspaceId="ws1" />);
      expect(html.match(/data-kind="builtin"/g)).toHaveLength(11);
      expect(html).toContain('data-status="disabled"');
      expect(html).toContain('data-status="archived"');
      expect(html).not.toContain(">OK<");
    });
    it("hides management and says so when the source store is unavailable", () => {
      const html = renderToStaticMarkup(<SourcesTable data={{ configured: true, scan: null, readFailed: false, storeUnavailable: true, canManage: false }} search="" workspaceId="ws1" />);
      expect(html).toContain("Source management is unavailable");
      expect(html).not.toContain("+ Add Source");
    });
    it("renders only known notice codes", () => {
      expect(renderToStaticMarkup(<SourcesTable data={base} search="" workspaceId="ws1" notice="duplicate" />)).toContain("That source already exists.");
      expect(renderToStaticMarkup(<SourcesTable data={base} search="" workspaceId="ws1" notice="<script>" />)).not.toContain("<script>");
    });
  });
});
