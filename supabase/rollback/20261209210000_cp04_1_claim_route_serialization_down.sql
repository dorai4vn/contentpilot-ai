-- MANUAL rollback of 20261209210000_cp04_1_claim_route_serialization.sql. Never auto-applied. Run BEFORE the 20261209180000 down script.
-- Restores the checkpoint-4 guard_delivery_claim body (no advisory lock, no post-lock Off re-check). No data is touched.
begin;
drop trigger if exists publish_deliveries_queue_route_guard on public.publish_deliveries;
drop function if exists contentpilot_private.guard_delivery_queue();
create or replace function contentpilot_private.guard_delivery_claim()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_state text;
begin
  if new.status = 'sending' and old.status is distinct from 'sending' then
    v_state := contentpilot_private.route_send_state(new.workspace_id, new.destination_id);
    if v_state <> 'ok' then raise exception 'route_revalidation_failed:%', v_state using errcode = 'CP409'; end if;
  end if;
  return new;
end $$;
drop function if exists contentpilot_private.lock_destination_projects_shared(uuid, uuid);
commit;
