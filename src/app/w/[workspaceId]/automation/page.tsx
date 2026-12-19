import { AlertTriangle, ChartColumn, History, MonitorDot, Settings2, SlidersHorizontal, Send } from "lucide-react";
import type { Metadata } from "next";
import Link from "next/link";

import { resolveRoutedTarget } from "@/lib/sports-news/control-target";
import { createClient } from "@/lib/supabase/server";

import { ModuleHeader, globalModuleCrumbs } from "../../_components/module-header";
import { loadWorkspace } from "../../_lib/load";
import { parseAnalytics, parseMonitor } from "@/lib/sports-news/monitor-view";
import { readStored, summarizeSources } from "@/lib/sports-news/rss-sources";
import { AutomationSummary } from "../channel-automation/summary";
import { listAuthorizedHubs } from "@/lib/channel-automation/queries";
import { listHubs } from "@/lib/hubs/queries";
import { LiveMonitor } from "./live-monitor";
import { PublicationAnalytics } from "./publication-analytics";
import { emergencyStop, resetScoring, saveScoring, setAutomationMode, setDeliveryRoute } from "./actions";

export const metadata: Metadata = { title: "Auto Post" };

export default async function AutomationPage({ params, searchParams }: PageProps<"/w/[workspaceId]/automation">) {
  const { workspaceId } = await params;
  const query = await searchParams;
  const { workspace } = await loadWorkspace(workspaceId, `/w/${workspaceId}/automation`);
  const client = await createClient();
  const target = await resolveRoutedTarget(client, workspace.id);
  if (!target) return <div className="football-page module-page"><ModuleHeader icon={Settings2} title="Auto Post" breadcrumbs={globalModuleCrumbs(workspace, "Auto Post")} description="RSS chưa được cấu hình cho không gian này." /></div>;

  const channelsResult = workspace.role === "owner"
    ? await client.from("social_channels").select("id,name,target_ref").eq("workspace_id", workspace.id).eq("platform", "telegram").eq("status", "active").eq("credential_status", "active").order("name").limit(50)
    : null;
  const [windowResult, projectResult, destinationResult, scoringResult, modeResult, eventsResult, monitorResult, analyticsResult, sourcesResult] = await Promise.all([
    client.rpc("read_sports_auto_publish_control", {
      p_workspace_id: target.workspaceId, p_project_id: target.projectId, p_destination_id: target.destinationId,
    }),
    client.from("content_projects").select("name").eq("workspace_id", workspace.id).eq("id", target.projectId).maybeSingle(),
    client.from("publishing_destinations").select("name,target_ref").eq("workspace_id", workspace.id).eq("id", target.destinationId).maybeSingle(),
    client.from("sports_news_scoring_configs").select("version,threshold,reach_weight,importance_weight,freshness_weight,engagement_weight,fallback_mode")
      .eq("workspace_id", workspace.id).eq("project_id", target.projectId).maybeSingle(),
    client.rpc("get_sports_automation_mode", { p_workspace_id: workspace.id, p_project_id: target.projectId }),
    client.rpc("list_sports_automation_events", { p_workspace_id: workspace.id, p_project_id: target.projectId }),
    // FN12: read-only; a monitoring failure never breaks the controls below.
    client.rpc("get_sports_automation_monitor", { p_workspace_id: workspace.id, p_project_id: target.projectId }),
    client.rpc("get_sports_publication_analytics", { p_workspace_id: workspace.id, p_project_id: target.projectId, p_days: 7 }),
    // CP02.1: read-only; keeps recorded scan rows labelled with the real (current + historical) source names.
    client.rpc("list_sports_rss_sources", { p_workspace_id: workspace.id, p_project_id: target.projectId }),
  ]);
  if (windowResult.error || projectResult.error || destinationResult.error || scoringResult.error || modeResult.error || eventsResult.error) throw new Error("automation_control_read_failed");
  const active = windowResult.data?.[0] ?? null;
  const current = modeResult.data?.[0] ?? { mode: "off", daily_quota: 20, version: 0, updated_at: null, scan_interval_hours: 2, posts_per_scan: 2, last_scan_at: null };
  const mode = current.mode === "semi" || current.mode === "auto" ? current.mode : "off";
  // FN10: the database already returns only the newest 5 visible events; the cap is a defensive UI guard.
  const events = (eventsResult.data ?? []).slice(0, 5);
  const when = (value: string) => new Date(value).toLocaleString("vi-VN", { timeZone: "Asia/Dubai", dateStyle: "short", timeStyle: "short" });
  const scoring = scoringResult.data;
  const canManage = workspace.role === "owner" || workspace.role === "admin";
  // Read-only CP08 summary for the first HUB the viewer may open (RLS decides; none/error = no summary).
  const summaryHub = await listHubs(workspace.id).then((hs) => listAuthorizedHubs(workspace.id, hs.filter((h) => h.status === "active"))).then((a) => a[0] ?? null).catch(() => null);

  return (
    <div className="football-page module-page">
      <ModuleHeader icon={Settings2} title="Auto Post" breadcrumbs={globalModuleCrumbs(workspace, "Auto Post")} description="Tự động đăng tin mỗi ngày trên các kênh social." />
      <p className="text-sm"><Link className="inline-flex min-h-11 items-center font-medium text-indigo-600 hover:underline" href={`/w/${workspace.id}/channel-automation`} data-testid="auto-post-open-channel-automation">Cấu hình tự động theo kênh → Channel Automation</Link></p>
      {summaryHub ? <AutomationSummary workspaceId={workspace.id} hubId={summaryHub.id} hubName={summaryHub.name} /> : null}
      {query.status ? <p role="status" className="football-feedback">{query.status === "mode-auto" ? "Đã chuyển sang Auto Publish. Chỉ áp dụng cho bài tạo từ bây giờ." : query.status === "mode-semi" ? "Đã chuyển sang Semi Publish. Bài mới chờ duyệt trước khi gửi." : query.status === "mode-off" ? "Đã tắt Auto Post. Không quét RSS, không gọi AI và không gửi bài." : query.status === "route-dynamic" ? "Đã chọn kênh Telegram làm tuyến gửi. Auto Post vẫn Off." : query.status === "route-legacy" ? "Đã quay về tuyến cũ. Auto Post vẫn Off." : query.status === "scoring" ? "Đã lưu tiêu chuẩn xuất bản. Áp dụng từ lượt quét tiếp theo." : "Đã lưu."}</p> : null}
      {query.error ? <p role="alert" className="football-feedback is-error">Không lưu được cấu hình. Kiểm tra quyền và giới hạn rồi thử lại.</p> : null}
      <section className="football-group" aria-labelledby="group-live-monitor">
        <h2 id="group-live-monitor" className="football-group-title"><MonitorDot size={24} strokeWidth={2} aria-hidden="true" />Live Monitor</h2>
      <LiveMonitor sources={summarizeSources(readStored(sourcesResult))} monitor={monitorResult?.error ? null : parseMonitor(monitorResult?.data)} mode={mode} lastScanAt={current.last_scan_at} intervalHours={current.scan_interval_hours} dailyQuota={current.daily_quota} postsPerScan={current.posts_per_scan} activeSince={mode === "auto" && active ? active.starts_at : null} />
      <section className="football-panel p-6" aria-label="Cấu hình chấm điểm">
        <div className="flex flex-wrap items-center justify-between gap-3"><div><h3 className="football-feature-title"><SlidersHorizontal size={18} strokeWidth={2} aria-hidden="true" />Tiêu chuẩn xuất bản</h3><p className="mt-1 text-sm text-slate-600">Áp dụng từ lượt quét tiếp theo. Bài cũ giữ điểm và cấu hình lúc được chấm.</p></div><span className="text-xs text-slate-500">Phiên bản {scoring?.version ?? 0}</span></div>
        {canManage ? <>
          <form action={saveScoring} className="football-control-form" data-testid="scoring-form">
            <input type="hidden" name="workspaceId" value={workspace.id} />
            <label>Threshold (0–10)<input name="threshold" type="number" min="0" max="10" step="0.1" defaultValue={scoring?.threshold ?? 8} required /></label>
            <label>Popularity (%)<input name="reach" type="number" min="0" max="100" step="1" defaultValue={scoring?.reach_weight ?? 30} required /></label>
            <label>Importance (%)<input name="importance" type="number" min="0" max="100" step="1" defaultValue={scoring?.importance_weight ?? 25} required /></label>
            <label>Recency (%)<input name="freshness" type="number" min="0" max="100" step="1" defaultValue={scoring?.freshness_weight ?? 25} required /></label>
            <label>Engagement (%)<input name="engagement" type="number" min="0" max="100" step="1" defaultValue={scoring?.engagement_weight ?? 20} required /></label>
            <label>Fallback mode<select name="fallback" defaultValue={scoring?.fallback_mode ?? "highest"}><option value="highest">Lấy tin điểm cao nhất</option><option value="strict">Không chọn tin</option></select></label>
            <button type="submit" className="football-action">Lưu</button>
          </form>
          <form action={resetScoring} className="mt-4"><input type="hidden" name="workspaceId" value={workspace.id} /><button type="submit" className="football-reset">Đặt lại 8 điểm · 30/25/25/20</button></form>
        </> : <p className="mt-4 text-sm text-slate-600">Ngưỡng {scoring?.threshold ?? 8}/10 · Trọng số {scoring?.reach_weight ?? 30}/{scoring?.importance_weight ?? 25}/{scoring?.freshness_weight ?? 25}/{scoring?.engagement_weight ?? 20} · {scoring?.fallback_mode === "strict" ? "Chỉ lấy tin đạt ngưỡng" : "Lấy tin điểm cao nhất nếu chưa đạt ngưỡng"}</p>}
      </section>
      {canManage ? <section className="football-panel p-6" aria-label="Phương thức xuất bản">
        <h3 className="football-feature-title"><Send size={18} strokeWidth={2} aria-hidden="true" />Phương thức xuất bản</h3>
        <p className="mt-2 text-sm text-slate-600">Đổi chế độ không tự gửi lại bài cũ. Auto chỉ áp dụng cho bài tạo sau thời điểm bật.</p>
        <form action={setAutomationMode} className="football-mode-form" data-testid="mode-form">
          <input type="hidden" name="workspaceId" value={workspace.id} />
          <fieldset className="football-mode-options">
            <legend className="sr-only">Phương thức xuất bản</legend>
            <label><input type="radio" name="mode" value="auto" defaultChecked={mode === "auto"} required /><span><strong>Auto Publish</strong>Tự quét RSS, chấm điểm, loại trùng, viết caption, xử lý ảnh và gửi liên tục cho đến khi đổi chế độ. Trùng đã xác nhận vẫn bị chặn.</span></label>
            <label><input type="radio" name="mode" value="semi" defaultChecked={mode === "semi"} /><span><strong>Semi Publish</strong>Tự quét, chấm điểm, loại trùng, viết caption và xử lý ảnh; người duyệt phải phê duyệt trước khi gửi.</span></label>
            <label><input type="radio" name="mode" value="off" defaultChecked={mode === "off"} /><span><strong>Off</strong>Dừng quét RSS, gọi AI, xử lý ảnh và gửi bài trước mọi cuộc gọi ngoài. Việc đang chạy dừng ở điểm kiểm tra an toàn.</span></label>
          </fieldset>
          <div className="football-mode-limits">
          <label className="football-quota">Daily Limit — bài mỗi ngày (1–120)<input name="dailyQuota" type="number" min="1" max="120" step="1" defaultValue={current.daily_quota} required /></label>
          <label className="football-quota">Scan Interval — giờ giữa hai lượt quét (2–24, bước 2)<input name="scanIntervalHours" type="number" min="2" max="24" step="2" defaultValue={current.scan_interval_hours} required /></label>
          <label className="football-quota">Posts per Scan — bài mỗi lượt, tổng mọi nguồn (1–10)<input name="postsPerScan" type="number" min="1" max="10" step="1" defaultValue={current.posts_per_scan} required /></label>
          </div>
          <button type="submit" className="football-action">Lưu</button>
        </form>
      </section> : null}
      {workspace.role === "owner" ? <section className="football-panel p-6" aria-label="Tuyến gửi">
        <h3 className="football-feature-title"><Send size={18} strokeWidth={2} aria-hidden="true" />Tuyến gửi Telegram</h3>
        <p className="mt-2 text-sm text-slate-600">Hiện tại: {target.route === "dynamic" ? "Social Channel đã chọn" : "Tuyến cũ (mặc định)"}. Chỉ đổi được khi Auto Post đang Off và không còn bài chờ gửi. Không tự động quay lại tuyến cũ.</p>
        <form action={setDeliveryRoute} className="football-control-form" data-testid="route-form">
          <input type="hidden" name="workspaceId" value={workspace.id} />
          <label>Kênh Telegram<select name="channelId" defaultValue={target.channelId ?? ""} disabled={mode !== "off"}>
            <option value="">Tuyến cũ (legacy)</option>
            {(channelsResult?.data ?? []).map((channel) => <option key={channel.id} value={channel.id}>{channel.name}</option>)}
          </select></label>
          <button type="submit" name="route" value="dynamic" className="football-action" disabled={mode !== "off"}>Dùng kênh đã chọn</button>
          <button type="submit" name="route" value="legacy" className="football-reset" disabled={mode !== "off" || target.route === "legacy"}>Quay về tuyến cũ</button>
        </form>
        {target.route === "dynamic" ? <p className="mt-2 text-xs text-slate-500">Semi/Auto trên tuyến kênh chỉ gửi bằng token của kênh đã chọn và được kiểm tra lại (tuyến, phiên bản, thông tin xác thực, Off) ngay trước mỗi lần gửi.</p> : null}
      </section> : null}
      {canManage && mode === "auto" ? <section className="football-panel p-6" aria-label="Dừng khẩn cấp"><h3 className="football-feature-title"><AlertTriangle size={18} strokeWidth={2} aria-hidden="true" /> Emergency Stop</h3><p className="mt-2 text-sm text-slate-600">Dừng tự đăng ngay và chuyển về Off: không quét RSS, không gọi AI, không gửi bài.</p><form action={emergencyStop} className="mt-4"><input type="hidden" name="workspaceId" value={workspace.id} /><input type="hidden" name="dailyQuota" value={current.daily_quota} /><input type="hidden" name="scanIntervalHours" value={current.scan_interval_hours} /><input type="hidden" name="postsPerScan" value={current.posts_per_scan} /><button type="submit" className="football-stop">Dừng khẩn cấp (Off)</button></form></section> : null}
      </section>
      <section className="football-group" aria-labelledby="group-analytics">
        <h2 id="group-analytics" className="football-group-title"><ChartColumn size={24} strokeWidth={2} aria-hidden="true" />Analytics</h2>
      <PublicationAnalytics analytics={analyticsResult?.error ? null : parseAnalytics(analyticsResult?.data)} dailyQuota={current.daily_quota} />
      <section className="football-panel p-6" aria-label="Nhật ký chế độ">
        <h3 className="football-feature-title"><History size={18} strokeWidth={2} aria-hidden="true" />Lịch sử thao tác</h3>
        {events.length ? <ul className="football-mode-log">{events.map((event, index) => <li key={`${event.created_at}-${index}`}><time dateTime={event.created_at}>{when(event.created_at)}</time><span>{event.from_mode.toUpperCase()} → {event.to_mode.toUpperCase()} · {event.daily_quota}/ngày{event.scan_interval_hours ? ` · ${event.scan_interval_hours}h · ${event.posts_per_scan} bài/lượt` : ""}</span></li>)}</ul> : <p className="mt-2 text-sm text-slate-600">Chưa có thay đổi chế độ nào.</p>}
      </section>
      </section>
    </div>
  );
}
