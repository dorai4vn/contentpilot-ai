import Link from "next/link";

import { DELIVERY_STATES, type DeliveryAnalytics } from "@/lib/validation/analytics";

import { Badge, Card, EmptyState, Notice } from "../../_components/ui";

const STATE_LABELS: Record<(typeof DELIVERY_STATES)[number], string> = {
  held: "Đang giữ", queued: "Trong hàng đợi", leased: "Đã nhận xử lý", sending: "Đang gửi", sent: "Đã gửi", outcome_unknown: "Chưa rõ kết quả",
  reconciled_sent: "Đã đối soát (gửi)", needs_manual: "Cần xử lý tay", dead: "Thất bại hẳn", cancelled: "Đã hủy",
};
const COVERAGE = {
  no_data: { tone: "warning" as const, text: "Không có dữ liệu: chưa quan sát được delivery nào trong phạm vi đã chọn. Mọi số bên dưới là “chưa biết”, không phải 0 đã đo." },
  partial: { tone: "warning" as const, text: "Một phần: khoảng ngày bắt đầu trước dòng delivery sớm nhất quan sát được, hoặc kéo dài tới tương lai. Số liệu chỉ đếm các dòng đã quan sát." },
  unverified: { tone: "info" as const, text: "Chưa xác minh: đã quan sát delivery trong phạm vi lọc, nhưng không chứng minh được độ phủ của khoảng ngày, telemetry liên tục hay runtime thật (không phải mock)." },
};
const UNAVAILABLE_LABELS: Record<string, string> = {
  success_rate: "Tỷ lệ thành công", monetary_cost: "Chi phí tiền tệ", image_ai_calls: "Số lần gọi AI tạo ảnh", delivery_mode: "Mode theo từng delivery",
};
const fmtTime = (iso: string | null) => (iso ? new Intl.DateTimeFormat("vi-VN", { timeZone: "Asia/Dubai", dateStyle: "short", timeStyle: "short" }).format(new Date(iso)) : "—");

export function AnalyticsView({ data, base, isManager }: { data: DeliveryAnalytics; base: (patch: Record<string, string | null>) => string; isManager: boolean }) {
  const c = data.coverage;
  const unknown = c.status === "no_data";
  // no_data => "—" (unknown), never a 0 that looks measured.
  const v = (n: number | null) => (unknown || n === null ? "—" : n.toLocaleString("vi-VN"));
  const w = data.window;
  const total = Object.values(data.snapshot.by_state).reduce((a, b) => a + b, 0);
  const th = "px-3 py-2 text-left font-medium text-slate-600 dark:text-slate-400";
  const td = "px-3 py-2 tabular-nums";
  return (
    <div className="space-y-5" data-testid="an-view">
      <Notice tone={COVERAGE[c.status].tone} testId="an-coverage">
        <p className="font-medium" data-testid="an-coverage-status">Độ phủ dữ liệu: {c.status === "no_data" ? "Không có dữ liệu" : c.status === "partial" ? "Một phần" : "Chưa xác minh"}</p>
        <p>{COVERAGE[c.status].text}</p>
        <p className="mt-1 text-xs" data-testid="an-lineage">
          Nguồn: hàng đợi gửi bài CP07 (đếm dòng quan sát, <code>observed_rows</code>). Quan sát từ {fmtTime(c.observed_from)} đến {fmtTime(c.observed_to)} (giờ Dubai) trong phạm vi
          HUB{c.scope.platform ? `, nền tảng ${c.scope.platform}` : ""}{c.scope.channel_id ? ", một kênh" : ""}. Telemetry liên tục: chưa chứng minh. Runtime thật: chưa biết.
        </p>
      </Notice>

      <Card className="p-4" data-testid="an-snapshot">
        <h2 className="text-base font-semibold">Ảnh chụp hiện tại <Badge tone="neutral">không theo khoảng ngày</Badge></h2>
        <p className="mt-1 text-xs text-slate-600 dark:text-slate-400">Trạng thái các delivery tại {fmtTime(data.snapshot.as_of)}; không bị lọc theo ngày. Tổng {total.toLocaleString("vi-VN")} dòng quan sát.</p>
        <dl className="mt-3 grid grid-cols-2 gap-3 sm:grid-cols-3 lg:grid-cols-5">
          {DELIVERY_STATES.map((s) => (
            <div key={s} className="rounded-lg border border-slate-200 p-3 dark:border-slate-700" data-testid={`an-state-${s}`}>
              <dt className="text-xs text-slate-600 dark:text-slate-400">{STATE_LABELS[s]}</dt>
              <dd className="text-xl font-semibold tabular-nums">{v(data.snapshot.by_state[s])}</dd>
            </div>
          ))}
        </dl>
      </Card>

      <Card className="p-4" data-testid="an-window">
        <h2 className="text-base font-semibold">Trong khoảng {data.from} → {data.to} <Badge tone="indigo">giờ Dubai</Badge></h2>
        <p className="mt-1 text-xs text-slate-600 dark:text-slate-400">Delivery xác nhận và lần thử là hai số riêng, không cộng với nhau. Thất bại hẳn / chưa rõ kết quả / cần xử lý tay chỉ có trong ảnh chụp.</p>
        <dl className="mt-3 grid grid-cols-2 gap-3 sm:grid-cols-4">
          {[
            ["Delivery xác nhận", w.confirmed.total, "an-confirmed"], ["— đã gửi", w.confirmed.sent, "an-sent"], ["— đối soát", w.confirmed.reconciled_sent, "an-reconciled"], ["Đã hủy", w.cancelled, "an-cancelled"],
            ["Lần thử gửi (attempts)", w.attempts.total, "an-attempts"], ["Lần thử lại", w.attempts.retries, "an-retries"], ["Delivery có lần thử", w.attempts.deliveries_attempted, "an-attempted"], ["Dead letter", w.dead_letters.total, "an-dead-letters"],
          ].map(([label, n, id]) => (
            <div key={id as string} className="rounded-lg border border-slate-200 p-3 dark:border-slate-700">
              <dt className="text-xs text-slate-600 dark:text-slate-400">{label as string}</dt>
              <dd className="text-xl font-semibold tabular-nums" data-testid={id as string}>{v(n as number)}</dd>
            </div>
          ))}
        </dl>
        {Object.keys(w.dead_letters.by_reason).length ? <p className="mt-2 text-xs" data-testid="an-dead-reasons">Dead letter theo lý do: {Object.entries(w.dead_letters.by_reason).map(([k, n]) => `${k}: ${n}`).join(", ")}</p> : null}
      </Card>

      <Card className="p-4" data-testid="an-mode">
        <h2 className="text-base font-semibold">Mode của delivery đã xác nhận</h2>
        {isManager && data.mode.semi_authorized !== null ? (
          <p className="mt-1 text-sm">Semi-authorized (có phê duyệt đã dùng): <strong data-testid="an-semi">{v(data.mode.semi_authorized)}</strong> · Không chứng minh được (<code>unprovable</code>): <strong data-testid="an-unprovable">{v(data.mode.unprovable)}</strong>. “Không chứng minh được” không có nghĩa là Auto.</p>
        ) : <Notice tone="info" testId="an-mode-restricted">Chỉ quản lý HUB xem được phân loại mode (cần quyền đọc phê duyệt).</Notice>}
      </Card>

      <Card className="p-4" data-testid="an-platform">
        <h2 className="text-base font-semibold">Theo nền tảng</h2>
        <div className="mt-2 overflow-x-auto"><table className="min-w-full text-sm"><thead><tr><th className={th}>Nền tảng</th><th className={th}>Xác nhận</th><th className={th}>Lần thử</th></tr></thead>
          <tbody>{data.by_platform.map((p) => <tr key={p.platform} className="border-t border-slate-200 dark:border-slate-700"><td className={td}>{p.platform}</td><td className={td}>{v(p.confirmed)}</td><td className={td}>{v(p.attempts)}</td></tr>)}</tbody></table></div>
      </Card>

      <Card className="p-4" data-testid="an-brand">
        <h2 className="text-base font-semibold">Theo brand tại thời điểm tạo delivery <Badge tone="neutral">lịch sử</Badge></h2>
        <p className="mt-1 text-xs text-slate-600 dark:text-slate-400">Lấy từ snapshot nội dung gắn với từng delivery, không phải brand đang gán cho kênh hiện tại (có thể đã đổi). Không có brand = delivery tạo khi chưa gán brand.</p>
        {data.by_brand.rows.length === 0 ? <p className="mt-2 text-sm" data-testid="an-brand-empty">Không có dòng nào để nhóm theo brand.</p> : (
          <div className="mt-2 overflow-x-auto"><table className="min-w-full text-sm"><thead><tr><th className={th}>Brand</th><th className={th}>Xác nhận</th><th className={th}>Lần thử</th></tr></thead>
            <tbody>{data.by_brand.rows.map((b) => <tr key={b.brand_key ?? "none"} className="border-t border-slate-200 dark:border-slate-700"><td className={td}>{b.brand_key ?? "(không có brand)"}</td><td className={td}>{v(b.confirmed)}</td><td className={td}>{v(b.attempts)}</td></tr>)}</tbody></table></div>
        )}
        {data.by_brand.has_more ? <p className="mt-2 text-xs" data-testid="an-brand-more">Chỉ hiện 50 brand đầu; còn brand khác chưa hiển thị.</p> : null}
      </Card>

      <Card className="p-4" data-testid="an-channels">
        <h2 className="text-base font-semibold">Theo kênh</h2>
        {data.by_channel.rows.length === 0 ? <div className="mt-2"><EmptyState title="Không có kênh trong phạm vi">Hãy đổi hoặc xóa bộ lọc.</EmptyState></div> : (
          <div className="mt-2 overflow-x-auto"><table className="min-w-full text-sm"><thead><tr><th className={th}>Kênh</th><th className={th}>Nền tảng</th><th className={th}>Đã gửi</th><th className={th}>Đối soát</th><th className={th}>Lần thử</th></tr></thead>
            <tbody>{data.by_channel.rows.map((r) => (
              <tr key={r.channel_id} className="border-t border-slate-200 dark:border-slate-700">
                <td className={td}>{c.scope.channel_id ? r.name : <Link className="inline-flex min-h-11 items-center text-indigo-600 hover:underline dark:text-indigo-400" href={base({ channel: r.channel_id, page: null })}>{r.name}</Link>}</td>
                <td className={td}>{r.platform}</td><td className={td}>{v(r.sent)}</td><td className={td}>{v(r.reconciled_sent)}</td><td className={td}>{v(r.attempts)}</td></tr>))}</tbody></table></div>
        )}
        <nav aria-label="Phân trang" className="mt-2 flex items-center gap-3 text-sm" data-testid="an-pagination">
          {data.by_channel.page > 1 ? <Link className="inline-flex min-h-11 items-center text-indigo-600 hover:underline" href={base({ page: String(data.by_channel.page - 1) })}>Trang trước</Link> : null}
          <span>Trang {data.by_channel.page}</span>
          {data.by_channel.has_more ? <Link className="inline-flex min-h-11 items-center text-indigo-600 hover:underline" href={base({ page: String(data.by_channel.page + 1) })}>Trang sau</Link> : null}
        </nav>
      </Card>

      <Card className="p-4" data-testid="an-unavailable">
        <h2 className="text-base font-semibold">Chưa có nguồn đã chứng minh <Badge tone="amber">không hiển thị số</Badge></h2>
        <ul className="mt-2 list-disc space-y-1 pl-5 text-sm">
          {Object.keys(data.unavailable).map((k) => <li key={k}>{UNAVAILABLE_LABELS[k] ?? k}: chưa đo ({data.unavailable[k]}).</li>)}
          <li>Thu thập RSS, chất lượng bài, token, số lần sinh nội dung, hàng đợi FN12: chưa có RPC phân tích đã chứng minh theo HUB; không suy đoán ở đây.</li>
          <li>So sánh chi phí tự động/ảnh AI: không có dữ liệu giá hay nhật ký gọi nên không hiển thị.</li>
        </ul>
      </Card>
    </div>
  );
}
