import type { LucideIcon } from "lucide-react";
import { ChevronRight, Info } from "lucide-react";
import Link from "next/link";
import type { ReactNode } from "react";

import { hubDisplayName } from "@/lib/hubs/display";

/**
 * ModuleHeader — the single page-header for every active workspace module (docs/product/DESIGN_SYSTEM.md §10).
 * Presentation only: semantic tokens (globals.css `.module-*`), Inter, Lucide. One <h1>, an accessible breadcrumb
 * (`nav[aria-label="Đường dẫn"]`), a fixed icon box, a short description, an actions slot and optional collapsed
 * contextual help (capability caveats / safety warnings stay in the DOM, never removed).
 */
export type ModuleCrumb = { label: string; href?: string; testId?: string };

/** HUB-scoped modules: `Social Automation › <HUB> › <Module>`. Uses the canonical HUB label (hubDisplayName); never invents a HUB. */
export function hubModuleCrumbs(
  workspaceId: string,
  hub: { id: string; name: string; inert: boolean },
  moduleLabel: string,
  hubTestId?: string,
): ModuleCrumb[] {
  return [
    { label: "Social Automation", href: `/w/${workspaceId}` },
    { label: hubDisplayName(hub), href: `/w/${workspaceId}/hubs/${hub.id}`, testId: hubTestId },
    { label: moduleLabel },
  ];
}

/** Global (workspace-level) modules: `<Workspace> › <Module>`; no HUB is implied. */
export function globalModuleCrumbs(workspace: { id: string; name: string }, moduleLabel: string): ModuleCrumb[] {
  return [{ label: workspace.name, href: `/w/${workspace.id}` }, { label: moduleLabel }];
}

export function ModuleHeader({
  title,
  icon: Icon,
  breadcrumbs,
  description,
  actions,
  badge,
  help,
  titleTestId,
  titleContent,
}: {
  title: string;
  icon: LucideIcon;
  breadcrumbs?: ModuleCrumb[];
  description?: ReactNode;
  actions?: ReactNode;
  badge?: ReactNode;
  /** Longer caveats / warnings, collapsed by default (still rendered). */
  help?: { summary: string; children: ReactNode; testId?: string };
  titleTestId?: string;
  /** Visual override for the h1 content (e.g. hero wording); `title` stays the accessible module name. */
  titleContent?: ReactNode;
}) {
  return (
    <header className="module-header" data-testid="module-header">
      {breadcrumbs?.length ? (
        <nav aria-label="Đường dẫn" className="module-breadcrumb" data-testid="module-breadcrumb">
          <ol>
            {breadcrumbs.map((c, i) => (
              <li key={`${c.label}-${i}`}>
                {i > 0 ? <ChevronRight size={14} aria-hidden="true" /> : null}
                {c.href ? <Link href={c.href} data-testid={c.testId}>{c.label}</Link>
                  : <span aria-current="page" data-testid={c.testId}>{c.label}</span>}
              </li>
            ))}
          </ol>
        </nav>
      ) : null}
      <div className="module-header-row">
        <div className="module-header-main">
          <span className="module-icon" data-testid="module-icon"><Icon size={20} aria-hidden="true" /></span>
          <div className="module-header-text">
            <div className="module-title-line">
              <h1 className="module-title" data-testid={titleTestId}>{titleContent ?? title}</h1>
              {badge}
            </div>
            {description ? <p className="module-description">{description}</p> : null}
          </div>
        </div>
        {actions ? <div className="module-actions" data-testid="module-actions">{actions}</div> : null}
      </div>
      {help ? (
        <details className="module-help" data-testid={help.testId ?? "module-help"}>
          <summary><Info size={14} aria-hidden="true" />{help.summary}</summary>
          <div className="module-help-body">{help.children}</div>
        </details>
      ) : null}
    </header>
  );
}
