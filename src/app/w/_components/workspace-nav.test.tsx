import { readFileSync } from "node:fs";
import { join } from "node:path";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";

let mockPath = "/w/ws1";
vi.mock("next/navigation", () => ({ usePathname: () => mockPath }));

import { WorkspaceNav, trapIndex } from "./workspace-nav";

function render(path: string, automationAvailable = true, legacy = false) {
  mockPath = path;
  return renderToStaticMarkup(
    <WorkspaceNav workspaceId="ws1" workspaceName="Demo" roleLabel="Owner" pendingCount={2} automationAvailable={automationAvailable} legacy={legacy} />,
  );
}

describe("WorkspaceNav", () => {
  it("puts Settings in its own footer, outside the Content Studio group", () => {
    const html = render("/w/ws1");
    const footerStart = html.indexOf('data-testid="sidebar-footer"');
    expect(footerStart).toBeGreaterThan(html.indexOf("Content Studio"));
    const settings = html.indexOf('data-testid="nav-settings"');
    expect(settings).toBeGreaterThan(footerStart);
    expect(html.match(/data-testid="nav-settings"/g)).toHaveLength(1);
    expect(html).toContain('href="/w/ws1/settings"');
    // Settings must not sit between the Studio group header and the footer.
    const studioChunk = html.slice(html.indexOf("Content Studio"), footerStart);
    expect(studioChunk).not.toContain("nav-settings");
  });

  it("keeps every other nav item", () => {
    const html = render("/w/ws1");
    for (const id of ["overview", "news", "approvals", "automation", "studio", "agent"]) {
      expect(html).toContain(`data-testid="nav-${id}"`);
    }
    expect(render("/w/ws1", false)).not.toContain('data-testid="nav-automation"');
  });

  it("marks Settings active with aria-current only on the settings route", () => {
    const active = render("/w/ws1/settings");
    expect(active).toMatch(/aria-current="page"[^>]*data-testid="nav-settings"/);
    expect(render("/w/ws1/news")).not.toMatch(/aria-current="page"[^>]*data-testid="nav-settings"/);
  });

  it("#107: groups and order — Tổng quan standalone, Social Automation, Content Studio, Control Center, Settings footer; uniform rows", () => {
    mockPath = "/w/ws1";
    const html = renderToStaticMarkup(<WorkspaceNav workspaceId="ws1" workspaceName="Demo" roleLabel="Owner" pendingCount={0} automationAvailable
      channelHubs={[{ id: "h1", name: "Football", inert: false }]} />);
    const at = (t: string) => html.indexOf(t);
    const order = ['data-testid="nav-overview"', ">Social Automation<", 'data-testid="nav-news"', 'data-testid="nav-channel-automation"', 'data-testid="nav-analytics"', 'data-testid="nav-automation"', 'data-testid="nav-approvals"',
      ">Content Studio<", 'data-testid="nav-studio"', 'data-testid="nav-agent"', ">Control Center<", 'data-testid="nav-channels-h1"', 'data-testid="nav-profiles-h1"', 'data-testid="nav-settings"'];
    order.forEach((t, i) => { expect(at(t), t).toBeGreaterThan(-1); if (i) expect(at(t), t).toBeGreaterThan(at(order[i - 1])); });
    for (const label of ["Tổng quan", "Newsroom", "Channel Automation", "Analytics", "Auto Post", "Bài chờ duyệt", "Nội dung", "AI Agent", "Channel Management", "Content Profile"]) expect(html).toContain(`<span>${label}`);
    const rows = html.match(/<a [^>]*football-nav-link[^>]*>.*?<\/a>/g) ?? [];
    const ids = rows.map((r) => /data-testid="(nav-[^"]+)"/.exec(r)?.[1]);
    // single authorized HUB: 9 modules + Settings footer
    expect(ids).toEqual(["nav-overview", "nav-news", "nav-channel-automation", "nav-analytics", "nav-automation", "nav-approvals", "nav-studio", "nav-agent", "nav-channels-h1", "nav-profiles-h1", "nav-settings"]);
    for (const r of rows) expect(r.match(/<svg[^>]*width="18"/g)).toHaveLength(1); // one 18px icon per row (mobile menu icon is outside the rows)
  });

  it("#107: hides inactive roadmap placeholders (Publishing Queue, Analytics) from the primary nav — no 'Sắp có', no fake links", () => {
    const html = render("/w/ws1");
    for (const label of ["Publishing Queue", "Analytics", "Sắp có", "nav-soon"]) expect(html).not.toContain(label);
    expect(html).not.toContain("Content Profiles");
    expect(html).not.toContain("Football HUB");
    expect(html).toContain("Social Automation");
    expect(html).toContain('href="/dashboard?all=1"');
  });

  it("QC05: renders a closed, labelled drawer toggle and keeps the desktop sidebar markup", () => {
    const html = render("/w/ws1/news");
    expect(html).toMatch(/data-testid="nav-menu-button"/);
    expect(html).toContain('aria-controls="cp-nav-drawer"');
    expect(html).toContain('aria-expanded="false"');
    expect(html).toContain('id="cp-nav-drawer"');
    expect(html).not.toContain('role="dialog"'); // dialog semantics only while the drawer is open on mobile
    expect(html).not.toContain("nav-backdrop");
    expect(html).toMatch(/aria-current="page"[^>]*data-testid="nav-news"/);
  });

  it("QC05: focus trap wraps in both directions", () => {
    expect(trapIndex(4, 3, false)).toBe(0);
    expect(trapIndex(4, 0, true)).toBe(3);
    expect(trapIndex(4, 1, false)).toBe(2);
    expect(trapIndex(4, 2, true)).toBe(1);
    expect(trapIndex(4, -1, false)).toBe(0);
    expect(trapIndex(4, -1, true)).toBe(3);
    expect(trapIndex(0, 0, false)).toBe(-1);
  });

  it("QC07: legacy (rollback) restores the pre-CP01 navigation without the drawer or roadmap items", () => {
    const html = render("/w/ws1", true, true);
    for (const text of ["Tổng quan", "Luồng tin", "Trợ lý AI", "Bóng đá"]) expect(html).toContain(text);
    for (const text of ["Newsroom", "Football HUB", "Sắp có", "nav-menu-button", "Social Automation"]) expect(html).not.toContain(text);
    expect(html).toContain('href="/dashboard"');
    expect(html).not.toContain("dashboard?all=1");
  });
});

describe("WorkspaceNav Social Channels (CP04.1)", () => {
  const channelHubs = [{ id: "h1", name: "Football", inert: false }, { id: "h2", name: "Tennis", inert: true }];
  const renderWith = (hubsForChannels: typeof channelHubs, legacy = false) => {
    mockPath = "/w/ws1/hubs/h2/channels";
    return renderToStaticMarkup(<WorkspaceNav workspaceId="ws1" workspaceName="Demo" roleLabel="Admin" pendingCount={0} automationAvailable channelHubs={hubsForChannels} legacy={legacy} />);
  };
  it("activates Channel Management with links to authorized HUBs only", () => {
    const html = renderWith(channelHubs);
    expect(html).toContain('href="/w/ws1/hubs/h1/channels"');
    expect(html).toMatch(/aria-current="page"[^>]*data-testid="nav-channels-h2"/);
    expect(html).not.toContain("Sắp có");
  });
  it("CP05/#107: activates Content Profile only for authorized HUBs, with HUB context only when several are authorized", () => {
    const multi = renderWith(channelHubs);
    expect(multi).toContain('href="/w/ws1/hubs/h1/profiles"');
    expect(multi).toContain('data-testid="nav-control-center"');
    expect(multi).toContain("Content Profile");
    expect(multi).not.toContain("Hồ sơ nội dung");
    const single = renderWith([channelHubs[0]]);
    expect(single).toContain('href="/w/ws1/hubs/h1/profiles"');
    expect(single.match(/Content Profile/g)).toHaveLength(1);
    expect(renderWith([])).not.toContain("/profiles");
    expect(renderWith(channelHubs, true)).not.toContain("Content Profile");
  });
  it("labels the link 'Channel Management' (not the HUB name) and keeps HUB context only when several HUBs are authorized", () => {
    const multi = renderWith(channelHubs);
    expect(multi).toContain("Channel Management");
    expect(multi).toContain("Football</small>");
    expect(multi).toContain("Tennis</small>");
    const single = renderWith([channelHubs[0]]);
    expect(single).toContain("Channel Management");
    expect(single).not.toContain("Football</small>");
  });
  it("orders Social Automation as Newsroom → Auto Post → Bài chờ duyệt", () => {
    const html = renderWith(channelHubs);
    const i = (t: string) => html.indexOf(t);
    expect(i('data-testid="nav-news"')).toBeGreaterThan(-1);
    expect(i('data-testid="nav-news"')).toBeLessThan(i('data-testid="nav-automation"'));
    expect(i('data-testid="nav-automation"')).toBeLessThan(i('data-testid="nav-approvals"'));
    expect(html).toContain("Bài chờ duyệt");
  });
  it("UX-03: Social Automation has four same-level items in the design order Newsroom → Channel Automation → Auto Post → Bài chờ duyệt", () => {
    const html = renderWith(channelHubs);
    const order = ["nav-news", "nav-channel-automation", "nav-automation", "nav-approvals"].map((id) => html.indexOf(`data-testid="${id}"`));
    expect(order.every((i) => i > -1)).toBe(true);
    expect([...order].sort((a, b) => a - b)).toEqual(order);
    expect(html).toContain('href="/w/ws1/channel-automation"');
    // no entry without an authorized HUB or in the legacy shell (never a "coming soon" item)
    expect(renderWith([])).not.toContain("nav-channel-automation");
    expect(renderWith(channelHubs, true)).not.toContain("nav-channel-automation");
  });
  it("renders nothing for Social Channels without an authorized HUB, and in legacy mode", () => {
    expect(renderWith([])).not.toContain("nav-control-center");
    expect(renderWith(channelHubs, true)).not.toContain("nav-control-center");
  });
});

describe("WorkspaceNav HUB group (CP03)", () => {
  const hubs = [{ id: "f", name: "Football", inert: false }, { id: "t", name: "Tennis", inert: true }];
  const withHubs = (legacy = false) => {
    mockPath = "/w/ws1/hubs/t";
    return renderToStaticMarkup(<WorkspaceNav workspaceId="ws1" workspaceName="Demo" roleLabel="Owner" pendingCount={0} automationAvailable hubs={hubs} legacy={legacy} />);
  };
  it("lists new HUBs only (the existing Football HUB keeps its own group) and marks the active one", () => {
    const html = withHubs();
    expect(html).toContain('href="/w/ws1/hubs/t"');
    expect(html).not.toContain('href="/w/ws1/hubs/f"');
    expect(html).toMatch(/aria-current="page"[^>]*data-testid="nav-hub-t"/);
    for (const id of ["news", "approvals", "automation", "studio", "agent", "settings"]) expect(html).toContain(`data-testid="nav-${id}"`);
  });
  it("renders no HUB group without new HUBs or in legacy mode", () => {
    expect(render("/w/ws1")).not.toContain('data-testid="nav-hubs"');
    expect(withHubs(true)).not.toContain('data-testid="nav-hubs"');
  });
});

describe("UX-01 Owner description copy (static source check)", () => {
  const read = (rel: string) => readFileSync(join(process.cwd(), rel), "utf8");
  it("Channel Management and Content Profile pages carry the Owner's verbatim descriptions", () => {
    expect(read("src/app/w/[workspaceId]/hubs/[hubId]/channels/page.tsx")).toContain("Quản lý, kết nối và phân nhóm các kênh theo brand, nền tảng mạng xã hội.");
    expect(read("src/app/w/[workspaceId]/hubs/[hubId]/profiles/page.tsx")).toContain("Cài đặt nội dung theo từng profile, tùy biến văn phong, giọng điệu, độ dài, emoji, hashtag, CTA...");
  });
});
