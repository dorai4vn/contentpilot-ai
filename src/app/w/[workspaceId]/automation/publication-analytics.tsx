import { ChartNoAxesCombined } from "lucide-react";

import { AUTO_FATE_KEYS, COVERAGE_TEXT, FUNNEL_KEYS, SKIP_KEYS, measuredCounter, type Analytics, type AnalyticsDay, type AnalyticsScan } from "@/lib/sports-news/monitor-view";

/** Same calendar as the quota gate and the rest of the app: Asia/Dubai. */
const TIME_ZONE = "Asia/Dubai";
const dayLabel = (day: string) => new Date(`${day}T12:00:00Z`).toLocaleDateString("vi-VN", { timeZone: "UTC", weekday: "short", day: "2-digit", month: "2-digit" });
const timeLabel = (value: string) => new Date(value).toLocaleString("vi-VN", { timeZone: TIME_ZONE, dateStyle: "short", timeStyle: "short" });

/** A value measured in `runs` finished scans, or an explicit "not measured" (never a 0). */
function Measured({ day, counter, label }: { day: AnalyticsDay; counter: string; label: string }) {
  const value = measuredCounter(day, counter);
  return <div data-counter={counter} data-measured={value ? "yes" : "no"}><dt>{label}</dt>
    <dd>{value ? <>{value.value}<small> · đo ở {value.runs}/{day.scans_finished} lượt</small></> : <span className="football-analytics-unknown">Chưa đo</span>}</dd></div>;
}

function DayDetail({ day }: { day: AnalyticsDay }) {
  if (day.coverage === "none") return <p className="football-analytics-note">Không có dữ liệu lịch sử cho ngày này: telemetry lượt quét chỉ được lưu giới hạn (30 lượt gần nhất) nên không khôi phục được phễu/lý do bỏ qua. Số bài gửi ở trên vẫn là dữ liệu thật từ bảng giao bài.</p>;
  return <div>
    <p className="football-analytics-note">{COVERAGE_TEXT[day.coverage]} · {day.scans_finished}/{day.scans} lượt quét đã kết thúc{Object.keys(day.outcomes).length ? ` (${Object.entries(day.outcomes).map(([k, v]) => `${k}: ${v}`).join(", ")})` : ""}. Lượt chưa kết thúc không được cộng.</p>
    <h5>Phễu đo được <span>(từng số đo độc lập, có thể chồng lấn — không phải các nhóm loại trừ nhau)</span></h5>
    <dl className="football-analytics-grid">{FUNNEL_KEYS.map(([key, label]) => <Measured key={key} day={day} counter={key} label={label} />)}</dl>
    <h5>Lý do không đi tiếp <span>(đo riêng lẻ, có thể chồng lấn — không cộng lại)</span></h5>
    <dl className="football-analytics-grid">{SKIP_KEYS.map(([key, label]) => <Measured key={key} day={day} counter={key} label={label} />)}</dl>
    <h5>Kết cục gửi tự động <span>(mỗi bài thử gửi đúng một kết cục)</span></h5>
    <dl className="football-analytics-grid">{AUTO_FATE_KEYS.map(([key, label]) => <Measured key={key} day={day} counter={key} label={label} />)}</dl>
    <p className="football-analytics-note">Các lượt quét trước khi có phân loại này (hoặc ở chế độ Semi) hiển thị “Chưa đo”, không phải 0.</p>
  </div>;
}

function ScanChart({ scans }: { scans: AnalyticsScan[] }) {
  const shown = scans.slice(0, 14).reverse();
  const max = Math.max(1, ...shown.map((scan) => scan.confirmed + scan.failed + scan.uncertain + scan.sending));
  if (!shown.length) return <p className="football-analytics-note">Chưa có lượt quét nào được ghi nhận.</p>;
  return <div>
    <ol className="football-analytics-chart" aria-label="Bài đăng mỗi lượt quét (tối đa 14 lượt gần nhất)">
      {shown.map((scan) => {
        const total = scan.confirmed + scan.failed + scan.uncertain + scan.sending;
        const text = `${timeLabel(scan.started_at)}${scan.is_retry ? " (thử lại)" : ""}: ${scan.confirmed} thành công, ${scan.failed} lỗi, ${scan.uncertain} chưa rõ, ${scan.sending} đang gửi`;
        return <li key={scan.id} data-scan={scan.id} title={text}>
          <span className="football-analytics-bar" style={{ height: `${Math.max(4, Math.round((total / max) * 72))}px` }} aria-hidden="true">
            <i className="is-ok" style={{ flexGrow: scan.confirmed }} /><i className="is-bad" style={{ flexGrow: scan.failed }} /><i className="is-unsure" style={{ flexGrow: scan.uncertain + scan.sending }} />
          </span>
          <span className="football-analytics-count">{scan.confirmed}</span>
          <span className="sr-only">{text}</span>
        </li>;
      })}
    </ol>
    <p className="football-analytics-note"><span className="football-analytics-key is-ok" />Thành công <span className="football-analytics-key is-bad" />Gửi lỗi <span className="football-analytics-key is-unsure" />Chưa rõ / đang gửi. Số bài được gán cho lượt quét theo scan_seq của cửa sổ Auto Publish (lượt thử lại dùng chung scan_seq nên gán cho lượt bắt đầu gần nhất trước lúc gửi).</p>
  </div>;
}

export function PublicationAnalytics({ analytics, dailyQuota }: { analytics: Analytics | null; dailyQuota: number }) {
  if (!analytics) return <section className="football-panel p-6" aria-label="Publication Analytics" data-testid="publication-analytics" data-state="error">
    <h3 className="football-feature-title"><ChartNoAxesCombined size={18} strokeWidth={2} aria-hidden="true" />Thống kê xuất bản</h3>
    <p className="mt-2 text-sm text-slate-600">Không đọc được dữ liệu thống kê. Các điều khiển bên dưới vẫn hoạt động bình thường.</p></section>;
  return <section className="football-panel p-6" aria-label="Publication Analytics" data-testid="publication-analytics" data-state="ready">
    <h3 className="football-feature-title"><ChartNoAxesCombined size={18} strokeWidth={2} aria-hidden="true" />Thống kê xuất bản</h3>
    <p className="mt-2 text-xs text-slate-500">Ngày theo giờ Dubai (cùng lịch với hạn mức). Chỉ gồm bài Auto Publish; bài duyệt thủ công không nằm trong các số này. “Đăng thành công” = giao thành công; “Lượt tính hạn mức” = mọi lượt giữ chỗ gửi (gồm lỗi/chưa rõ/đang gửi), đúng như cổng hạn mức hiện có.</p>
    <div className="football-analytics-table" role="table" aria-label="Xuất bản theo ngày">
      <div role="row" className="football-analytics-head"><span role="columnheader">Ngày</span><span role="columnheader">Đăng thành công</span><span role="columnheader">Lượt tính hạn mức</span><span role="columnheader">Lỗi</span><span role="columnheader">Chưa rõ / đang gửi</span><span role="columnheader">Lượt quét</span></div>
      {analytics.days.map((day, index) => <div role="row" key={day.day} data-day={day.day}>
        <span role="cell">{dayLabel(day.day)}{index === 0 ? " · hôm nay" : ""}</span>
        <span role="cell" data-field="confirmed">{day.confirmed}{index === 0 ? ` / ${dailyQuota}` : ""}</span>
        <span role="cell" data-field="attempts">{day.attempts}</span>
        <span role="cell">{day.failed}</span>
        <span role="cell">{day.uncertain + day.sending}</span>
        <span role="cell">{day.coverage === "none" ? "Không có dữ liệu" : `${day.scans_finished}/${day.scans}`}</span>
      </div>)}
    </div>
    <h4 className="mt-5 text-sm font-bold">Bài đăng mỗi lượt quét</h4>
    <ScanChart scans={analytics.scans} />
    <h4 className="mt-5 text-sm font-bold">Chi tiết theo ngày</h4>
    <div className="football-monitor-runs">{analytics.days.map((day, index) => <details key={day.day} open={index === 0}>
      <summary><span>{dayLabel(day.day)}</span><span>{day.confirmed} thành công / {day.attempts} lượt tính hạn mức</span><span>{COVERAGE_TEXT[day.coverage]}</span></summary>
      <div className="football-monitor-detail"><DayDetail day={day} /></div></details>)}</div>
    <p className="mt-3 text-xs text-slate-500">{analytics.telemetry_since ? <>Telemetry lượt quét bắt đầu từ <time dateTime={analytics.telemetry_since}>{timeLabel(analytics.telemetry_since)}</time> (giữ tối đa 30 lượt gần nhất).</> : "Chưa có telemetry lượt quét nào."}</p>
  </section>;
}
