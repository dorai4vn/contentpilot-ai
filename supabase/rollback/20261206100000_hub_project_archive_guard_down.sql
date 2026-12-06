-- Manual recovery (never auto-applied): restore the CP03 guard that only covers inert HUB projects.
-- Run BEFORE 20261206090000_hub_registry_down.sql (that script drops the function altogether).
begin;
create or replace function contentpilot_private.guard_inert_hub_project()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.archived_at is distinct from old.archived_at
     and exists (select 1 from public.hubs h
                 where (h.workspace_id, h.project_id) = (old.workspace_id, old.id) and h.inert
                   and (new.archived_at is not null) <> (h.status = 'archived')) then
    raise exception 'The archive state of a HUB project is managed by the HUB' using errcode = '42501';
  end if;
  return new;
end $$;
commit;
