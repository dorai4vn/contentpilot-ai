import { Search } from "lucide-react";
import Link from "next/link";

import { formatDubaiStamp } from "@/lib/sports-news/dubai-time";
import { FAILURE_LABELS, feedLabel } from "@/lib/sports-news/monitor-view";
import { feedKey, sportsFeeds } from "@/lib/sports-news/sources";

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

/** Configured (static catalog) is shown separately from observed health (latest recorded scan). Unknown = dash. */
export function SourcesTable({ data, search, workspaceId }: { data: SourcesData; search: string; workspaceId: string }) {
  const needle = search.trim().toLowerCase();
  const rows = sportsFeeds.map((feed, index) => ({ feed, index, id: feedKey(feed.url) }))
    .filter(({ feed, index }) => !needle || `${feedLabel(index)} ${new URL(feed.url).host}`.toLowerCase().includes(needle));
  const stamp = data.scan ? formatDubaiStamp(Date.parse(data.scan.startedAt)) : null;
  return (
    <>
      <div className="cp-sources-bar">
        <form method="get" role="search" aria-label="Search sources" className="cp-search cp-sources-search">
          <Search size={14} aria-hidden="true" />
          <input type="hidden" name="tab" value="sources" />
          <input type="search" name="sq" defaultValue={search} maxLength={80} placeholder="Search sources" aria-label="Search sources" />
        </form>
        <p className="football-news-meta">{rows.length}/{sportsFeeds.length} sources · Last scan: {stamp ?? "—"}</p>
      </div>
      {data.readFailed ? <p className="cp-notice" role="status">Health could not be read; shown as “—”, not as healthy.</p> : null}
      {rows.length === 0 ? <div className="football-empty">No source matches the search.</div> : (
        <div className="cp-dedup-wrap">
          <table className="cp-table cp-sources" data-testid="rss-sources">
            <thead><tr><th scope="col">Source</th><th scope="col">Configured</th><th scope="col">Health (last scan)</th><th scope="col">Accepted</th></tr></thead>
            <tbody>
              {rows.map(({ feed, index, id }) => {
                const observed = data.scan?.rows.get(id);
                const state = observed?.state ?? "not-recorded";
                return (
                  <tr key={id} data-source={id}>
                    <td className="cp-source-name"><strong>{feed.name}</strong>{feed.section ? <span className="football-news-meta"> · {feed.section}</span> : null}<span className="cp-source-host">{new URL(feed.url).host}</span></td>
                    <td><span className="cp-badge cp-badge-sent">Configured</span></td>
                    <td><span className={`cp-badge ${state === "failed" ? "cp-badge-failed" : state === "ok" ? "cp-badge-sent" : ""}`}>{HEALTH[state]}</span>{observed?.failure ? <span className="football-news-meta"> {FAILURE_LABELS[observed.failure] ?? observed.failure}</span> : null}</td>
                    <td>{observed?.accepted ?? "—"}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
      <p className="cp-foot cp-sources-foot">Sources are defined in the app configuration and scanned by Auto Post; this tab never fetches RSS. <Link href={`/w/${workspaceId}/automation`}>Auto Post</Link></p>
    </>
  );
}
