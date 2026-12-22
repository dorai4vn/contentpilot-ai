"use client";

import { ArrowLeft, Bot, ChartColumn, Radio, CalendarClock, ClipboardCheck, Layers, LayoutDashboard, Menu, PanelsTopLeft, Settings, Settings2, SlidersHorizontal, X, type LucideIcon } from "lucide-react";
import Link from "next/link";
import { SoccerBall } from "./soccer-ball-icon";
import { usePathname } from "next/navigation";
import { useEffect, useRef, useState, useSyncExternalStore } from "react";

const MOBILE_QUERY = "(max-width: 767px)";
const subscribeMobile = (notify: () => void) => {
  const query = window.matchMedia(MOBILE_QUERY);
  query.addEventListener("change", notify);
  return () => query.removeEventListener("change", notify);
};
const mobileNow = () => window.matchMedia(MOBILE_QUERY).matches;

/** Focus trap helper (pure, unit tested): index to focus when Tab / Shift+Tab is pressed inside the drawer. */
export function trapIndex(count: number, current: number, shift: boolean): number {
  if (count <= 0) return -1;
  if (current < 0) return shift ? count - 1 : 0;
  return shift ? (current === 0 ? count - 1 : current - 1) : (current === count - 1 ? 0 : current + 1);
}

const FOCUSABLE = 'a[href], button:not([disabled]), [tabindex]:not([tabindex="-1"])';

/**
 * Roadmap items without a backend yet (Publishing Queue, Analytics) are intentionally NOT in the primary navigation
 * (owner decision, #107); they stay on the roadmap (docs/product) and no route is removed.
 */

type NavItem = { hint?: string; href: string; label: string; icon: LucideIcon; testId: string; match: (path: string) => boolean };

export type NavHub = { id: string; name: string; inert: boolean };

export function WorkspaceNav({ workspaceId, workspaceName, roleLabel, pendingCount, automationAvailable, hubs = [], channelHubs = [], legacy = false }: {
  workspaceId: string;
  workspaceName: string;
  roleLabel: string;
  pendingCount: number | null;
  automationAvailable: boolean;
  /** Active HUBs of the workspace (CP03). Inert HUBs link to their detail page; the existing Football HUB keeps its pages. */
  hubs?: NavHub[];
  /** HUBs whose Social Channels the current user may open (decided server-side by hub_access_role; Owner = all, Admin/Member = granted only). */
  channelHubs?: NavHub[];
  /** Rollback: CONTROL_CENTER_ENTRY=off renders the pre-CP01 navigation (old labels/groups, no drawer, no roadmap items). */
  legacy?: boolean;
}) {
  const pathname = usePathname() ?? "";
  const base = `/w/${workspaceId}`;
  const isMobile = useSyncExternalStore(subscribeMobile, mobileNow, () => false);
  // Open state is tied to the path it was opened on, so navigating anywhere closes the drawer without an effect.
  const [openPath, setOpenPath] = useState<string | null>(null);
  const drawerOpen = !legacy && isMobile && openPath === pathname;
  const asideRef = useRef<HTMLElement>(null);
  const menuRef = useRef<HTMLButtonElement>(null);
  const close = () => setOpenPath(null);

  useEffect(() => {
    if (!drawerOpen) return;
    const aside = asideRef.current;
    const opener = menuRef.current;
    const previousOverflow = document.body.style.overflow;
    document.body.style.overflow = "hidden"; // scroll lock
    aside?.querySelector<HTMLElement>(FOCUSABLE)?.focus();
    const onKey = (event: KeyboardEvent) => {
      if (event.key === "Escape") { event.preventDefault(); setOpenPath(null); return; }
      if (event.key !== "Tab" || !aside) return;
      const items = [...aside.querySelectorAll<HTMLElement>(FOCUSABLE)];
      const target = trapIndex(items.length, items.indexOf(document.activeElement as HTMLElement), event.shiftKey);
      if (target >= 0) { event.preventDefault(); items[target].focus(); }
    };
    document.addEventListener("keydown", onKey);
    return () => { document.removeEventListener("keydown", onKey); document.body.style.overflow = previousOverflow; opener?.focus(); };
  }, [drawerOpen]);
  const globalItems: NavItem[] = legacy ? [] : [
    { href: base, label: "Tổng quan", icon: LayoutDashboard, testId: "nav-overview", match: (path) => path === base },
  ];
  const newsItems: NavItem[] = [
    ...(legacy ? [{ href: base, label: "Tổng quan", icon: LayoutDashboard, testId: "nav-overview", match: (path: string) => path === base }] : []),
    { href: `${base}/news`, label: legacy ? "Luồng tin" : "Newsroom", icon: SoccerBall, testId: "nav-news", match: (path) => path.startsWith(`${base}/news`) },
    // CP08 Phase 7: per-channel automation; same authorization as Control Center (a HUB the user may open), never a "coming soon" entry.
    ...(!legacy && channelHubs.length > 0 ? [{ href: `${base}/channel-automation`, label: "Channel Automation", icon: CalendarClock, testId: "nav-channel-automation", match: (path: string) => path.startsWith(`${base}/channel-automation`) }] : []),
    // CP09: delivery analytics; same authorization as Channel Automation (a HUB the user may open).
    ...(!legacy && channelHubs.length > 0 ? [{ href: `${base}/analytics`, label: "Analytics", icon: ChartColumn, testId: "nav-analytics", match: (path: string) => path.startsWith(`${base}/analytics`) }] : []),
    ...(automationAvailable ? [{ href: `${base}/automation`, label: "Auto Post", icon: Settings2, testId: "nav-automation", match: (path: string) => path.startsWith(`${base}/automation`) }] : []),
    { href: `${base}/approvals`, label: legacy ? "Chờ duyệt" : "Bài chờ duyệt", icon: ClipboardCheck, testId: "nav-approvals", match: (path) => path.startsWith(`${base}/approvals`) },
  ];
  // Existing (non-inert) Football HUB is already covered by the Social Automation group above; only list new HUBs here.
  const hubItems: NavItem[] = hubs.filter((h) => h.inert).map((h) => {
    const href = `${base}/hubs/${h.id}`;
    return { href, label: h.name, icon: Layers, testId: `nav-hub-${h.id}`, match: (path: string) => path.startsWith(href) };
  });
  const channelItems: NavItem[] = channelHubs.map((h) => {
    const href = `${base}/hubs/${h.id}/channels`;
    return { href, label: "Channel Management", hint: channelHubs.length > 1 ? h.name : undefined, icon: Radio, testId: `nav-channels-${h.id}`, match: (path: string) => path.startsWith(href) };
  });
  // Content Profiles (CP05): same authorization as Social Channels (hub_access_role); no access => no entry (never a fake "coming soon").
  const profileItems: NavItem[] = channelHubs.map((h) => {
    const href = `${base}/hubs/${h.id}/profiles`;
    return { href, label: "Content Profile", hint: channelHubs.length > 1 ? h.name : undefined, icon: SlidersHorizontal, testId: `nav-profiles-${h.id}`, match: (path: string) => path.startsWith(href) };
  });
  // Control Center: HUB-scoped management entries (same authorization: hub_access_role). Order: Channel Management, Content Profile.
  const controlItems: NavItem[] = [...channelItems, ...profileItems];
  const studioItems: NavItem[] = [
    { href: `${base}/studio`, label: "Nội dung", icon: PanelsTopLeft, testId: "nav-studio", match: (path) => path.startsWith(`${base}/studio`) || path.startsWith(`${base}/p/`) || path.startsWith(`${base}/posts/`) },
    { href: `${base}/agent`, label: legacy ? "Trợ lý AI" : "AI Agent", icon: Bot, testId: "nav-agent", match: (path) => path.startsWith(`${base}/agent`) },
  ];
  const footerItems: NavItem[] = [
    { href: `${base}/settings`, label: "Cài đặt", icon: Settings, testId: "nav-settings", match: (path) => path.startsWith(`${base}/settings`) },
  ];

  function links(items: NavItem[]) {
    return items.map(({ href, label, hint, icon: Icon, testId, match }) => {
      const active = match(pathname);
      return (
        <Link key={href} href={href} aria-current={active ? "page" : undefined} data-testid={testId}
          className={`football-nav-link ${active ? "is-active" : ""}`}>
          <Icon size={18} aria-hidden="true" /><span>{label}{hint ? <small className="football-nav-hint"> · {hint}</small> : null}</span>
          {testId === "nav-approvals" && pendingCount ? <span className="football-nav-count" data-testid="nav-approvals-count" aria-label={`${pendingCount} yêu cầu chờ duyệt`}>{pendingCount}</span> : null}
        </Link>
      );
    });
  }

  const groups = (
    <nav aria-label="Điều hướng chính" className="football-navigation">
      {legacy ? null : <div className="football-nav-group">{links(globalItems)}</div>}
      <div className="football-nav-group">
        <p>{legacy ? "Bóng đá" : "Social Automation"}</p>{links(newsItems)}
      </div>
      <div className="football-nav-group"><p>Content Studio</p>{links(studioItems)}</div>
      {legacy || controlItems.length === 0 ? null : (
        <div className="football-nav-group" data-testid="nav-control-center" role="group" aria-label="Control Center">
          <p>Control Center</p>{links(controlItems)}
        </div>
      )}
      {legacy || hubItems.length === 0 ? null : <div className="football-nav-group" data-testid="nav-hubs"><p>HUB</p>{links(hubItems)}</div>}
    </nav>
  );

  return (
    <>
      {legacy ? null : (
        <div className="cp-mobilebar">
          <button ref={menuRef} type="button" className="cp-menu-button" aria-expanded={drawerOpen} aria-controls="cp-nav-drawer" data-testid="nav-menu-button" onClick={() => setOpenPath(pathname)}>
            <Menu size={18} aria-hidden="true" /><span>Menu</span>
          </button>
          <span className="cp-mobilebar-name">{workspaceName}</span>
        </div>
      )}
      {drawerOpen ? <div className="cp-backdrop" data-testid="nav-backdrop" aria-hidden="true" onClick={close} /> : null}
      <aside id="cp-nav-drawer" ref={asideRef} className={`football-sidebar ${drawerOpen ? "is-open" : ""}`}
        {...(drawerOpen ? { role: "dialog", "aria-modal": true, "aria-label": "Menu điều hướng" } : {})}
        onClick={(event) => { if ((event.target as HTMLElement).closest("a")) close(); }}>
        <div className="football-sidebar-inner">
          {drawerOpen ? <button type="button" className="cp-drawer-close" onClick={close} data-testid="nav-close"><X size={16} aria-hidden="true" /> Đóng menu</button> : null}
          <Link href={legacy ? "/dashboard" : "/dashboard?all=1"} className="football-back"><ArrowLeft size={15} aria-hidden="true" /> Không gian làm việc</Link>
          <div className="football-workspace"><span className="football-workspace-mark" aria-hidden="true">{workspaceName.trim().charAt(0).toUpperCase() || "W"}</span><span><strong>{workspaceName}</strong><small>{roleLabel}</small></span></div>
          {groups}
          <nav aria-label="Cài đặt không gian làm việc" className="football-sidebar-footer" data-testid="sidebar-footer">{links(footerItems)}</nav>
        </div>
      </aside>
    </>
  );
}
