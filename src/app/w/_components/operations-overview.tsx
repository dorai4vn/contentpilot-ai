import { Activity, AlertTriangle, CheckCircle2, ClipboardCheck, Newspaper, Send, TriangleAlert } from "lucide-react";
import Link from "next/link";

import { MonitorPoller } from "@/app/w/[workspaceId]/automation/monitor-poller";
import { KIND_TEXT, MODE_TEXT, STATUS_TEXT } from "@/app/w/[workspaceId]/automation/live-monitor";
import { isStale, liveStatus, sourceRows, splitRuns, stageStates, STAGES, FAILURE_LABELS, type Analytics, type Monitor } from "@/lib/sports-news/monitor-view";
import { buildActionItems, buildKpis, dubaiDateOf } from "@/lib/sports-news/overview-model";
import { sportsFeeds } from "@/lib/sports-news/sources";

import type { loadOverview } from "../_lib/overview";

type Data = Awaited<ReturnType<typeof loadOverview>>;

const TZ = "Asia/Dubai";
const when = (iso: string) => new Date(iso).toLocaleString("vi-VN", { timeZone: TZ, dateStyle: "short", timeStyle: "short" });

function KpiCard({ label, kpi, icon: Icon, testId }: { label: string; kpi: { value: number | null; source: string; window: string }; icon: typeof Newspaper; testId: string }) {
  return (
    <article className="cp-kpi" data-testid={testId} data-known={kpi.value === null ? "no" : "yes"}>
      <div className="cp-kpi-head"><span>{label}</span><Icon size={16} aria-hidden="true" /></div>
      <p className="cp-kpi-value">{kpi.value === null ? <><span aria-hidden="true">—</span><span className="sr-only">Chưa có dữ liệu</span></> : kpi.value.toLocaleString("vi-VN")}</p>
      <p className="cp-kpi-note">{kpi.value === null ? "Chưa có dữ liệu · " : ""}{kpi.source} · {kpi.window}</p>
    </article>
  );
}

function MonitorPanel({ data, workspaceId }: { data: Data; workspaceId: string }) {
  const mode = data.modeRow?.mode ?? "off";
  const monitor: Monitor | null = data.monitor;
  const { status, run } = liveStatus(monitor, mode);
  const { scan } = splitRuns(monitor);
  const stale = Boolean(scan && monitor && isStale(scan, monitor.server_now));
  const live = mode !== "off" && status === "running";
  return (
    <section className="cp-panel" aria-labelledby="ov-monitor" data-testid="overview-monitor" data-status={status}>
      {mode !== "off" ? <MonitorPoller /> : null}
      <div className="cp-panel-head">
        <h2 id="ov-monitor"><Activity size={16} aria-hidden="true" /> Automation Live Monitor</h2>
        <span className={`football-state ${live ? "is-on" : ""}`} role="status">{STATUS_TEXT[status]}{run && status === "running" ? ` · ${KIND_TEXT[run.kind]}` : ""}</span>
      </div>
      {!data.fn12Configured ? <p className="cp-empty">Auto Post chưa được cấu hình cho không gian này nên chưa có dữ liệu giám sát.</p>
        : !monitor ? <p className="cp-empty" role="alert">Không đọc được dữ liệu giám sát. Bạn vẫn có thể dùng Auto Post để điều khiển.</p>
        : !scan ? <p className="cp-empty">Chưa có lượt quét RSS nào được ghi nhận. Dữ liệu chỉ xuất hiện sau lượt quét thật đầu tiên.</p>
        : <>
          <p className="cp-sub">{scan.finished_at ? "Lượt quét RSS gần nhất" : stale ? "Lượt quét RSS gần nhất (mất heartbeat — có thể đã dừng)" : "Lượt quét RSS đang chạy"} · bắt đầu <time dateTime={scan.started_at}>{when(scan.started_at)}</time> (giờ Dubai)</p>
          <ol className="football-monitor-stages" aria-label="Các bước pipeline">
            {STAGES.map(([key, label]) => { const state = stageStates(scan, stale)[key] ?? "pending"; return <li key={key} data-stage={key} data-state={state} aria-current={state === "active" ? "step" : undefined}>{label}<span className="sr-only"> — {state === "done" ? "đã chạy" : state === "active" ? "đang chạy" : state === "interrupted" ? "dừng tại đây" : state === "skipped" ? "không chạy / không ghi nhận" : "chưa tới"}</span></li>; })}
          </ol>
          <ul className="football-monitor-feeds" aria-label="Nguồn RSS">
            {sourceRows(scan, stale).map((row) => <li key={row.id} data-source={row.id} data-state={row.state} className={row.state === "failed" ? "is-failed" : ""}>
              <span>{row.label}</span>
              <span>{row.state === "ok" ? `${row.accepted ?? 0} bài hợp lệ` : row.state === "failed" ? `Lỗi: ${FAILURE_LABELS[row.failure ?? ""] ?? "không rõ"}` : row.state === "fetching" ? "Đang tải…" : row.state === "retired" ? "Đã đổi cấu hình" : "Chưa ghi nhận"}</span>
            </li>)}
          </ul>
        </>}
      {monitor ? <p className="cp-foot">Cập nhật <time dateTime={monitor.server_now}>{when(monitor.server_now)}</time> · tự làm mới ~10 giây khi tab hiển thị · <Link href={`/w/${workspaceId}/automation`}>Mở Auto Post</Link></p> : null}
    </section>
  );
}

function SystemPanel({ data, workspaceId }: { data: Data; workspaceId: string }) {
  const row = data.modeRow;
  const items: [string, string][] = [
    ["Chế độ", row ? MODE_TEXT[row.mode] : "Chưa có dữ liệu"],
    ["Lượt quét gần nhất", row?.lastScanAt ? when(row.lastScanAt) + " (Dubai)" : row ? "Chưa có lượt quét" : "Chưa có dữ liệu"],
    ["Nguồn RSS cấu hình", String(sportsFeeds.length)],
  ];
  return (
    <section className="cp-panel" aria-labelledby="ov-system" data-testid="overview-system">
      <div className="cp-panel-head"><h2 id="ov-system">Trạng thái hệ thống</h2></div>
      <dl className="cp-dl">
        {items.map(([k, v]) => <div key={k}><dt>{k}</dt><dd>{v}</dd></div>)}
      </dl>
      <p className="cp-foot">Chế độ do Auto Post điều khiển; Overview chỉ đọc. <Link href={`/w/${workspaceId}/automation`}>Thay đổi chế độ</Link></p>
    </section>
  );
}

export function OperationsOverview({ data, workspaceId }: { data: Data; workspaceId: string }) {
  const kpis = buildKpis({ collectedToday: data.collectedToday, pending: data.pending, monitor: data.monitor, analytics: data.analytics, fn12Configured: data.fn12Configured });
  const todayRow = (analytics: Analytics | null) => analytics?.days.find((day) => day.day === dubaiDateOf(analytics.server_now)) ?? null;
  const today = todayRow(data.analytics);
  const actions = buildActionItems({ workspaceId, pending: data.pending, failed: today?.failed ?? null, uncertain: today?.uncertain ?? null });
  const readFailed = data.fn12Configured && (!data.monitor || !data.analytics);

  return (
    <div className="cp-overview" data-testid="operations-overview">
      <div className="football-page-header">
        <div><p className="football-eyebrow">Overview</p><h1>Tổng quan vận hành</h1><p>Số liệu thật của không gian này, tính theo ngày Dubai (Asia/Dubai).</p></div>
      </div>
      {readFailed ? <p role="alert" className="football-feedback is-error">Một số số liệu Auto Post chưa đọc được và được hiển thị là “Chưa có dữ liệu”, không phải 0.</p> : null}
      <section className="cp-kpis" aria-label="Chỉ số chính">
        <KpiCard label="Tin thu thập" kpi={kpis.collected} icon={Newspaper} testId="kpi-collected" />
        <KpiCard label="Chờ duyệt" kpi={kpis.pending} icon={ClipboardCheck} testId="kpi-pending" />
        <KpiCard label="Đã xuất bản" kpi={kpis.published} icon={Send} testId="kpi-published" />
        <KpiCard label="Lỗi xuất bản" kpi={kpis.failed} icon={AlertTriangle} testId="kpi-failed" />
      </section>
      <div className="cp-main-grid">
        <MonitorPanel data={data} workspaceId={workspaceId} />
        <SystemPanel data={data} workspaceId={workspaceId} />
      </div>
      <div className="cp-lower-grid">
        <section className="cp-panel" aria-labelledby="ov-recent" data-testid="overview-recent">
          <div className="cp-panel-head"><h2 id="ov-recent">Hoạt động gần đây</h2><Link href={`/w/${workspaceId}/news`}>Newsroom</Link></div>
          {data.news === null ? <p className="cp-empty" role="alert">Không đọc được danh sách tin.</p>
            : data.news.length === 0 ? <p className="cp-empty">Chưa có tin RSS nào được ghi nhận.</p>
            : <ul className="cp-list">{data.news.map((item) => <li key={item.source_url}><span className="cp-list-title">{item.title}</span><time dateTime={item.created_at}>{when(item.created_at)}</time></li>)}</ul>}
          {data.events && data.events.length ? <ul className="cp-list cp-list-events" aria-label="Thay đổi chế độ gần đây">{data.events.map((e, i) => <li key={`${e.created_at}-${i}`}><span>{e.from_mode.toUpperCase()} → {e.to_mode.toUpperCase()}</span><time dateTime={e.created_at}>{when(e.created_at)}</time></li>)}</ul> : null}
        </section>
        <section className="cp-panel" aria-labelledby="ov-actions" data-testid="overview-actions">
          <div className="cp-panel-head"><h2 id="ov-actions">Cần xử lý</h2></div>
          {actions.length === 0
            ? <p className="cp-empty"><CheckCircle2 size={16} aria-hidden="true" /> {data.pending === null && !today ? "Chưa có dữ liệu để xác định việc cần xử lý." : "Không có mục nào cần xử lý."}</p>
            : <ul className="cp-list">{actions.map((a) => <li key={a.key}><Link href={a.href} className="cp-action"><TriangleAlert size={16} aria-hidden="true" /><span><strong>{a.label}</strong><small>{a.detail}</small></span></Link></li>)}</ul>}
        </section>
      </div>
    </div>
  );
}

