-- CP03 follow-up: keep the archived state of EVERY HUB's project consistent with the HUB registry (additive, replaces one
-- trigger function from 20261206090000; no data is changed).
--  * Before: only INERT HUB projects were guarded, so an Owner/Admin could archive the project of the legacy (non-inert,
--    protected) Football HUB with a direct UPDATE of content_projects.archived_at. The HUB stayed "active" while its
--    project refused new operations (existing project guards), i.e. Football would silently stop.
--  * Now: for any registered HUB, content_projects.archived_at can only change to the value that matches hubs.status
--    (active HUB => not archived; archived HUB => archived). archive_hub remains the only path that archives a HUB project.
--  * Pre-existing archived project that the backfill registered as an ACTIVE Football HUB: nothing is mutated here.
--    The row stays as-is (the guard only fires when archived_at changes) and the Owner/Admin may RESTORE it (archived_at
--    := null is consistent with an active HUB); re-archiving is refused. Projects without a HUB are unchanged.
--  * Automation modes, quota, windows, destinations and the worker are not touched.
begin;
create or replace function contentpilot_private.guard_inert_hub_project()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.archived_at is distinct from old.archived_at
     and exists (select 1 from public.hubs h
                 where (h.workspace_id, h.project_id) = (old.workspace_id, old.id)
                   and (new.archived_at is not null) <> (h.status = 'archived')) then
    raise exception 'The archive state of a HUB project is managed by the HUB' using errcode = '42501';
  end if;
  return new;
end $$;
commit;
