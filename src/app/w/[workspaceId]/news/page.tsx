import type { Metadata } from "next";

import { Newspaper } from "lucide-react";

import { sportsControlTarget } from "@/lib/sports-news/control-target";
import { parseNewsroomQuery } from "@/lib/sports-news/newsroom-query";
import { ModuleHeader, globalModuleCrumbs } from "../../_components/module-header";
import { NewsroomFilters, NewsroomList, NewsroomPager, newsroomScope } from "../../_components/newsroom";
import { NewsroomTabs, SourcesTable } from "../../_components/sources-tab";
import { SemanticEventLog } from "../../_components/semantic-event-log";
import { listNewsroom, recentEventDecisions } from "../../_lib/football-news";
import { loadWorkspace } from "../../_lib/load";
import { loadNewsroomSources, loadSources } from "../../_lib/sources";

export const metadata: Metadata = { title: "Luồng tin bóng đá" };

export default async function NewsFeedPage({ params, searchParams }: PageProps<"/w/[workspaceId]/news">) {
  const { workspaceId } = await params;
  const { workspace } = await loadWorkspace(workspaceId, `/w/${workspaceId}/news`);
  const raw = await searchParams;
  const base = `/w/${workspace.id}/news`;
  if (raw.tab === "sources") {
    const sq = typeof raw.sq === "string" ? raw.sq.slice(0, 80) : "";
    const sources = await loadSources(workspace.id, workspace.role);
    return (
      <div className="football-page module-page">
        <ModuleHeader icon={Newspaper} title="Newsroom" breadcrumbs={globalModuleCrumbs(workspace, "Newsroom")} description="Nguồn RSS và tin bóng đá đã ghi nhận." />
        <NewsroomTabs base={base} active="sources" />
        <section className="football-panel" aria-label="RSS Sources"><SourcesTable data={sources} search={sq} workspaceId={workspace.id} notice={typeof raw.notice === "string" ? raw.notice : undefined} /></section>
      </div>
    );
  }
  const sources = await loadNewsroomSources(workspace.id);
  const { query, rejected } = parseNewsroomQuery(raw, undefined, sources);
  const [page, decisions] = await Promise.all([listNewsroom(workspace.id, query, { projectId: sportsControlTarget(workspace.id)?.projectId ?? null }), recentEventDecisions(workspace.id, 20)]);
  return (
    <div className="football-page module-page">
      <ModuleHeader icon={Newspaper} title="Newsroom" breadcrumbs={globalModuleCrumbs(workspace, "Newsroom")}
        description={<>Tin RSS mới nhất trước, {newsroomScope(query)}.</>}
        help={{ summary: "Về dữ liệu hiển thị", children: <p>Tin cũ hơn vẫn được lưu — chọn khoảng ngày (tối đa 30 ngày) để xem.</p> }} />
      <NewsroomTabs base={base} active="newsroom" />
      <section className="football-panel" aria-label="Tin RSS">
        <NewsroomFilters query={query} action={base} sources={sources} />
        {rejected.length ? <p className="cp-notice" role="status">Một số tham số lọc không hợp lệ nên đã bị bỏ qua: {rejected.join(", ")}.</p> : null}
        <NewsroomList page={page} workspaceId={workspace.id} />
        <NewsroomPager page={page} query={query} base={base} />
      </section>
      <section className="football-panel cp-dedup-panel" aria-label="Dedup Log">
        <div className="football-panel-heading"><div><h2>Dedup Log</h2><p>20 quyết định gần nhất của workspace, qua các lượt quét <span className="football-news-meta">· Không áp dụng bộ lọc Newsroom</span></p></div></div>
        <SemanticEventLog items={decisions} />
      </section>
    </div>
  );
}
