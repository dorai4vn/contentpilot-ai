-- CP04.1 final QC: serialise the delivery claim / queue-creation paths with the route + mode setters.
-- Finding: set_sports_delivery_route and set_sports_automation_mode hold pg_advisory_xact_lock('automation:'||workspace||project), but
-- claim_social_deliveries (queued/approved -> sending) took no such lock. Its route_send_state check ran on the statement snapshot, so a
-- claim that started before "Off" committed could finish AFTER a route switch had checked "no outstanding work" (an uncommitted
-- 'sending' row is invisible to it) => one send to the old destination after the switch.
-- NOTE: a queued/failed-retry/approved-undelivered row already counts as outstanding, so a claim cannot slip past a switch through
-- an existing row; the real gaps were (a) queue creation by approval racing the switch (uncommitted row invisible to the check) and
-- (b) emergency stop: a claim whose statement started before "Off" committed could still start sending afterwards.
-- Fix: the claim and queue-creation triggers take the SAME advisory lock in SHARED mode (claims stay concurrent with each other; they
-- exclude only the setters), then re-evaluate route_send_state on a fresh snapshot. Either the claim commits first (the setter then
-- sees the 'sending' row and refuses: route_blocked_outstanding) or the setter commits first (the claim then sees the new route and
-- fails closed). Auto claims were already serialised: set_sports_automation_mode closes the open window, which row-locks against
-- claim_sports_auto_publish's FOR UPDATE on that window; the auto trigger additionally re-runs route_send_state.
-- Lock order: claim row locks -> shared advisory (setters take destination row -> advisory X and only read delivery tables): no cycle.
-- Residual (documented): an external network call already started cannot be undone or covered by a DB lock.
begin;

create function contentpilot_private.lock_destination_projects_shared(p_workspace_id uuid, p_destination_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_project uuid;
begin
  for v_project in
    select x.project_id from (
      select m.project_id from contentpilot_private.sports_automation_modes m where m.workspace_id = p_workspace_id and m.destination_id = p_destination_id
      union
      select r.project_id from contentpilot_private.sports_delivery_routes r
       where r.workspace_id = p_workspace_id and (r.destination_id = p_destination_id or r.legacy_destination_id = p_destination_id)
    ) x order by x.project_id
  loop
    perform pg_advisory_xact_lock_shared(hashtextextended('automation:' || p_workspace_id::text || v_project::text, 0));
  end loop;
end $$;
revoke all on function contentpilot_private.lock_destination_projects_shared(uuid, uuid) from public, anon, authenticated, service_role;

create or replace function contentpilot_private.guard_delivery_claim()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_state text;
begin
  if new.status = 'sending' and old.status is distinct from 'sending' then
    perform contentpilot_private.lock_destination_projects_shared(new.workspace_id, new.destination_id);
    -- Emergency stop is a hard barrier: the claim query read mode on a statement snapshot, so re-check it after the lock. Same
    -- predicate as the claim candidates (a Semi/Auto mode row for this destination); once "Off" commits no claim can start.
    if not exists (select 1 from contentpilot_private.sports_automation_modes m
                   where m.workspace_id = new.workspace_id and m.destination_id = new.destination_id and m.mode in ('semi', 'auto')) then
      raise exception 'route_revalidation_failed:automation_off' using errcode = 'CP409';
    end if;
    v_state := contentpilot_private.route_send_state(new.workspace_id, new.destination_id);
    if v_state <> 'ok' then raise exception 'route_revalidation_failed:%', v_state using errcode = 'CP409'; end if;
  end if;
  return new;
end $$;

-- Queue creation (approval): same lock, so a request cannot be queued onto a destination while a route switch is deciding.
-- Only the two "destination no longer owned by the route" states reject; Off/credential states keep the legacy approve behaviour
-- (the claim guard still blocks the send).
create function contentpilot_private.guard_delivery_queue()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_state text;
begin
  perform contentpilot_private.lock_destination_projects_shared(new.workspace_id, new.destination_id);
  v_state := contentpilot_private.route_send_state(new.workspace_id, new.destination_id);
  if v_state in ('legacy_destination_inactive', 'route_not_selected') then
    raise exception 'route_revalidation_failed:%', v_state using errcode = 'CP409';
  end if;
  return new;
end $$;
create trigger publish_deliveries_queue_route_guard before insert on public.publish_deliveries
for each row execute function contentpilot_private.guard_delivery_queue();
revoke all on function contentpilot_private.guard_delivery_queue() from public, anon, authenticated, service_role;

commit;
