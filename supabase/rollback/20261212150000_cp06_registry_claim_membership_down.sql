-- Rollback of 20261212150000: restore the 13-arg ingest_story_source without the membership pre-check.
begin;
create or replace function public.ingest_story_source(p_workspace_id uuid, p_hub_id uuid, p_story_id uuid, p_event_key text, p_identity_version text, p_identity_resolved boolean,
  p_follows_story_id uuid, p_source_url text, p_title text, p_summary text, p_rss_image_url text, p_facts jsonb, p_registry_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_out jsonb; v_pinned uuid; v_was_final boolean;
begin
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  if p_registry_id is null or not exists (select 1 from public.cv_entity_registries r where (r.workspace_id, r.hub_id, r.id) = (p_workspace_id, p_hub_id, p_registry_id)) then
    raise exception 'Registry not found' using errcode = 'CP404';
  end if;
  v_out := public.ingest_story_source(p_workspace_id, p_hub_id, p_story_id, p_event_key, p_identity_version, p_identity_resolved, p_follows_story_id, p_source_url, p_title, p_summary, p_rss_image_url, p_facts);
  select s.registry_id into v_pinned from public.cv_source_registries s where (s.story_id, s.revision) = ((v_out ->> 'story_id')::uuid, (v_out ->> 'revision')::integer);
  if found then
    if v_pinned <> p_registry_id then raise exception 'idempotency_conflict' using errcode = 'CP602'; end if;
  else
    -- a revision finalized by a path without a registry pin is never pinned late (the selection's inputs must not drift)
    if (v_out ->> 'new_facts')::integer = 0 and exists (select 1 from public.cv_ingestions i where (i.story_id, i.revision) = ((v_out ->> 'story_id')::uuid, (v_out ->> 'revision')::integer)
         and exists (select 1 from public.cv_selection_sources ss where (ss.story_id, ss.source_revision) = (i.story_id, i.revision))) then
      raise exception 'idempotency_conflict' using errcode = 'CP602';
    end if;
    insert into public.cv_source_registries (workspace_id, hub_id, story_id, revision, registry_id)
    values (p_workspace_id, p_hub_id, (v_out ->> 'story_id')::uuid, (v_out ->> 'revision')::integer, p_registry_id);
  end if;
  return v_out || jsonb_build_object('registry_id', p_registry_id);
end $$;
drop function contentpilot_private.cv_claim_in_registry(jsonb, jsonb, jsonb);
commit;
