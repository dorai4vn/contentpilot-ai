import type { Metadata } from "next";

import { sportsControlTarget } from "@/lib/sports-news/control-target";
import { parseNewsroomQuery } from "@/lib/sports-news/newsroom-query";
import { NewsroomFilters, NewsroomList, NewsroomPager, newsroomScope } from "../../_components/newsroom";
import { SemanticEventLog } from "../../_components/semantic-event-log";
import { listNewsroom, recentEventDecisions } from "../../_lib/football-news";
import { loadWorkspace } from "../../_lib/load";

export const metadata: Metadata = { title: "Luồng tin bóng đá" };

export default async function NewsFeedPage({ params, searchParams }: PageProps<"/w/[workspaceId]/news">) {
  const { workspaceId } = await params;
  const { workspace } = await loadWorkspace(workspaceId, `/w/${workspaceId}/news`);
  const { query, rejected } = parseNewsroomQuery(await searchParams);
  const base = `/w/${workspace.id}/news`;
  const [page, decisions] = await Promise.all([listNewsroom(workspace.id, query, { projectId: sportsControlTarget(workspace.id)?.projectId ?? null }), recentEventDecisions(workspace.id, 20)]);
  return (
    <div className="football-page">
      <div className="football-page-header">
        <div><p className="football-eyebrow">Football HUB</p><h1>Newsroom</h1><p>Tin RSS đã ghi nhận, mới nhất trước, {newsroomScope(query)}. Tin cũ hơn vẫn được lưu — chọn khoảng ngày (tối đa 30 ngày) để xem.</p></div>
      </div>
      <section className="football-panel" aria-label="Tin RSS">
        <NewsroomFilters query={query} action={base} />
        {rejected.length ? <p className="cp-notice" role="status">Một số tham số lọc không hợp lệ nên đã bị bỏ qua: {rejected.join(", ")}.</p> : null}
        <NewsroomList page={page} workspaceId={workspace.id} />
        <NewsroomPager page={page} query={query} base={base} />
      </section>
      <section className="football-panel" aria-label="Dedup Log">
        <div className="football-panel-heading"><div><h2>Dedup Log</h2><p>20 kết quả kiểm tra trùng tin gần nhất <span className="football-news-meta">· Không áp dụng bộ lọc Newsroom</span></p></div></div>
        <SemanticEventLog items={decisions} />
      </section>
    </div>
  );
}
