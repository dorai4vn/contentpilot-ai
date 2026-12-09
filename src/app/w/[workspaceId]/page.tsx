import { ArrowRight } from "lucide-react";
import { SoccerBall } from "../_components/soccer-ball-icon";
import type { Metadata } from "next";
import Link from "next/link";

import { controlCenterEntryEnabled } from "@/lib/workspaces/entry";

import { FootballNewsList } from "../_components/football-news-list";
import { OperationsOverview } from "../_components/operations-overview";
import { recentFootballNews } from "../_lib/football-news";
import { loadWorkspace } from "../_lib/load";
import { loadOverview } from "../_lib/overview";

export const metadata: Metadata = { title: "Tổng quan" };

export default async function WorkspaceOverview({ params }: PageProps<"/w/[workspaceId]">) {
  const { workspaceId } = await params;
  const { workspace } = await loadWorkspace(workspaceId, `/w/${workspaceId}`);

  // CP01 rollback (CONTROL_CENTER_ENTRY=off): the pre-CP01 Overview, unchanged.
  if (!controlCenterEntryEnabled(process.env.CONTROL_CENTER_ENTRY)) {
    const news = await recentFootballNews(workspace.id, 6);
    return (
      <div className="football-page" data-testid="legacy-overview">
        <div className="football-page-header">
          <div>
            <p className="football-eyebrow">Social Automation</p>
            <h1>Tổng quan</h1>
            <p>Tin bóng đá mới được hệ thống quét trong {workspace.name}.</p>
          </div>
          <Link href={`/w/${workspace.id}/news`} className="football-action">Xem luồng tin <ArrowRight size={16} aria-hidden="true" /></Link>
        </div>
        <section className="football-panel" aria-labelledby="latest-news-title">
          <div className="football-panel-heading">
            <span className="football-panel-icon"><SoccerBall size={19} aria-hidden="true" /></span>
            <div><h2 id="latest-news-title">Tin mới nhất</h2><p>Dữ liệu RSS đã được ghi nhận</p></div>
          </div>
          <FootballNewsList items={news} workspaceId={workspace.id} />
        </section>
      </div>
    );
  }

  const data = await loadOverview(workspace.id);
  return <OperationsOverview data={data} workspaceId={workspace.id} />;
}
