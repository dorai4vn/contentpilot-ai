-- CP08 phase 2 down: drops the 6 phase-2 functions and restores the EXACT CP07 body of public.pq_supersede_revision (same signature/ACL; CREATE OR REPLACE keeps the grants).
-- DISPOSABLE database / Owner-approved backup only. REFUSES while a pending/approved approval exists (without the revoke path in supersede it could go stale undetected).
-- Terminal approvals, audit rows and queued deliveries are plain data and stay valid for the phase-1 schema. Run BEFORE the phase-1 down and the CP07 down scripts.
begin;
do $$
begin
  if exists (select 1 from public.cp08_approvals where status in ('pending', 'approved')) then
    raise exception 'CP08 phase 2 down refused: a pending/approved approval exists' using errcode = 'CP409';
  end if;
end $$;
do $$
begin
  if exists (select 1 from public.cp08_revision_authors) then
    raise exception 'CP08 phase 2 down refused: human-edit authorship rows exist (provenance is retained business data)' using errcode = 'CP409';
  end if;
end $$;
drop function public.cp08_record_edit_qc(uuid, uuid, uuid, integer, text, jsonb);
drop function public.cp08_submit_human_edit(uuid, integer, bigint, jsonb, jsonb);
drop table public.cp08_revision_authors;
drop trigger cv_variants_cp08_revoke_stale on public.cv_variants;
drop function contentpilot_private.cp08_revoke_stale_on_pointer();
drop function public.pq_release(uuid);
drop function public.cp08_approve_bulk(jsonb);
drop function public.cp08_revoke_approval(uuid);
drop function public.cp08_reject_approval(uuid);
drop function public.cp08_approve(uuid, integer, uuid, uuid, text);
drop function public.cp08_request_approval(uuid, integer);
drop function contentpilot_private.cp08_approval_close(uuid, text);
drop function contentpilot_private.cp08_approval_audit(uuid, text, text);
-- exact CP07 body (supabase/migrations/20261213120000_cp07_queue_supersede.sql)
create or replace function public.pq_supersede_revision(p_variant_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_ws uuid; v_hub uuid; v public.cv_variants; r public.cv_variant_revisions; b public.cv_variant_asset_bindings; c public.social_channels; d public.pq_deliveries;
  v_ok boolean; v_res jsonb := '[]'::jsonb;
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
  return jsonb_build_object('result', case when jsonb_array_length(v_res) = 0 then 'no_delivery' else 'done' end, 'deliveries', v_res);
end $$;

commit;
