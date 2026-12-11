-- MANUAL rollback of 20261211170000_cp06_generation_result.sql (disposable DB / Owner-approved only). Run FIRST (before the image_store_record down script).
-- DESTROYS batch results. FAILS (by design) if any batch is already 'settled' or any revision/outcome references a result batch: the status check is re-added strictly.
begin;
drop function if exists public.record_generation_result(uuid, uuid, uuid, uuid, bigint, text, jsonb), public.record_budget_refusal(uuid, uuid, uuid, text);
drop function if exists contentpilot_private.cv_item_problem(jsonb, uuid, uuid, uuid, uuid), contentpilot_private.cv_add_outcome(uuid, uuid, uuid, uuid, uuid, text, text, uuid, integer),
  contentpilot_private.cv_render(jsonb);
drop table if exists public.cv_batch_results;
alter table public.cv_batch_state drop constraint cv_batch_state_status_check;
alter table public.cv_batch_state add constraint cv_batch_state_status_check check (status in ('planned', 'reserved', 'sent', 'failed_definitive', 'ambiguous',
  'reconciled_consumed', 'reconciled_actual', 'reconciled_released'));
create or replace function contentpilot_private.cv_batch_state_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op <> 'UPDATE' then raise exception 'cv_batch_state is not deletable' using errcode = 'CP615'; end if;
  if (new.batch_id, new.workspace_id, new.hub_id) is distinct from (old.batch_id, old.workspace_id, old.hub_id)
     or (old.request_hash is not null and new.request_hash is distinct from old.request_hash)
     or (old.claim_token is not null and new.claim_token is distinct from old.claim_token) then
    raise exception 'cv_batch_state identity is write-once' using errcode = 'CP615';
  end if;
  if (old.status, new.status) not in (('planned', 'reserved'), ('reserved', 'planned'), ('reserved', 'sent'), ('sent', 'failed_definitive'), ('sent', 'ambiguous'),
       ('ambiguous', 'reconciled_consumed'), ('ambiguous', 'reconciled_actual'), ('ambiguous', 'reconciled_released')) then
    raise exception 'illegal batch transition % -> %', old.status, new.status using errcode = 'CP615';
  end if;
  new.updated_at := now();
  return new;
end $$;
commit;
