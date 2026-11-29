import { COUNTER_LABELS, EVENT_LABELS, REASON_LABELS, STAGES, feedLabel, liveStatus, nextEligibleScan, type Monitor, type MonitorRun } from "@/lib/sports-news/monitor-view";

import { MonitorPoller } from "./monitor-poller";

const STATUS_TEXT = {
  "no-data": "Chưa có dữ liệu chạy", off: "Off — không chạy", running: "Đang chạy", stale: "Mất heartbeat (có thể đã dừng)", idle: "Rảnh",
  completed: "Hoàn tất", partial: "Hoàn tất một phần", failed: "Thất bại", stopped: "Đã dừng",
} as const;
const KIND_TEXT = { scan: "Lượt quét RSS", tick_delivery: "Tick chỉ giao bài đã duyệt", delivery_only: "Giao bài đã duyệt" } as const;
const MODE_TEXT = { off: "Off", semi: "Semi Publish", auto: "Auto Publish" } as const;

const when = (value: string) => new Date(value).toLocaleString("vi-VN", { timeZone: "Asia/Ho_Chi_Minh", dateStyle: "short", timeStyle: "medium" });
const duration = (ms: number) => ms < 1000 ? `${ms}ms` : `${(ms / 1000).toFixed(1)}s`;

function Counters({ run }: { run: MonitorRun }) {
  const shown = COUNTER_LABELS.filter(([key]) => typeof run.counters[key] === "number");
  if (!shown.length) return <p className="mt-2 text-sm text-slate-600">Chưa có số liệu nào được ghi nhận cho lượt này.</p>;
  return <dl className="football-monitor-counters">{shown.map(([key, label]) => <div key={key}><dt>{label}</dt><dd>{run.counters[key]}</dd></div>)}</dl>;
}

function RunDetail({ run }: { run: MonitorRun }) {
  return <div className="football-monitor-detail">
    <Counters run={run} />
    {run.kind === "scan" ? <>
      <h4>Nguồn RSS</h4>
      {run.feeds.length ? <ul className="football-monitor-feeds">{run.feeds.map((feed) => <li key={feed.feed_index} className={feed.state === "failed" ? "is-failed" : ""}>
        <span>{feedLabel(feed.feed_index)}</span>
        <span>{feed.state === "ok" ? `${feed.accepted_count ?? 0} bài hợp lệ` : "Lỗi truy cập"} · {duration(feed.duration_ms)}</span></li>)}</ul>
        : <p className="text-sm text-slate-600">Chưa có nguồn nào hoàn tất.</p>}
    </> : null}
    <h4>Dòng thời gian</h4>
    {run.events.length ? <ol className="football-mode-log">{run.events.map((event, index) => <li key={`${event.at}-${index}`}>
      <time dateTime={event.at}>{when(event.at)}</time><span>{EVENT_LABELS[event.code] ?? event.code}</span></li>)}</ol>
      : <p className="text-sm text-slate-600">Không có sự kiện đặc biệt.</p>}
  </div>;
}

export function LiveMonitor({ monitor, mode, lastScanAt, intervalHours, dailyQuota }: {
  monitor: Monitor | null; mode: "off" | "semi" | "auto"; lastScanAt: string | null; intervalHours: number; dailyQuota: number;
}) {
  const { status, run } = liveStatus(monitor, mode);
  const next = nextEligibleScan(mode, lastScanAt, intervalHours);
  const stageIndex = run ? STAGES.findIndex(([key]) => key === run.stage) : -1;
  return <section className="football-panel p-6" aria-label="Live Monitor" data-testid="live-monitor" data-status={status}>
    {mode !== "off" || status === "running" ? <MonitorPoller /> : null}
    <div className="flex flex-wrap items-center justify-between gap-3">
      <div><p className="football-eyebrow">Live Monitor</p><h2 className="text-xl font-bold">Trạng thái vận hành</h2></div>
      <span className={`football-state football-monitor-${status}`} role="status">{STATUS_TEXT[status]}</span>
    </div>
    <p className="mt-2 text-xs text-slate-500">{monitor ? <>Cập nhật lúc <time dateTime={monitor.server_now}>{when(monitor.server_now)}</time> · tự làm mới ~10 giây khi tab đang hiển thị</> : "Không đọc được dữ liệu giám sát."}</p>
    <div className="football-monitor-grid">
      <div><span>Chế độ cấu hình</span><strong>{MODE_TEXT[mode]}</strong><small>{run ? `Lượt gần nhất chạy khi: ${MODE_TEXT[run.configured_mode]}` : "Chưa có lượt chạy"}</small></div>
      <div><span>Đăng thành công hôm nay (Dubai)</span><strong>{monitor ? `${monitor.confirmed_today} / ${dailyQuota}` : "—"}</strong><small>{monitor ? `Hạn mức tính ${monitor.attempts_today} lượt gửi (gồm lỗi/đang gửi)` : "Không rõ"}</small></div>
      <div><span>Lượt quét kế tiếp (sớm nhất)</span><strong>{next.kind === "at" && next.at ? <time dateTime={next.at}>{when(next.at)}</time> : next.kind === "next-tick" ? "Tick kế tiếp" : "Không áp dụng"}</strong><small>{next.kind === "unknown" ? "Auto Post đang Off" : "Phụ thuộc lịch scheduler, không phải đồng hồ đếm ngược"}</small></div>
      <div><span>Lượt gần nhất</span><strong>{run ? KIND_TEXT[run.kind] : "—"}</strong><small>{run ? <>Bắt đầu <time dateTime={run.started_at}>{when(run.started_at)}</time>{run.is_retry ? " · thử lại" : ""}</> : "Không có dữ liệu"}</small></div>
    </div>
    {run && run.kind !== "delivery_only" ? <ol className="football-monitor-stages" aria-label="Pipeline">
      {STAGES.map(([key, label], index) => {
        const state = run.finished_at ? (index <= stageIndex || run.stage === "done" ? "done" : "skipped") : index < stageIndex ? "done" : index === stageIndex ? "active" : "pending";
        return <li key={key} data-state={state} aria-current={state === "active" ? "step" : undefined}>{label}</li>;
      })}
    </ol> : null}
    {run ? <div className="mt-4"><Counters run={run} />{run.reason ? <p className="mt-2 text-sm text-slate-600">Lý do: {REASON_LABELS[run.reason] ?? run.reason}</p> : null}</div> : null}
    {monitor?.runs.length ? <div className="mt-5"><h3 className="text-sm font-bold">Lịch sử lượt chạy</h3>
      <div className="football-monitor-runs">{monitor.runs.map((item) => <details key={item.id}>
        <summary><time dateTime={item.started_at}>{when(item.started_at)}</time><span>{KIND_TEXT[item.kind]}</span><span>{item.finished_at ? STATUS_TEXT[item.outcome ?? "idle"] : "Đang chạy / chưa kết thúc"}</span></summary>
        <RunDetail run={item} /></details>)}</div></div>
      : <p className="mt-4 text-sm text-slate-600">Chưa ghi nhận lượt chạy nào. Dữ liệu chỉ xuất hiện sau lượt chạy thật đầu tiên.</p>}
  </section>;
}
