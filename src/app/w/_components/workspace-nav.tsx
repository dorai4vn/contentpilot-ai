"use client";

import { ArrowLeft, Bot, ClipboardCheck, LayoutDashboard, Newspaper, PanelsTopLeft, Settings, Settings2, type LucideIcon } from "lucide-react";
import Link from "next/link";
import { usePathname } from "next/navigation";

/** Roadmap items without a backend yet: shown as non-interactive text, never as links (no fake data). */
const COMING_SOON = ["Social Channels", "Content Profiles", "Publishing Queue", "Analytics"];

type NavItem = { href: string; label: string; icon: LucideIcon; testId: string; match: (path: string) => boolean };

export function WorkspaceNav({ workspaceId, workspaceName, roleLabel, pendingCount, automationAvailable }: {
  workspaceId: string;
  workspaceName: string;
  roleLabel: string;
  pendingCount: number | null;
  automationAvailable: boolean;
}) {
  const pathname = usePathname() ?? "";
  const base = `/w/${workspaceId}`;
  const globalItems: NavItem[] = [
    { href: base, label: "Overview", icon: LayoutDashboard, testId: "nav-overview", match: (path) => path === base },
  ];
  const newsItems: NavItem[] = [
    { href: `${base}/news`, label: "Newsroom", icon: Newspaper, testId: "nav-news", match: (path) => path.startsWith(`${base}/news`) },
    { href: `${base}/approvals`, label: "Chờ duyệt", icon: ClipboardCheck, testId: "nav-approvals", match: (path) => path.startsWith(`${base}/approvals`) },
    ...(automationAvailable ? [{ href: `${base}/automation`, label: "Auto Post", icon: Settings2, testId: "nav-automation", match: (path: string) => path.startsWith(`${base}/automation`) }] : []),
  ];
  const studioItems: NavItem[] = [
    { href: `${base}/studio`, label: "Nội dung", icon: PanelsTopLeft, testId: "nav-studio", match: (path) => path.startsWith(`${base}/studio`) || path.startsWith(`${base}/p/`) || path.startsWith(`${base}/posts/`) },
    { href: `${base}/agent`, label: "AI Agent", icon: Bot, testId: "nav-agent", match: (path) => path.startsWith(`${base}/agent`) },
  ];
  const footerItems: NavItem[] = [
    { href: `${base}/settings`, label: "Cài đặt", icon: Settings, testId: "nav-settings", match: (path) => path.startsWith(`${base}/settings`) },
  ];

  function links(items: NavItem[]) {
    return items.map(({ href, label, icon: Icon, testId, match }) => {
      const active = match(pathname);
      return (
        <Link key={href} href={href} aria-current={active ? "page" : undefined} data-testid={testId}
          className={`football-nav-link ${active ? "is-active" : ""}`}>
          <Icon size={18} aria-hidden="true" /><span>{label}</span>
          {testId === "nav-approvals" && pendingCount ? <span className="football-nav-count" data-testid="nav-approvals-count" aria-label={`${pendingCount} yêu cầu chờ duyệt`}>{pendingCount}</span> : null}
        </Link>
      );
    });
  }

  return (
    <aside className="football-sidebar">
      <div className="football-sidebar-inner">
        <Link href="/dashboard?all=1" className="football-back"><ArrowLeft size={15} aria-hidden="true" /> Không gian làm việc</Link>
        <div className="football-workspace"><span className="football-workspace-mark" aria-hidden="true">{workspaceName.trim().charAt(0).toUpperCase() || "W"}</span><span><strong>{workspaceName}</strong><small>{roleLabel}</small></span></div>
        <nav aria-label="Điều hướng chính" className="football-navigation">
          <div className="football-nav-group">{links(globalItems)}</div>
          <div className="football-nav-group"><p>Social Automation</p><p className="football-nav-hub">Football HUB</p>{links(newsItems)}
            <ul className="football-nav-soon" aria-label="Sắp có">
              {COMING_SOON.map((label) => <li key={label} data-testid="nav-soon"><span>{label}</span><small>Sắp có</small></li>)}
            </ul>
          </div>
          <div className="football-nav-group"><p>Content Studio</p>{links(studioItems)}</div>
        </nav>
        <nav aria-label="Cài đặt không gian làm việc" className="football-sidebar-footer" data-testid="sidebar-footer">{links(footerItems)}</nav>
      </div>
    </aside>
  );
}
