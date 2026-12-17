-- CP08 phase 2 (design docs/architecture/CP08_DESIGN.md rev. 5 §16 phase 2, §5.2, §6.4 G1-G3, §7, §14-15): Semi approval lifecycle RPCs + pq_release (held -> queued).
-- ONLY additive functions + one CREATE OR REPLACE of public.pq_supersede_revision (adds the atomic revoke of stale pending/approved approvals; every other line unchanged).
--   * Real send stays DENY: pq_send_authorization and pq_release_authorization are NOT touched (still the exact deny:cp08_not_installed stubs) => pq_release can only
--     raise the HARD denial today. No approval is ever consumed here (no begin_send change); no stop/quota/authorization/precall/abort/worker/UI/network/credential.
--   * Role semantics = existing HUB manager/Owner (hub_access_role(...) = 'manager', exactly like pq_cancel). Viewers, plain workspace members, the delivery worker and
--     strangers get 42501 (an unknown id gives the same 42501: no existence oracle).
--   * Every binding (channel, snapshot, content hash, platform) is derived server-side from the revision; the client only CONFIRMS (approve) and has no authority.
--   * revision_author_id is derived from the actual source: cv_selections.requested_by for kind='generated'; for kind='human_edit' ONLY the immutable
--     cp08_revision_authors row written by cp08_submit_human_edit (author = auth.uid()). Legacy/unknown author => `revision_author_unresolved`, fail closed.
-- Lock order (G3, = CP07 N-H1 extended): pq_hub_settings(SHARE) -> cv_variants(SHARE) -> pq_deliveries -> cp08_approvals. Approve/supersede/release/cancel are all consistent.
-- Down: supabase/rollback/20261218090000_cp08_phase2_approvals_release_down.sql (drops the 6 functions, restores the exact CP07 pq_supersede_revision).
begin;

-- Private audit helper: one append-only pq_audit_log row (ids only, no content/credential) + one scalar cp08_audit_log row for decisions.
create function contentpilot_private.cp08_approval_audit(p_approval_id uuid, p_event text, p_decision text) returns void
language plpgsql security definer set search_path = '' as $$
declare a public.cp08_approvals;
begin
  select * into a from public.cp08_approvals x where x.id = p_approval_id;
  insert into contentpilot_private.pq_audit_log (workspace_id, hub_id, actor_id, action, detail)
    values (a.workspace_id, a.hub_id, (select auth.uid()), 'cp08_approval_' || p_event,
      jsonb_build_object('approval_id', a.id, 'variant_id', a.variant_id, 'revision', a.revision, 'channel_id', a.channel_id, 'snapshot_id', a.snapshot_id,
        'approver_id', a.approver_id, 'revision_author_id', a.revision_author_id, 'self_approved', a.self_approved));
  if p_decision is not null then
    insert into contentpilot_private.cp08_audit_log (workspace_id, hub_id, actor_id, action, detail)
      values (a.workspace_id, a.hub_id, (select auth.uid()), 'approval_decided', jsonb_build_object('to_state', p_decision, 'kind', p_decision, 'mode', 'semi'));
  end if;
end $$;
revoke all on function contentpilot_private.cp08_approval_audit(uuid, text, text) from public, anon, authenticated, service_role;

-- request: a pending approval for the variant's ACTIVE revision (idempotent while one is live)
create function public.cp08_request_approval(p_variant_id uuid, p_revision integer) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_ws uuid; v_hub uuid; v public.cv_variants; r public.cv_variant_revisions; a public.cp08_approvals;
begin
  if p_variant_id is null or p_revision is null or p_revision < 1 then raise exception 'Invalid request' using errcode = '22023'; end if;
  select x.workspace_id, x.hub_id into v_ws, v_hub from public.cv_variants x where x.id = p_variant_id;
  if v_ws is null or public.hub_access_role(v_ws, v_hub) is distinct from 'manager' then raise exception 'Not allowed' using errcode = '42501'; end if;
  perform contentpilot_private.pq_assert_enabled(v_ws, v_hub);
  select * into v from public.cv_variants x where x.id = p_variant_id for share;
  if v.active_revision is distinct from p_revision then return jsonb_build_object('result', 'refused', 'reason', 'revision_not_active'); end if;
  select * into r from public.cv_variant_revisions x where (x.workspace_id, x.hub_id, x.variant_id, x.revision) = (v_ws, v_hub, p_variant_id, p_revision);
  if not found then return jsonb_build_object('result', 'refused', 'reason', 'revision_not_found'); end if;
  -- consumed = this exact binding already sent once: never resurrected (a revision's binding is immutable, so (variant, revision, channel, snapshot, hash) is the exact binding)
  if exists (select 1 from public.cp08_approvals x where (x.variant_id, x.revision, x.channel_id, x.snapshot_id, x.content_sha256) = (p_variant_id, p_revision, r.channel_id, r.snapshot_id, r.content_sha256) and x.status = 'consumed') then
    return jsonb_build_object('result', 'refused', 'reason', 'already_consumed');
  end if;
  -- atomic idempotency: the partial unique index cp08_approvals_live_key decides. Concurrent first requests all reach this INSERT; the losers wait for the winner's
  -- commit and take the DO NOTHING branch (no error, no second row, no second audit).
  insert into public.cp08_approvals (workspace_id, hub_id, variant_id, revision, story_id, channel_id, platform, snapshot_id, content_sha256)
    values (v_ws, v_hub, p_variant_id, p_revision, r.story_id, r.channel_id, v.platform, r.snapshot_id, r.content_sha256)
    on conflict (variant_id, revision) where status in ('pending', 'approved') do nothing returning * into a;
  if a.id is null then
    select * into a from public.cp08_approvals x where x.variant_id = p_variant_id and x.revision = p_revision and x.status in ('pending', 'approved');
    if not found then return jsonb_build_object('result', 'refused', 'reason', 'concurrent_change'); end if; -- the live row closed between conflict and read: caller retries
    return jsonb_build_object('result', 'exists', 'approval_id', a.id, 'status', a.status);
  end if;
  perform contentpilot_private.cp08_approval_audit(a.id, 'requested', null);
  return jsonb_build_object('result', 'requested', 'approval_id', a.id, 'revision', a.revision, 'channel_id', a.channel_id, 'snapshot_id', a.snapshot_id, 'content_sha256', a.content_sha256);
end $$;

-- approve: the caller CONFIRMS the exact revision/channel/snapshot/hash; any mismatch, stale revision, missing independent QC or unresolved author => refused, 0 writes
create function public.cp08_approve(p_approval_id uuid, p_revision integer, p_channel_id uuid, p_snapshot_id uuid, p_content_sha256 text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_ws uuid; v_hub uuid; v_var uuid; a public.cp08_approvals; r public.cv_variant_revisions; o public.cv_channel_outcomes; v_author uuid; v_uid uuid := (select auth.uid());
  v_active integer;
begin
  select x.workspace_id, x.hub_id, x.variant_id into v_ws, v_hub, v_var from public.cp08_approvals x where x.id = p_approval_id;
  if v_ws is null or public.hub_access_role(v_ws, v_hub) is distinct from 'manager' then raise exception 'Not allowed' using errcode = '42501'; end if;
  perform contentpilot_private.pq_assert_enabled(v_ws, v_hub);
  select x.active_revision into v_active from public.cv_variants x where x.id = v_var for share;
  select * into a from public.cp08_approvals x where x.id = p_approval_id for update;
  if a.status <> 'pending' then return jsonb_build_object('result', 'refused', 'reason', 'not_pending', 'status', a.status); end if;
  if (a.revision, a.channel_id, a.snapshot_id, a.content_sha256) is distinct from (p_revision, p_channel_id, p_snapshot_id, p_content_sha256) then
    return jsonb_build_object('result', 'refused', 'reason', 'binding_mismatch');
  end if;
  if v_active is distinct from a.revision then return jsonb_build_object('result', 'refused', 'reason', 'revision_not_active'); end if;
  select * into r from public.cv_variant_revisions x where (x.workspace_id, x.hub_id, x.variant_id, x.revision) = (a.workspace_id, a.hub_id, a.variant_id, a.revision);
  if not found or (r.channel_id, r.snapshot_id, r.content_sha256) is distinct from (a.channel_id, a.snapshot_id, a.content_sha256) then
    return jsonb_build_object('result', 'refused', 'reason', 'binding_mismatch');
  end if;
  -- H1: the latest QC outcome of THIS revision must be qc_pass (self-approval never replaces QC, OD-2)
  select * into o from public.cv_channel_outcomes x where (x.selection_id, x.channel_id) = (r.selection_id, r.channel_id) order by x.seq desc limit 1;
  if o.outcome is distinct from 'qc_pass' or (o.variant_id, o.revision) is distinct from (a.variant_id, a.revision) then
    return jsonb_build_object('result', 'refused', 'reason', 'qc_required');
  end if;
  -- author from the actual source (the generation requester); human_edit has no recorded author => fail closed
  if r.kind = 'generated' then
    select s.requested_by into v_author from public.cv_selections s where (s.workspace_id, s.hub_id, s.id) = (r.workspace_id, r.hub_id, r.selection_id);
  elsif r.kind = 'human_edit' then -- only the immutable provenance row written by cp08_submit_human_edit; legacy human_edit without one stays unresolved
    select x.author_id into v_author from public.cp08_revision_authors x where (x.variant_id, x.revision) = (r.variant_id, r.revision);
  end if;
  if v_author is null then return jsonb_build_object('result', 'refused', 'reason', 'revision_author_unresolved'); end if;
  update public.cp08_approvals set status = 'approved', approver_id = v_uid, revision_author_id = v_author, self_approved = (v_uid = v_author), decided_at = now() where id = a.id;
  perform contentpilot_private.cp08_approval_audit(a.id, 'approved', 'approved');
  return jsonb_build_object('result', 'approved', 'approval_id', a.id, 'self_approved', (v_uid = v_author));
end $$;

-- reject (pending only) / revoke (pending or approved): terminal, immutable afterwards (state-edge trigger of phase 1)
create function contentpilot_private.cp08_approval_close(p_approval_id uuid, p_to text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_ws uuid; v_hub uuid; v_var uuid; a public.cp08_approvals;
begin
  select x.workspace_id, x.hub_id, x.variant_id into v_ws, v_hub, v_var from public.cp08_approvals x where x.id = p_approval_id;
  if v_ws is null or public.hub_access_role(v_ws, v_hub) is distinct from 'manager' then raise exception 'Not allowed' using errcode = '42501'; end if;
  perform contentpilot_private.pq_assert_enabled(v_ws, v_hub);
  perform 1 from public.cv_variants x where x.id = v_var for share;
  select * into a from public.cp08_approvals x where x.id = p_approval_id for update;
  if a.status not in ('pending', 'approved') or (p_to = 'rejected' and a.status <> 'pending') then
    return jsonb_build_object('result', 'refused', 'reason', 'not_open', 'status', a.status);
  end if;
  update public.cp08_approvals set status = p_to, decided_at = coalesce(decided_at, now()) where id = a.id;
  perform contentpilot_private.cp08_approval_audit(a.id, p_to, p_to);
  return jsonb_build_object('result', p_to, 'approval_id', a.id);
end $$;
revoke all on function contentpilot_private.cp08_approval_close(uuid, text) from public, anon, authenticated, service_role;
create function public.cp08_reject_approval(p_approval_id uuid) returns jsonb
language sql security definer set search_path = '' as $$ select contentpilot_private.cp08_approval_close(p_approval_id, 'rejected') $$;
create function public.cp08_revoke_approval(p_approval_id uuid) returns jsonb
language sql security definer set search_path = '' as $$ select contentpilot_private.cp08_approval_close(p_approval_id, 'revoked') $$;

-- bulk approve with confirmation: each item is its own subtransaction (partial success is safe; a bad item changes nothing and never blocks the others).
-- Items run in (variant_id, approval_id) order = the G3 lock order across variants (variant SHARE -> approval row), so two bulks and the single-variant writers
-- (supersede locks its approvals in id order too) can never wait for each other in a cycle. A deadlock/lock timeout is never hidden: it is reported per item. The client has no authority: every item is re-validated server-side.
create function public.cp08_approve_bulk(p_items jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare it record; v_res jsonb := '[]'::jsonb; v_out jsonb; v_seen uuid[] := '{}';
begin
  if jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items) not between 1 and 50 then raise exception 'Invalid request' using errcode = '22023'; end if;
  begin
    perform 1 from jsonb_to_recordset(p_items) as x(approval_id uuid, revision integer, channel_id uuid, snapshot_id uuid, content_sha256 text);
  exception when others then raise exception 'Invalid request' using errcode = '22023';
  end;
  for it in select x.* from jsonb_to_recordset(p_items) as x(approval_id uuid, revision integer, channel_id uuid, snapshot_id uuid, content_sha256 text) left join public.cp08_approvals ap on ap.id = x.approval_id order by ap.variant_id nulls last, x.approval_id loop
    if it.approval_id is null or it.approval_id = any (v_seen) then
      v_res := v_res || jsonb_build_object('approval_id', it.approval_id, 'result', 'refused', 'reason', 'invalid_item');
      continue;
    end if;
    v_seen := v_seen || it.approval_id;
    begin
      v_out := public.cp08_approve(it.approval_id, it.revision, it.channel_id, it.snapshot_id, it.content_sha256);
    exception
      when sqlstate '42501' then v_out := jsonb_build_object('result', 'refused', 'reason', 'not_allowed');
      when sqlstate '40P01' then v_out := jsonb_build_object('result', 'refused', 'reason', 'deadlock_detected');
      when sqlstate '55P03' then v_out := jsonb_build_object('result', 'refused', 'reason', 'lock_unavailable');
      when others then v_out := jsonb_build_object('result', 'refused', 'reason', 'error');
    end;
    v_res := v_res || (jsonb_build_object('approval_id', it.approval_id) || v_out);
  end loop;
  return jsonb_build_object('result', 'done', 'items', v_res);
end $$;

-- pq_release (G2): held -> queued only when the CP08 release hook returns exactly 'allow'. HARD denial (stub / NULL / unknown / attempts_exhausted) => raise CP714, 0 writes;
-- a recoverable deny:<code> (design §6.4 G1 table, DR-6) => result 'refused', 0 writes. No lease, no attempt, no provider call, no approval consumed; begin_send re-checks everything.
create function public.pq_release(p_delivery_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_ws uuid; v_hub uuid; v_var uuid; d public.pq_deliveries; v_auth text; v_code text;
begin
  select x.workspace_id, x.hub_id, x.variant_id into v_ws, v_hub, v_var from public.pq_deliveries x where x.id = p_delivery_id;
  if v_ws is null or public.hub_access_role(v_ws, v_hub) is distinct from 'manager' then raise exception 'Not allowed' using errcode = '42501'; end if;
  perform contentpilot_private.pq_assert_enabled(v_ws, v_hub);
  perform 1 from public.cv_variants x where x.id = v_var for share;
  select * into d from public.pq_deliveries x where x.id = p_delivery_id for update;
  if d.state <> 'held' then return jsonb_build_object('result', 'not_held', 'state', d.state); end if;
  if d.attempt_count >= d.max_attempts then raise exception 'attempts_exhausted' using errcode = 'CP714'; end if;
  v_auth := contentpilot_private.pq_release_authorization(d.id);
  if v_auth is distinct from 'allow' then
    -- dr5_recoverable_allowlist (exact; must equal design §6.4 G1 "Phục hồi được" and the begin_send allowlist, test DR-6)
    v_code := case when pg_catalog.left(v_auth, 5) = 'deny:' and pg_catalog.substr(v_auth, 6) = any (array['mode_off', 'approval_required', 'auto_window_expired', 'not_scheduled', 'auto_not_opted_in', 'quota_exhausted', 'stopped_hub', 'stopped_group', 'stopped_channel', 'stop_state_missing', 'membership_changed', 'channel_ineligible', 'profile_limit', 'image_gate', 'duplicate']::text[])
                   then pg_catalog.substr(v_auth, 6) end;
    if v_code is null then raise exception 'release_denied' using errcode = 'CP714'; end if;
    return jsonb_build_object('result', 'refused', 'reason', v_code);
  end if;
  update public.pq_deliveries set state = 'queued', held_reason = null where id = d.id;
  insert into contentpilot_private.pq_audit_log (workspace_id, hub_id, actor_id, action, detail)
    values (d.workspace_id, d.hub_id, (select auth.uid()), 'pq_release', jsonb_build_object('delivery_id', d.id, 'from', 'held', 'held_reason', d.held_reason));
  return jsonb_build_object('result', 'queued', 'delivery_id', d.id);
end $$;

-- pq_supersede_revision: IDENTICAL to the CP07 body plus the final atomic revoke of stale approvals (revision no longer active, or binding differs from the active revision).
create or replace function public.pq_supersede_revision(p_variant_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_ws uuid; v_hub uuid; v public.cv_variants; r public.cv_variant_revisions; b public.cv_variant_asset_bindings; c public.social_channels; d public.pq_deliveries;
  v_ok boolean; v_res jsonb := '[]'::jsonb; v_revoked integer;
begin
  if p_variant_id is null then raise exception 'Invalid request' using errcode = '22023'; end if;
  select x.workspace_id, x.hub_id into v_ws, v_hub from public.cv_variants x where x.id = p_variant_id;
  if v_ws is null or not contentpilot_private.can_run_delivery_worker(v_ws) then raise exception 'Not allowed' using errcode = '42501'; end if;
  perform contentpilot_private.pq_assert_enabled(v_ws, v_hub);
  select * into v from public.cv_variants x where x.id = p_variant_id for share;
  select * into r from public.cv_variant_revisions x where (x.workspace_id, x.hub_id, x.variant_id, x.revision) = (v_ws, v_hub, p_variant_id, v.active_revision);
  select * into b from public.cv_variant_asset_bindings x where (x.variant_id, x.revision) = (p_variant_id, v.active_revision);
  select * into c from public.social_channels x where (x.workspace_id, x.hub_id, x.id) = (v_ws, v_hub, v.channel_id);
  v_ok := r.snapshot_id is not null and b.asset_id is not null and c.id is not null;
  for d in select * from public.pq_deliveries x where x.variant_id = p_variant_id order by x.id for update loop
    if d.state not in ('held', 'queued', 'leased') then
      v_res := v_res || jsonb_build_object('delivery_id', d.id, 'result', 'refused', 'state', d.state); -- sending / unknown / sent / ... are never touched
    elsif d.revision = v.active_revision then
      v_res := v_res || jsonb_build_object('delivery_id', d.id, 'result', 'unchanged', 'state', d.state); -- idempotent
    else
      -- fail closed: without a complete new handoff the old identity stays but the job is held (H1 refuses it later)
      update public.pq_deliveries set state = 'held', held_reason = case when v_ok then 'revision_superseded' else 'h1_stale' end,
        revision = case when v_ok then v.active_revision else revision end,
        snapshot_id = case when v_ok then r.snapshot_id else snapshot_id end,
        asset_id = case when v_ok then b.asset_id else asset_id end,
        spec_key = case when v_ok then b.spec_key else spec_key end,
        credential_version = case when v_ok then c.credential_version else credential_version end
        where id = d.id;
      perform contentpilot_private.pq_drop_lease(d.id); -- fence+1: a leased token can no longer begin_send
      insert into contentpilot_private.pq_audit_log (workspace_id, hub_id, actor_id, action, detail)
        values (v_ws, v_hub, (select auth.uid()), 'pq_supersede_revision', jsonb_build_object('delivery_id', d.id, 'from', d.state, 'old_revision', d.revision, 'new_revision', v.active_revision, 'complete', v_ok));
      v_res := v_res || jsonb_build_object('delivery_id', d.id, 'result', 'superseded', 'from', d.state);
    end if;
  end loop;
  -- CP08 phase 2 (§7): same transaction, after deliveries (G3). An approval never moves to another revision; pending/approved ones of a stale binding become revoked.
  perform 1 from public.cp08_approvals a where a.variant_id = p_variant_id and a.status in ('pending', 'approved') order by a.id for update; -- id order = bulk approve order
  update public.cp08_approvals a set status = 'revoked', decided_at = coalesce(a.decided_at, now())
   where a.variant_id = p_variant_id and a.status in ('pending', 'approved')
     and (a.revision is distinct from v.active_revision or a.channel_id is distinct from v.channel_id
          or a.snapshot_id is distinct from r.snapshot_id or a.content_sha256 is distinct from r.content_sha256);
  get diagnostics v_revoked = row_count;
  if v_revoked > 0 then
    insert into contentpilot_private.cp08_audit_log (workspace_id, hub_id, actor_id, action, detail)
      values (v_ws, v_hub, (select auth.uid()), 'approval_decided', jsonb_build_object('to_state', 'revoked', 'kind', 'revoked', 'mode', 'semi', 'count', v_revoked));
  end if;
  return jsonb_build_object('result', case when jsonb_array_length(v_res) = 0 then 'no_delivery' else 'done' end, 'deliveries', v_res);
end $$;

-- H2 (§5.2/§7): same-transaction revoke on the ACTUAL pointer writer. Every pointer move (cv_set_active_revision = CP06 activate/deactivate/finish/QC callers, or any
-- other UPDATE of active_revision) revokes pending/approved approvals of a revision that is no longer active, before the writer commits => no stale live row after commit.
-- G3: the writer already holds cv_variants FOR UPDATE, then approvals in id order (variant -> approvals, same as approve/close/supersede). No CP07 setting is read (works while OFF).
-- Terminal rows are untouched; no-op writes (same revision) do not fire. One per-row append-only audit (actor = auth.uid(), ids/binding only, no content). A later
-- supersede finds nothing left to revoke, so no duplicate audit. A rollback of the writer transaction rolls back the revoke and its audit with it.
create function contentpilot_private.cp08_revoke_stale_on_pointer() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  for v_id in select a.id from public.cp08_approvals a where a.variant_id = new.id and a.status in ('pending', 'approved') and a.revision is distinct from new.active_revision order by a.id for update loop
    update public.cp08_approvals set status = 'revoked', decided_at = coalesce(decided_at, now()) where id = v_id;
    perform contentpilot_private.cp08_approval_audit(v_id, 'revoked', 'revoked');
  end loop;
  return null;
end $$;
revoke all on function contentpilot_private.cp08_revoke_stale_on_pointer() from public, anon, authenticated, service_role;
create trigger cv_variants_cp08_revoke_stale after update of active_revision on public.cv_variants
  for each row when (old.active_revision is distinct from new.active_revision) execute function contentpilot_private.cp08_revoke_stale_on_pointer();

-- OD-2 provenance (E1): immutable author of a human_edit revision. Written ONLY by cp08_submit_human_edit from auth.uid(); no API DML, no update/delete.
create table public.cp08_revision_authors (
  workspace_id uuid not null,
  hub_id       uuid not null,
  variant_id   uuid not null,
  revision     integer not null,
  author_id    uuid not null,
  source       text not null default 'human_edit' check (source = 'human_edit'),
  created_at   timestamptz not null default now(),
  primary key (variant_id, revision),
  constraint cp08_revision_authors_revision_fkey foreign key (workspace_id, hub_id, variant_id, revision)
    references public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision) on delete restrict
);
create trigger cp08_revision_authors_immutable before update or delete on public.cp08_revision_authors for each row execute function contentpilot_private.refuse_change();
create trigger cp08_revision_authors_no_truncate before truncate on public.cp08_revision_authors for each statement execute function contentpilot_private.refuse_change();
alter table public.cp08_revision_authors enable row level security;
revoke all on table public.cp08_revision_authors from public, anon, authenticated, service_role;
grant select on table public.cp08_revision_authors to authenticated;
create policy "HUB managers read cp08_revision_authors" on public.cp08_revision_authors for select to authenticated using (public.has_hub_access(workspace_id, hub_id, 'manager'));

-- Submit a human edit as a NEW immutable revision (manager/Owner; author = auth.uid(), never a parameter). It records ONLY the revision, its pinned-fact links, the
-- author and a `candidate` outcome. It writes NO QC row/verdict, no asset binding, no pointer move: the revision cannot become qc_pass or active until the existing
-- engine path (QC on the exact hash -> asset binding -> differentiation round -> activate_variant_revision) runs, so cp08_approve keeps refusing it (qc_required).
-- Fails closed while CP06 is OFF (cp06_assert_enabled). Text validation reuses cv_item_problem (shape/pinned facts/hashtags/length); its only acceptable result here
-- is 'qc' (every check before the QC block passed; the QC block cannot be satisfied by a caller and is never supplied).
create function public.cp08_submit_human_edit(p_variant_id uuid, p_base_revision integer, p_expected_seq bigint, p_segments jsonb, p_hashtags jsonb default '[]'::jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_ws uuid; v_hub uuid; v public.cv_variants; b public.cv_variant_revisions; v_uid uuid := (select auth.uid()); v_ver text; v_segs jsonb;
  v_tags jsonb := coalesce(p_hashtags, '[]'::jsonb); v_rev integer; v_text text; v_sha text;
begin
  if p_variant_id is null or p_base_revision is null or p_base_revision < 1 or p_expected_seq is null or v_uid is null then raise exception 'Invalid request' using errcode = '22023'; end if;
  select x.workspace_id, x.hub_id into v_ws, v_hub from public.cv_variants x where x.id = p_variant_id;
  if v_ws is null or public.hub_access_role(v_ws, v_hub) is distinct from 'manager' then raise exception 'Not allowed' using errcode = '42501'; end if;
  perform contentpilot_private.cp06_assert_enabled(v_ws, v_hub);
  -- Lock order = CP06 (activate/QC/generation): cv_selection advisory FIRST, then the variant row. The base revision is immutable, so its selection_id can be read
  -- unlocked; the exact active base/seq is re-read under the variant lock below (taking SHARE before the advisory would deadlock against activate's pointer UPDATE).
  select * into b from public.cv_variant_revisions x where (x.workspace_id, x.hub_id, x.variant_id, x.revision) = (v_ws, v_hub, p_variant_id, p_base_revision);
  if not found then return jsonb_build_object('result', 'refused', 'reason', 'stale_base'); end if; -- a base that does not exist can never be the active one
  perform pg_advisory_xact_lock(hashtextextended('cv_selection:' || b.selection_id, 0));
  -- FOR UPDATE (not SHARE): a variant spans selections (unique per story+channel), so the per-selection advisory lock does not serialize two submits from different selections;
  -- the exclusive row lock does, and it makes max(revision)+1 below race-free against generation / QC writers (same advisory -> variant order, they also lock FOR UPDATE).
  select * into v from public.cv_variants x where x.id = p_variant_id for update;
  if v.active_revision is distinct from p_base_revision or v.pointer_seq is distinct from p_expected_seq then return jsonb_build_object('result', 'refused', 'reason', 'stale_base'); end if;
  select s.qc_code_version into v_ver from public.cv_selections s where (s.workspace_id, s.hub_id, s.id) = (b.workspace_id, b.hub_id, b.selection_id);
  if contentpilot_private.cv_item_problem(jsonb_build_object('segments', p_segments, 'hashtags', v_tags, 'qc_code_version', v_ver), v_ws, v_hub, b.selection_id, b.story_id) is distinct from 'qc' then
    return jsonb_build_object('result', 'refused', 'reason', 'invalid_edit');
  end if;
  select jsonb_agg(jsonb_build_object('field', e.value ->> 'field', 'text', e.value ->> 'text', 'break_after', (e.value ->> 'break_after')::boolean,
           'intent', e.value ->> 'intent', 'claim_ids', e.value -> 'claim_ids') order by e.ordinality) into v_segs
    from jsonb_array_elements(p_segments) with ordinality e(value, ordinality);
  v_text := contentpilot_private.cv_render_final(v_segs, v_tags);
  v_sha := encode(sha256(convert_to(v_text, 'UTF8')), 'hex');
  if v_sha = b.content_sha256 then return jsonb_build_object('result', 'refused', 'reason', 'no_change'); end if;
  select coalesce(max(x.revision), 0) + 1 into v_rev from public.cv_variant_revisions x where x.variant_id = p_variant_id;
  insert into public.cv_variant_revisions (workspace_id, hub_id, variant_id, revision, story_id, channel_id, selection_id, snapshot_id, kind, generation_attempt,
      headline, body, cta, rendered_text, hashtags, segments, content_sha256, qc_code_version)
  select v_ws, v_hub, p_variant_id, v_rev, b.story_id, b.channel_id, b.selection_id, b.snapshot_id, 'human_edit',
      least(10, (select count(*) from public.cv_variant_revisions y where y.variant_id = p_variant_id and y.selection_id = b.selection_id) + 1),
      (select string_agg(e ->> 'text', ' ') from jsonb_array_elements(v_segs) e where e ->> 'field' = 'headline'),
      (select string_agg(e ->> 'text', ' ') from jsonb_array_elements(v_segs) e where e ->> 'field' = 'body'),
      (select string_agg(e ->> 'text', ' ') from jsonb_array_elements(v_segs) e where e ->> 'field' = 'cta'),
      v_text, v_tags, v_segs, v_sha, v_ver;
  insert into public.cv_variant_revision_facts (workspace_id, hub_id, variant_id, revision, selection_id, story_id, fact_id, segment_seq)
  select distinct v_ws, v_hub, p_variant_id, v_rev, b.selection_id, b.story_id, c #>> '{}', (e.ordinality - 1)::int
    from jsonb_array_elements(v_segs) with ordinality e(value, ordinality), jsonb_array_elements(e.value -> 'claim_ids') c;
  insert into public.cp08_revision_authors (workspace_id, hub_id, variant_id, revision, author_id) values (v_ws, v_hub, p_variant_id, v_rev, v_uid);
  perform contentpilot_private.cv_add_outcome(v_ws, v_hub, b.selection_id, b.channel_id, b.story_id, 'candidate', null, p_variant_id, v_rev);
  insert into contentpilot_private.pq_audit_log (workspace_id, hub_id, actor_id, action, detail)
    values (v_ws, v_hub, v_uid, 'cp08_human_edit_submitted', jsonb_build_object('variant_id', p_variant_id, 'revision', v_rev, 'base_revision', p_base_revision, 'content_sha256', v_sha, 'author_id', v_uid));
  return jsonb_build_object('result', 'submitted', 'variant_id', p_variant_id, 'revision', v_rev, 'content_sha256', v_sha);
end $$;

-- E2: independent QC of a human edit. ENGINE role only (same trust as record_generation_result: no authenticated/service_role grant, and refused for any auth.uid() session, so an
-- editor/manager/Owner can never record a verdict). Only qc_text_pass|qc_fail is writable (validated by the SAME cv_item_problem rule registry / mandatory coverage / verdict
-- consistency / pinned facts); qc_pass still needs the existing asset binding + differentiation round, activation the existing activate_variant_revision. Refuses: CP06 OFF,
-- revision that is not an authored human_edit, hash mismatch, a revision that is no longer the variant's latest / the channel's latest outcome (stale edit). Exact replay writes nothing.
create function public.cp08_record_edit_qc(p_workspace_id uuid, p_hub_id uuid, p_variant_id uuid, p_revision integer, p_content_sha256 text, p_qc jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r public.cv_variant_revisions; o public.cv_channel_outcomes; v_on boolean;
begin
  if p_workspace_id is null or p_hub_id is null or p_variant_id is null or p_revision is null or coalesce(p_content_sha256, '') !~ '^[0-9a-f]{64}$'
     or jsonb_typeof(p_qc) is distinct from 'object' or (select auth.uid()) is not null then raise exception 'Invalid request' using errcode = '22023'; end if;
  select * into r from public.cv_variant_revisions x where (x.workspace_id, x.hub_id, x.variant_id, x.revision) = (p_workspace_id, p_hub_id, p_variant_id, p_revision);
  if not found then return jsonb_build_object('result', 'refused', 'reason', 'unknown_revision'); end if;
  -- actual CP06 order (record_generation_result header, settle): HUB setting FOR SHARE, then cv_selection advisory, then variant. Advisory-before-SHARE would deadlock with a queued
  -- exclusive setting writer (set_cp06_hub_enabled) against any CP06 writer holding the advisory that wants SHARE. The revision's selection_id is immutable, so the read above is safe.
  select s.enabled into v_on from contentpilot_private.cp06_hub_settings s where (s.workspace_id, s.hub_id) = (p_workspace_id, p_hub_id) for share;
  perform pg_advisory_xact_lock(hashtextextended('cv_selection:' || r.selection_id, 0));
  if v_on is distinct from true then return jsonb_build_object('result', 'refused', 'reason', 'hub_off'); end if;
  perform 1 from public.cv_variants v where v.id = p_variant_id for update;
  if r.kind <> 'human_edit' or not exists (select 1 from public.cp08_revision_authors a where (a.variant_id, a.revision) = (p_variant_id, p_revision)) then
    return jsonb_build_object('result', 'refused', 'reason', 'not_human_edit'); end if;
  if r.content_sha256 <> p_content_sha256 then return jsonb_build_object('result', 'refused', 'reason', 'hash_mismatch'); end if;
  select * into o from public.cv_channel_outcomes x where (x.selection_id, x.channel_id) = (r.selection_id, r.channel_id) order by x.seq desc limit 1;
  if (select max(x.revision) from public.cv_variant_revisions x where x.variant_id = p_variant_id) <> p_revision or (o.variant_id, o.revision) is distinct from (p_variant_id, p_revision) then
    return jsonb_build_object('result', 'refused', 'reason', 'stale_edit'); end if;
  if o.outcome not in ('candidate', 'qc_text_pass', 'qc_fail') then return jsonb_build_object('result', 'refused', 'reason', 'not_candidate'); end if;
  -- the payload is validated by the real rule registry in EVERY case (also on replay), so a changed/malformed payload is never reported as a replay
  if contentpilot_private.cv_item_problem(jsonb_build_object('segments', r.segments, 'hashtags', r.hashtags, 'qc_code_version', r.qc_code_version, 'qc', p_qc),
       p_workspace_id, p_hub_id, r.selection_id, r.story_id) is not null then return jsonb_build_object('result', 'refused', 'reason', 'invalid_qc'); end if;
  if o.outcome in ('qc_text_pass', 'qc_fail') then
    -- exact replay only: same outcome AND same normalized row multiset (nullable fields normalized as at insert); anything else is a conflict, zero writes
    if p_qc ->> 'outcome' is distinct from o.outcome or
       (select coalesce(jsonb_agg(j order by j::text), '[]') from (select jsonb_build_object('rule_id', x.rule_id, 'result', x.result, 'reason_code', x.reason_code,
          'segment_seq', x.segment_seq, 'detail', x.detail) j from public.cv_variant_qc_results x where x.variant_id = p_variant_id and x.revision = p_revision) a)
       is distinct from
       (select coalesce(jsonb_agg(j order by j::text), '[]') from (select jsonb_build_object('rule_id', q ->> 'rule_id', 'result', q ->> 'result', 'reason_code', nullif(q ->> 'reason_code', ''),
          'segment_seq', (q ->> 'segment_seq')::int, 'detail', nullif(q ->> 'detail', '')) j from jsonb_array_elements(p_qc -> 'results') q) b)
    then return jsonb_build_object('result', 'refused', 'reason', 'replay_conflict'); end if;
    return jsonb_build_object('result', 'recorded', 'outcome', o.outcome, 'replayed', true);
  end if;
  insert into public.cv_variant_qc_results (workspace_id, hub_id, variant_id, revision, rule_id, result, reason_code, segment_seq, detail)
  select p_workspace_id, p_hub_id, p_variant_id, p_revision, q ->> 'rule_id', q ->> 'result', nullif(q ->> 'reason_code', ''), (q ->> 'segment_seq')::int, nullif(q ->> 'detail', '')
    from jsonb_array_elements(p_qc -> 'results') q;
  perform contentpilot_private.cv_add_outcome(p_workspace_id, p_hub_id, r.selection_id, r.channel_id, r.story_id, p_qc ->> 'outcome', null, p_variant_id, p_revision);
  insert into contentpilot_private.pq_audit_log (workspace_id, hub_id, actor_id, action, detail)
    values (p_workspace_id, p_hub_id, null, 'cp08_edit_qc_recorded', jsonb_build_object('variant_id', p_variant_id, 'revision', p_revision, 'content_sha256', r.content_sha256, 'outcome', p_qc ->> 'outcome'));
  return jsonb_build_object('result', 'recorded', 'outcome', p_qc ->> 'outcome', 'replayed', false);
end $$;
revoke all on function public.cp08_record_edit_qc(uuid, uuid, uuid, integer, text, jsonb) from public, anon, authenticated, service_role;
grant execute on function public.cp08_record_edit_qc(uuid, uuid, uuid, integer, text, jsonb) to contentpilot_cp06_engine;

revoke all on function public.cp08_request_approval(uuid, integer), public.cp08_approve(uuid, integer, uuid, uuid, text), public.cp08_reject_approval(uuid),
  public.cp08_revoke_approval(uuid), public.cp08_approve_bulk(jsonb), public.pq_release(uuid), public.cp08_submit_human_edit(uuid, integer, bigint, jsonb, jsonb) from public, anon, authenticated, service_role;
grant execute on function public.cp08_request_approval(uuid, integer), public.cp08_approve(uuid, integer, uuid, uuid, text), public.cp08_reject_approval(uuid),
  public.cp08_revoke_approval(uuid), public.cp08_approve_bulk(jsonb), public.pq_release(uuid), public.cp08_submit_human_edit(uuid, integer, bigint, jsonb, jsonb) to authenticated;

commit;
