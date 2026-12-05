import { Search } from "lucide-react";
import Link from "next/link";

import { formatDubaiStamp } from "@/lib/sports-news/dubai-time";
import { FAILURE_LABELS } from "@/lib/sports-news/monitor-view";
import { listSources } from "@/lib/sports-news/rss-sources";

import { addSource, editSource, setSourceStatus } from "../[workspaceId]/news/source-actions";

import type { SourcesData } from "../_lib/sources";

export const NEWSROOM_TABS = [["newsroom", "Newsroom"], ["sources", "RSS Sources"]] as const;

export function NewsroomTabs({ base, active }: { base: string; active: "newsroom" | "sources" }) {
  return (
    <nav className="cp-tabs" aria-label="Newsroom">
      {NEWSROOM_TABS.map(([key, label]) => (
        <Link key={key} href={key === "newsroom" ? base : `${base}?tab=sources`} aria-current={key === active ? "page" : undefined} className={key === active ? "is-active" : ""}>{label}</Link>
      ))}
    </nav>
  );
}

const HEALTH: Record<string, string> = { ok: "OK", failed: "Failed", fetching: "Fetching", "not-recorded": "—", retired: "—" };

const NOTICES: Record<string, string> = {
  added: "Source added. It is read from the next auto scan.", saved: "Source saved.", enabled: "Source enabled.", disabled: "Source disabled.",
  archived: "Source archived. Its history is kept.", invalid: "Check the name and URL.", url: "Enter a valid https URL.", https: "Only https URLs are allowed.",
  private: "That address is not allowed.", duplicate: "That source already exists.", limit: "Limit reached: max 20 sources per scan (11 built-in + 9 custom). More needs an owner decision.", last: "At least one source must stay enabled.",
  changed: "The source changed meanwhile. Reload and retry.", missing: "Source not found.", forbidden: "Only Owner or Admin can manage sources.",
  unavailable: "Source management is unavailable.", error: "Could not save. Try again.",
};

function Fields({ workspaceId, row }: { workspaceId: string; row?: { key: string; version: number | null; name: string; section?: string; url: string } }) {
  return (
    <>
      <input type="hidden" name="workspaceId" value={workspaceId} />
      {row ? <><input type="hidden" name="key" value={row.key} /><input type="hidden" name="version" value={row.version ?? 1} /></> : null}
      <label>Name<input name="name" required maxLength={60} defaultValue={row?.name} /></label>
      <label>Section<input name="section" maxLength={60} defaultValue={row?.section} placeholder="optional" /></label>
      <label className="cp-source-url">RSS URL<input name="url" type="url" required maxLength={200} defaultValue={row?.url} placeholder="https://example.com/feed.xml" /></label>
    </>
  );
}

/** Configured state (built-ins + custom sources) is shown separately from observed health (latest recorded scan). Unknown = dash. */
export function SourcesTable({ data, search, workspaceId, notice }: { data: SourcesData; search: string; workspaceId: string; notice?: string }) {
  const needle = search.trim().toLowerCase();
  const listing = data.listing ?? listSources([]);
  const rows = listing.filter((row) => !needle || `${row.name} ${row.section ?? ""} ${new URL(row.url).host}`.toLowerCase().includes(needle));
  const stamp = data.scan ? formatDubaiStamp(Date.parse(data.scan.startedAt)) : null;
  const manage = data.canManage === true;
  const enabled = listing.filter((row) => row.status === "active").length;
  return (
    <>
      <div className="cp-sources-bar">
        <form method="get" role="search" aria-label="Search sources" className="cp-search cp-sources-search">
          <Search size={14} aria-hidden="true" />
          <input type="hidden" name="tab" value="sources" />
          <input type="search" name="sq" defaultValue={search} maxLength={80} placeholder="Search sources" aria-label="Search sources" />
        </form>
        <p className="football-news-meta">{rows.length}/{listing.length} sources · {enabled} enabled · Max 20 per scan · Last scan: {stamp ?? "—"}</p>
        {manage ? (
          <details className="cp-add-source">
            <summary>+ Add Source</summary>
            <form action={addSource} className="cp-source-form" aria-label="Add source">
              <Fields workspaceId={workspaceId} />
              <button type="submit">Add</button>
              <p className="football-news-meta">https only. Used from the next auto scan.</p>
            </form>
          </details>
        ) : null}
      </div>
      {notice && NOTICES[notice] ? <p className="cp-notice" role="status" data-testid="source-notice">{NOTICES[notice]}</p> : null}
      {data.storeUnavailable ? <p className="cp-notice" role="status">Source management is unavailable; showing the built-in sources only.</p> : null}
      {data.readFailed ? <p className="cp-notice" role="status">Health could not be read; shown as “—”, not as healthy.</p> : null}
      {rows.length === 0 ? <div className="football-empty">No source matches the search.</div> : (
        <div className="cp-dedup-wrap">
          <table className="cp-table cp-sources" data-testid="rss-sources">
            <thead><tr><th scope="col">Source</th><th scope="col">Configured</th><th scope="col">Health (last scan)</th><th scope="col">Accepted</th>{manage ? <th scope="col">Actions</th> : null}</tr></thead>
            <tbody>
              {rows.map((row) => {
                const observed = row.status === "active" ? data.scan?.rows.get(row.key) : undefined;
                const state = observed?.state ?? "not-recorded";
                const label = row.status === "active" ? "Configured" : row.status === "disabled" ? "Disabled" : "Archived";
                return (
                  <tr key={`${row.key}-${row.status}`} data-source={row.key} data-status={row.status} data-kind={row.kind}>
                    <td className="cp-source-name"><strong>{row.name}</strong>{row.section ? <span className="football-news-meta"> · {row.section}</span> : null}<span className="cp-source-host">{new URL(row.url).host}</span></td>
                    <td><span className={`cp-badge ${row.status === "active" ? "cp-badge-sent" : ""}`}>{label}</span></td>
                    <td><span className={`cp-badge ${state === "failed" ? "cp-badge-failed" : state === "ok" ? "cp-badge-sent" : ""}`}>{HEALTH[state]}</span>{observed?.failure ? <span className="football-news-meta"> {FAILURE_LABELS[observed.failure] ?? observed.failure}</span> : null}</td>
                    <td>{observed?.accepted ?? "—"}</td>
                    {manage ? (
                      <td className="cp-source-actions">
                        {row.status !== "archived" ? (
                          <form action={setSourceStatus}>
                            <input type="hidden" name="workspaceId" value={workspaceId} /><input type="hidden" name="key" value={row.key} />
                            <input type="hidden" name="status" value={row.status === "active" ? "disabled" : "active"} />
                            <button type="submit">{row.status === "active" ? "Disable" : "Enable"}</button>
                          </form>
                        ) : null}
                        {row.kind === "custom" && row.status !== "archived" ? (
                          <>
                            <details className="cp-edit-source"><summary>Edit</summary>
                              <form action={editSource} className="cp-source-form" aria-label={`Edit ${row.name}`}><Fields workspaceId={workspaceId} row={row} /><button type="submit">Save</button></form>
                            </details>
                            <form action={setSourceStatus}>
                              <input type="hidden" name="workspaceId" value={workspaceId} /><input type="hidden" name="key" value={row.key} /><input type="hidden" name="status" value="archived" />
                              <button type="submit">Archive</button>
                            </form>
                          </>
                        ) : null}
                      </td>
                    ) : null}
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
      <p className="cp-foot cp-sources-foot">Changes apply from the next auto scan (cadence set in Auto Post); this tab never fetches RSS. <Link href={`/w/${workspaceId}/automation`}>Auto Post</Link></p>
    </>
  );
}
