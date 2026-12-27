"use client";

import Link from "next/link";
import { useActionState, useState, useTransition } from "react";

import type { Channel, ChannelGroup } from "@/lib/channels/queries";
import type { Platform } from "@/lib/validation/channels";
import { Badge, buttonClass, Card, inputClass } from "@/app/w/_components/ui";
import { HUB_ACCESS_LABELS } from "@/lib/workspaces/labels";

import {
  bulkChannelsAction, channelEnabledAction, createChannelAction, createGroupAction, facebookReviewAction, fanoutCapAction, grantAccessAction, groupMembersAction, groupStatusAction, healthCheckAction,
  renameChannelAction, renameGroupAction, revokeAccessAction, revokeCredentialAction, saveCredentialAction, type ChannelActionState,
} from "./actions";

const PLATFORM_LABEL: Record<Platform, string> = { telegram: "Telegram", discord: "Discord", facebook: "Facebook Page" };
const TARGET_HINT: Record<Platform, string> = { telegram: "ID kênh, ví dụ -1001234567890", discord: "ID kênh (chỉ số)", facebook: "ID Page (chỉ số)" };

function Msg({ state }: { state: ChannelActionState }) {
  if (state.error) return <p role="alert" className="text-xs text-red-600 [overflow-wrap:anywhere]">{state.error}</p>;
  if (state.message) return <p role="status" className="text-xs text-emerald-700 [overflow-wrap:anywhere]">{state.message}</p>;
  return null;
}

function healthBadge(c: Channel) {
  if (c.credentialStatus !== "active") return <Badge tone="neutral">Chưa có token</Badge>;
  if (c.healthStatus === "unknown") return <Badge tone="neutral">Chưa kiểm tra</Badge>;
  return <Badge tone={c.healthStatus === "ok" ? "emerald" : c.healthStatus === "degraded" ? "amber" : "red"}>{c.healthStatus === "ok" ? "Kết nối được" : c.healthStatus === "degraded" ? "Cần chú ý" : "Lỗi kết nối"}</Badge>;
}

/** D3: fixed codes written by report_channel_failure when it switches a channel off (Owner notice). */
const AUTO_DISABLED: Record<string, string> = {
  channel_unauthorized: "token bị từ chối (hết hạn, bị thu hồi hoặc bot mất quyền)",
  channel_target_gone: "không tìm thấy kênh đích trên nền tảng",
  channel_rate_limited: "nền tảng giới hạn tần suất nhiều lần liên tiếp",
};

function SendSwitch({ workspaceId, hubId, channel, facebookReview }: { workspaceId: string; hubId: string; channel: Channel; facebookReview: boolean | null }) {
  const [state, setState] = useState<ChannelActionState>({});
  const [pending, start] = useTransition();
  const next = !channel.enabled;
  return (
    <div className="mt-2 space-y-1">
      {next && channel.platform === "facebook" && facebookReview !== true ? <p className="text-xs text-amber-700" data-testid="channel-facebook-warning">Facebook Page chỉ gửi được sau khi ứng dụng Meta được duyệt (App Review). Hệ thống chặn bật gửi cho đến khi Owner xác nhận App Review ở cuối trang.</p> : null}
      <button type="button" className={next ? buttonClass.primary : buttonClass.secondary} disabled={pending} data-testid="channel-send-switch"
        onClick={() => start(async () => setState(await channelEnabledAction(workspaceId, hubId, channel.id, next)))}>
        {pending ? "Đang lưu…" : next ? "Bật gửi" : "Tắt gửi"}
      </button>
      <Msg state={state} />
    </div>
  );
}

/** P4c: Owner confirms (or withdraws) Meta App Review for the workspace; the database enforces Owner and the revoke rule. */
function FacebookReviewForm({ workspaceId, hubId, approved }: { workspaceId: string; hubId: string; approved: boolean | null }) {
  const [state, setState] = useState<ChannelActionState>({});
  const [confirmed, setConfirmed] = useState(false);
  const [pending, start] = useTransition();
  if (approved === null) return <p className="text-xs text-slate-500" data-testid="facebook-review-form">Không đọc được trạng thái App Review của Facebook.</p>;
  return (
    <div className="space-y-2" data-testid="facebook-review-form">
      <h2 className="text-base font-semibold text-slate-900">Facebook App Review</h2>
      <p className="text-xs text-slate-500">
        {approved ? "Đã xác nhận: có thể bật gửi kênh Facebook Page trong mọi HUB của workspace." : "Chưa xác nhận: kênh Facebook Page không bật gửi được. Chỉ xác nhận khi Meta đã duyệt ứng dụng (App Review)."}
      </p>
      {approved ? null : (
        <label className="flex min-h-11 items-center gap-2 text-sm text-slate-700">
          <input type="checkbox" checked={confirmed} onChange={(e) => setConfirmed(e.target.checked)} disabled={pending} data-testid="facebook-review-confirm" />
          Meta đã duyệt App Review cho ứng dụng của workspace này
        </label>
      )}
      <button type="button" className={approved ? buttonClass.secondary : buttonClass.primary} disabled={pending || (!approved && !confirmed)} data-testid="facebook-review-toggle"
        onClick={() => start(async () => { setState(await facebookReviewAction(workspaceId, hubId, !approved)); setConfirmed(false); })}>
        {pending ? "Đang lưu…" : approved ? "Bỏ xác nhận App Review" : "Xác nhận App Review"}
      </button>
      <Msg state={state} />
    </div>
  );
}

function FanoutCapForm({ workspaceId, hubId, enabledCount }: { workspaceId: string; hubId: string; enabledCount: number | null }) {
  const [state, action, pending] = useActionState<ChannelActionState, FormData>((p, fd) => fanoutCapAction(workspaceId, hubId, p, fd), {});
  return (
    <form action={action} className="space-y-2" data-testid="fanout-cap-form">
      <h2 className="text-base font-semibold text-slate-900">Giới hạn kênh bật mỗi HUB</h2>
      <p className="text-xs text-slate-500">
        {enabledCount === null ? "" : `HUB này đang bật ${enabledCount} kênh. `}Mặc định 50, tối đa 1000; áp dụng cho mọi HUB của workspace. Giảm giới hạn không tự tắt kênh đang bật.
      </p>
      <div className="flex flex-col gap-2 sm:flex-row">
        <input name="cap" type="number" min={1} max={1000} step={1} required placeholder="50" aria-label="Giới hạn kênh bật mỗi HUB" disabled={pending} className={`${inputClass} sm:w-40`} />
        <button type="submit" disabled={pending} className={buttonClass.primary}>{pending ? "Đang lưu…" : "Đổi giới hạn"}</button>
      </div>
      <Msg state={state} />
    </form>
  );
}

function RenameForm({ label, testId, current, run }: { label: string; testId: string; current: string; run: (p: ChannelActionState, fd: FormData) => Promise<ChannelActionState> }) {
  const [open, setOpen] = useState(false);
  const [state, action, pending] = useActionState<ChannelActionState, FormData>(async (p, fd) => {
    const r = await run(p, fd);
    if (r.ok) setOpen(false);
    return r;
  }, {});
  return (
    <div className="mt-2 space-y-2">
      <button type="button" className={buttonClass.secondary} data-testid={`${testId}-open`} onClick={() => setOpen((v) => !v)}>{label}</button>
      {open ? (
        <form action={action} className="flex flex-col gap-2 sm:flex-row" data-testid={`${testId}-form`}>
          <input name="name" required maxLength={100} defaultValue={current} aria-label={label} disabled={pending} className={inputClass} />
          <button type="submit" disabled={pending} className={buttonClass.primary}>{pending ? "Đang lưu…" : "Lưu tên"}</button>
        </form>
      ) : null}
      <Msg state={state} />
    </div>
  );
}

function CreateChannelForm({ workspaceId, hubId }: { workspaceId: string; hubId: string }) {
  const [platform, setPlatform] = useState<Platform>("telegram");
  const [state, action, pending] = useActionState<ChannelActionState, FormData>((p, fd) => createChannelAction(workspaceId, hubId, p, fd), {});
  return (
    <form action={action} className="space-y-3" data-testid="channel-create-form" key={state.ok ? "done" : "form"}>
      <div className="grid gap-3 sm:grid-cols-3">
        <label className="block"><span className="text-xs font-medium text-slate-500">Nền tảng</span>
          <select name="platform" value={platform} onChange={(e) => setPlatform(e.target.value as Platform)} className={`${inputClass} mt-1`} disabled={pending}>
            {(Object.keys(PLATFORM_LABEL) as Platform[]).filter((p) => p !== "facebook").map((p) => <option key={p} value={p}>{PLATFORM_LABEL[p]}</option>)}
          </select></label>
        <label className="block"><span className="text-xs font-medium text-slate-500">Tên kênh</span>
          <input name="name" required maxLength={100} className={`${inputClass} mt-1`} disabled={pending} placeholder="Ví dụ: Kênh tin nhanh" /></label>
        <label className="block"><span className="text-xs font-medium text-slate-500">Mã kênh</span>
          <input name="targetRef" required maxLength={40} className={`${inputClass} mt-1`} disabled={pending} placeholder={TARGET_HINT[platform]} autoComplete="off" /></label>
      </div>
      <Msg state={state} />
      <button type="submit" disabled={pending} className={buttonClass.primary}>{pending ? "Đang thêm…" : "Thêm kênh"}</button>
    </form>
  );
}

/** FB2: one button for Facebook; the same flow re-syncs (new Pages appear, existing Pages get a fresh token). */
function FacebookConnect({ workspaceId, hubId, configured, notice }: { workspaceId: string; hubId: string; configured: boolean; notice: string | null }) {
  return (
    <div className="space-y-2" data-testid="facebook-connect">
      <h2 className="text-base font-semibold text-slate-900">Facebook Page</h2>
      {configured ? (
        <>
          <p className="text-sm text-slate-600">Đăng nhập Facebook, chọn Page muốn dùng. Bấm lại để đồng bộ Page mới hoặc làm mới token.</p>
          {/* plain <a>: a Route Handler that redirects to Facebook, never prefetched */}
          <a href={`/api/facebook/connect?ws=${workspaceId}&hub=${hubId}`} className={buttonClass.primary} data-testid="facebook-connect-button">Kết nối Facebook</a>
        </>
      ) : <p className="text-sm text-amber-700" data-testid="facebook-connect-unconfigured">Chưa cấu hình Meta App trên máy chủ nên chưa kết nối Facebook được.</p>}
      {notice ? <p role="alert" className="text-sm text-red-600" data-testid="facebook-connect-notice">{notice}</p> : null}
    </div>
  );
}

function CredentialForm({ workspaceId, hubId, channel, keyConfigured }: { workspaceId: string; hubId: string; channel: Channel; keyConfigured: boolean }) {
  const [open, setOpen] = useState(false);
  const [pendingOp, start] = useTransition();
  const [note, setNote] = useState<ChannelActionState>({});
  const [state, action, pending] = useActionState<ChannelActionState, FormData>(async (p, fd) => {
    const r = await saveCredentialAction(workspaceId, hubId, channel.id, p, fd);
    if (r.ok) setOpen(false);
    return r;
  }, {});
  const run = (fn: () => Promise<ChannelActionState>) => start(async () => setNote(await fn()));
  return (
    <div className="mt-2 space-y-2">
      <div className="flex flex-wrap gap-2">
        <button type="button" className={buttonClass.secondary} disabled={!keyConfigured} data-testid="credential-open" onClick={() => setOpen((v) => !v)}>
          {channel.credentialStatus === "active" ? "Xoay token" : "Nhập token"}</button>
        {channel.credentialStatus === "active" ? (
          <>
            <button type="button" className={buttonClass.secondary} disabled={pendingOp} data-testid="health-check" onClick={() => run(() => healthCheckAction(workspaceId, hubId, channel.id))}>Kiểm tra kết nối</button>
            <button type="button" className={buttonClass.danger} disabled={pendingOp} data-testid="credential-revoke" onClick={() => run(() => revokeCredentialAction(workspaceId, hubId, channel.id))}>Thu hồi token</button>
          </>
        ) : null}
      </div>
      {!keyConfigured ? <p className="text-xs text-amber-700">Máy chủ chưa cấu hình khóa mã hóa: chưa thể lưu token.</p> : null}
      {open ? (
        <form action={action} className="flex flex-col gap-2 sm:flex-row" data-testid="credential-form">
          <input name="token" type="password" required autoComplete="off" spellCheck={false} maxLength={512} aria-label="Token" disabled={pending} className={inputClass} placeholder="Dán token (không hiển thị lại)" />
          <button type="submit" disabled={pending} className={buttonClass.primary}>{pending ? "Đang lưu…" : "Lưu token"}</button>
        </form>
      ) : null}
      <Msg state={state.error || state.message ? state : note} />
    </div>
  );
}

export function ChannelManager({ workspaceId, hubId, channels, groups, canManage, keyConfigured, page, hasMore, platform, groupId, isOwner = false, enabledCount = null, facebookReview = null, facebookConnect = false, facebookNotice = null }: {
  workspaceId: string; hubId: string; channels: Channel[]; groups: ChannelGroup[]; canManage: boolean; keyConfigured: boolean;
  page: number; hasMore: boolean; platform: Platform | null; groupId: string | null; isOwner?: boolean; enabledCount?: number | null; facebookReview?: boolean | null;
  facebookConnect?: boolean; facebookNotice?: string | null;
}) {
  const [selected, setSelected] = useState<string[]>([]);
  const [target, setTarget] = useState("");
  const [bulk, setBulk] = useState<ChannelActionState>({});
  const [busy, start] = useTransition();
  const base = `/w/${workspaceId}/hubs/${hubId}/channels`;
  const href = (p: number, pf = platform, g = groupId) => {
    const q = new URLSearchParams();
    if (p > 1) q.set("page", String(p));
    if (pf) q.set("platform", pf);
    if (g) q.set("group", g);
    const s = q.toString();
    return s ? `${base}?${s}` : base;
  };
  const toggle = (id: string) => setSelected((s) => (s.includes(id) ? s.filter((x) => x !== id) : s.length >= 100 ? s : [...s, id]));
  const run = (fn: () => Promise<ChannelActionState>) => start(async () => { const r = await fn(); setBulk(r); if (r.ok) setSelected([]); });
  const activeGroups = groups.filter((g) => g.status === "active");
  const pageIds = channels.map((c) => c.id).slice(0, 100);
  const allSelected = pageIds.length > 0 && pageIds.every((id) => selected.includes(id));
  const selectedGroup = groups.find((g) => g.id === groupId) ?? null;

  return (
    <div className="space-y-6">
      <Card>
        <div className="flex flex-wrap items-center gap-2" data-testid="channel-filters">
          <Link href={href(1, null)} className={platform ? buttonClass.secondary : buttonClass.primary}>Tất cả</Link>
          {(Object.keys(PLATFORM_LABEL) as Platform[]).map((p) => (
            <Link key={p} href={href(1, p)} className={platform === p ? buttonClass.primary : buttonClass.secondary}>{PLATFORM_LABEL[p]}</Link>))}
          {groupId ? <Link href={href(1, platform, null)} className={buttonClass.ghost}>Bỏ lọc nhóm</Link> : null}
        </div>
        {channels.length === 0 ? <p className="mt-4 text-sm text-slate-600" data-testid="channel-empty">Chưa có kênh nào{platform || groupId ? " khớp bộ lọc" : ""}.</p> : (
          <ul className="mt-3 min-w-0 divide-y divide-slate-100" data-testid="channel-list">
            {channels.map((c) => (
              <li key={c.id} className="min-w-0 py-3" data-testid="channel-item" data-channel-id={c.id}>
                <div className="flex items-start gap-3">
                  {canManage ? <input type="checkbox" className="mt-1 h-4 w-4" aria-label={`Chọn ${c.name}`} checked={selected.includes(c.id)} onChange={() => toggle(c.id)} /> : null}
                  <div className="min-w-0 flex-1">
                    <p className="flex flex-wrap items-center gap-2 text-sm font-semibold text-slate-900">
                      <span className="min-w-0 [overflow-wrap:anywhere]">{c.name}</span>
                      <Badge tone="indigo">{PLATFORM_LABEL[c.platform]}</Badge>
                      {c.status === "archived" ? <Badge tone="neutral">Đã lưu trữ</Badge> : c.enabled ? <Badge tone="emerald">Đang bật gửi</Badge> : <Badge tone="neutral">Đang tắt</Badge>}
                      {healthBadge(c)}
                    </p>
                    <p className="text-xs text-slate-500 [overflow-wrap:anywhere]">Mã kênh: {c.targetRef} · Token: {c.credentialStatus === "active" ? `đã lưu (v${c.credentialVersion})` : c.credentialStatus === "revoked" ? "đã thu hồi" : "chưa có"}</p>
                    {c.credentialStatus === "active" && c.healthStatus !== "unknown" ? (
                      <p className="text-xs text-slate-500" data-testid="channel-health-detail">
                        Danh tính: {c.identityStatus === "ok" ? "đọc được" : "lỗi"} · Kênh: {c.targetStatus === "ok" ? "đọc được" : "lỗi"} ·
                        Quyền đăng: {c.publishPermission === "indicated" ? "nền tảng cho thấy có" : c.publishPermission === "denied" ? "chưa có" : "chưa xác minh"}
                      </p>) : null}
                    {!c.enabled && c.healthStatus === "failing" && c.healthCode && AUTO_DISABLED[c.healthCode] ? (
                      <p role="alert" className="mt-1 text-xs text-red-600" data-testid="channel-auto-disabled">
                        Đã tự tắt gửi: {AUTO_DISABLED[c.healthCode]}. Sửa token hoặc quyền, kiểm tra kết nối, rồi bật lại. Các kênh khác vẫn gửi bình thường.
                      </p>) : null}
                    {isOwner && (c.status === "active" || c.enabled) ? <SendSwitch workspaceId={workspaceId} hubId={hubId} channel={c} facebookReview={facebookReview} /> : null}
                    {canManage && c.status === "active" ? <RenameForm label="Đổi tên kênh" testId="channel-rename" current={c.name} run={(p, fd) => renameChannelAction(workspaceId, hubId, c.id, p, fd)} /> : null}
                    {canManage && c.status === "active" ? <CredentialForm workspaceId={workspaceId} hubId={hubId} channel={c} keyConfigured={keyConfigured} /> : null}
                  </div>
                </div>
              </li>))}
          </ul>)}
        <nav className="mt-3 flex items-center justify-between text-sm" aria-label="Phân trang" data-testid="channel-pagination">
          {page > 1 ? <Link href={href(page - 1)} className={buttonClass.secondary}>Trang trước</Link> : <span />}
          <span className="text-xs text-slate-500">Trang {page}</span>
          {hasMore ? <Link href={href(page + 1)} className={buttonClass.secondary} data-testid="channel-next">Trang sau</Link> : <span />}
        </nav>
        {canManage && channels.length > 0 ? (
          <div className="mt-3 flex flex-col gap-2 border-t border-slate-100 pt-3 sm:flex-row sm:flex-wrap sm:items-center" data-testid="channel-bulk">
            <span className="text-xs text-slate-500">Đã chọn {selected.length}/100 (trên trang này)</span>
            <button type="button" className={buttonClass.secondary} disabled={busy} data-testid="select-all" onClick={() => setSelected(allSelected ? [] : pageIds)}>{allSelected ? "Bỏ chọn tất cả" : "Chọn tất cả trang này"}</button>
            <button type="button" className={buttonClass.warning} disabled={busy || selected.length === 0} onClick={() => run(() => bulkChannelsAction(workspaceId, hubId, selected, "archived"))}>Lưu trữ đã chọn</button>
            <button type="button" className={buttonClass.secondary} disabled={busy || selected.length === 0} onClick={() => run(() => bulkChannelsAction(workspaceId, hubId, selected, "active"))}>Khôi phục đã chọn</button>
            <select aria-label="Nhóm" className={`${inputClass} sm:w-56`} value={target} onChange={(e) => setTarget(e.target.value)}>
              <option value="">Chọn nhóm…</option>
              {activeGroups.map((g) => <option key={g.id} value={g.id}>{g.name}{g.platform ? ` · ${PLATFORM_LABEL[g.platform]}` : ""}</option>)}
            </select>
            <button type="button" className={buttonClass.secondary} disabled={busy || selected.length === 0 || !target} onClick={() => run(() => groupMembersAction(workspaceId, hubId, target, selected, "add"))}>Thêm vào nhóm</button>
            <button type="button" className={buttonClass.secondary} disabled={busy || selected.length === 0 || !target} onClick={() => run(() => groupMembersAction(workspaceId, hubId, target, selected, "remove"))}>Bỏ khỏi nhóm</button>
            <Msg state={bulk} />
          </div>) : null}
      </Card>

      {isOwner ? <Card><FanoutCapForm workspaceId={workspaceId} hubId={hubId} enabledCount={enabledCount} /></Card> : null}
      {isOwner ? <Card><FacebookReviewForm workspaceId={workspaceId} hubId={hubId} approved={facebookReview} /></Card> : null}

      <Card>
        <h2 className="text-base font-semibold text-slate-900">Nhóm kênh</h2>
        {groups.length === 0 ? <p className="mt-2 text-sm text-slate-600">Chưa có nhóm nào.</p> : (
          <ul className="mt-2 flex flex-wrap gap-2" data-testid="group-list">
            {groups.map((g) => (
              <li key={g.id}><Link href={href(1, platform, g.id)} className={groupId === g.id ? buttonClass.primary : buttonClass.secondary}>
                {g.name}{g.platform ? ` · ${PLATFORM_LABEL[g.platform]}` : ""}{g.brand ? ` · ${g.brand}` : ""}{g.status === "archived" ? " (lưu trữ)" : ""}</Link></li>))}
          </ul>)}
        {canManage && selectedGroup ? <GroupAdmin workspaceId={workspaceId} hubId={hubId} group={selectedGroup} /> : null}
        {canManage ? <GroupForm workspaceId={workspaceId} hubId={hubId} /> : null}
      </Card>

      {canManage ? <Card><FacebookConnect workspaceId={workspaceId} hubId={hubId} configured={facebookConnect} notice={facebookNotice} /></Card> : null}
      {canManage ? <Card><h2 className="mb-3 text-base font-semibold text-slate-900">Thêm kênh</h2><CreateChannelForm workspaceId={workspaceId} hubId={hubId} /></Card>
        : <p className="text-xs text-slate-500">Bạn chỉ có quyền xem kênh của HUB này.</p>}
    </div>
  );
}

function GroupAdmin({ workspaceId, hubId, group }: { workspaceId: string; hubId: string; group: ChannelGroup }) {
  const [note, setNote] = useState<ChannelActionState>({});
  const [busy, start] = useTransition();
  const archived = group.status === "archived";
  return (
    <div className="mt-3 rounded-lg border border-slate-200 p-3" data-testid="group-admin">
      <p className="text-sm font-medium text-slate-800 [overflow-wrap:anywhere]">Nhóm đang chọn: {group.name}{archived ? " (đã lưu trữ)" : ""}</p>
      <RenameForm label="Đổi tên nhóm" testId="group-rename" current={group.name} run={(p, fd) => renameGroupAction(workspaceId, hubId, group.id, p, fd)} />
      <div className="mt-2">
        <button type="button" disabled={busy} data-testid={archived ? "group-restore" : "group-archive"} className={archived ? buttonClass.secondary : buttonClass.warning}
          onClick={() => start(async () => setNote(await groupStatusAction(workspaceId, hubId, group.id, archived ? "active" : "archived")))}>
          {archived ? "Khôi phục nhóm" : "Lưu trữ nhóm"}</button>
        <Msg state={note} />
      </div>
    </div>
  );
}

function GroupForm({ workspaceId, hubId }: { workspaceId: string; hubId: string }) {
  const [state, action, pending] = useActionState<ChannelActionState, FormData>((p, fd) => createGroupAction(workspaceId, hubId, p, fd), {});
  return (
    <form action={action} className="mt-3 grid gap-2 sm:grid-cols-4" data-testid="group-create-form" key={state.ok ? "done" : "form"}>
      <input name="name" required maxLength={100} aria-label="Tên nhóm" placeholder="Tên nhóm" className={inputClass} disabled={pending} />
      <select name="platform" aria-label="Nền tảng nhóm" className={inputClass} disabled={pending} defaultValue="">
        <option value="">Mọi nền tảng</option>
        {(Object.keys(PLATFORM_LABEL) as Platform[]).map((p) => <option key={p} value={p}>{PLATFORM_LABEL[p]}</option>)}
      </select>
      <input name="brand" maxLength={100} aria-label="Thương hiệu" placeholder="Thương hiệu (tuỳ chọn)" className={inputClass} disabled={pending} />
      <button type="submit" disabled={pending} className={buttonClass.secondary}>{pending ? "Đang tạo…" : "Tạo nhóm"}</button>
      <div className="sm:col-span-4"><Msg state={state} /></div>
    </form>
  );
}

type AccessMember = { userId: string; label: string; workspaceRole: "admin" | "member"; role: "viewer" | "manager" | null };

/** Owner-only per-HUB ACL (CP04.1). Admin: viewer or manager grant; Member: viewer only. The database enforces all of it; this only mirrors it. */
export function AccessManager({ workspaceId, hubId, members }: { workspaceId: string; hubId: string; members: AccessMember[] }) {
  const [state, setState] = useState<ChannelActionState>({});
  const [busy, start] = useTransition();
  const run = (fn: () => Promise<ChannelActionState>) => start(async () => setState(await fn()));
  const badge = (m: AccessMember) => {
    if (!m.role) return "Không có quyền";
    if (m.workspaceRole === "admin") return m.role === "manager" ? HUB_ACCESS_LABELS.admin : "Admin (Chỉ xem)";
    return HUB_ACCESS_LABELS.member;
  };
  return (
    <div className="space-y-3" data-testid="hub-access">
      <div className="space-y-2 leading-[1.5]">
        <h2 className="text-base font-semibold text-slate-900">Quyền truy cập HUB</h2>
        <p className="text-xs text-slate-500">Chỉ Owner (Toàn quyền) cấp hoặc thu hồi quyền. Admin chỉ quản lý kênh của HUB được cấp; Member chỉ xem HUB được cấp. Mặc định không có quyền.</p>
      </div>
      {members.length === 0 ? <p className="text-sm text-slate-600" data-testid="access-empty">Chưa có Admin hoặc Member nào để cấp quyền cho HUB này.</p> : (
        <ul className="divide-y divide-slate-100">
          {members.map((m) => (
            <li key={m.userId} className="flex flex-col gap-2 py-2 sm:flex-row sm:items-center sm:justify-between" data-testid="access-item">
              <span className="min-w-0 text-sm text-slate-800 [overflow-wrap:anywhere]">{m.label} <Badge tone={m.role ? "indigo" : "neutral"}>{badge(m)}</Badge></span>
              <span className="flex flex-wrap gap-2">
                <button type="button" disabled={busy} className={buttonClass.secondary} onClick={() => run(() => grantAccessAction(workspaceId, hubId, m.userId, "viewer"))}>Chỉ xem</button>
                {m.workspaceRole === "admin" ? <button type="button" disabled={busy} className={buttonClass.secondary} onClick={() => run(() => grantAccessAction(workspaceId, hubId, m.userId, "manager"))}>Quản lý kênh</button> : null}
                {m.role ? <button type="button" disabled={busy} className={buttonClass.danger} onClick={() => run(() => revokeAccessAction(workspaceId, hubId, m.userId))}>Thu hồi</button> : null}
              </span>
            </li>))}
        </ul>)}
      <Msg state={state} />
    </div>
  );
}
