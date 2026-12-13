-- CP06 D-13 (cont.): claim membership in the pinned trusted registry. Additive; replaces only the 13-arg ingest_story_source body (same signature/grants).
--  * subject/object/speaker must be registry entity ids (never scalars: value/unit/time/text are not entities); attributedTo must be a registry outlet.
--  * match_result: subject and object are distinct teams. transfer_fee/transfer_status: subject is a person, object (if any) a team. quote: speaker is a person.
--  * Anything unknown/malformed/ambiguous fails closed (CP622) BEFORE any write. Not claimed: semantic truth of a claim. Rollback: supabase/rollback/20261212150000_cp06_registry_claim_membership_down.sql
begin;

create function contentpilot_private.cv_claim_in_registry(c jsonb, p_entities jsonb, p_outlets jsonb) returns boolean
language plpgsql immutable set search_path = '' as $$
declare p text; sk text; ok text; pk text;
begin
  if jsonb_typeof(c) is distinct from 'object' or jsonb_typeof(p_entities) is distinct from 'array' or jsonb_typeof(p_outlets) is distinct from 'array' then return false; end if;
  p := c ->> 'predicate';
  if jsonb_typeof(c -> 'subject') is distinct from 'string' then return false; end if;
  select x ->> 'kind' into sk from jsonb_array_elements(p_entities) x where x ->> 'id' = c ->> 'subject';
  if sk is null then return false; end if;
  if c ? 'object' then
    if jsonb_typeof(c -> 'object') is distinct from 'string' then return false; end if;
    select x ->> 'kind' into ok from jsonb_array_elements(p_entities) x where x ->> 'id' = c ->> 'object';
    if ok is null then return false; end if;
  end if;
  if c ? 'speaker' then
    if jsonb_typeof(c -> 'speaker') is distinct from 'string' then return false; end if;
    select x ->> 'kind' into pk from jsonb_array_elements(p_entities) x where x ->> 'id' = c ->> 'speaker';
    if pk is distinct from 'person' then return false; end if;
  end if;
  if c ? 'attributedTo' and (jsonb_typeof(c -> 'attributedTo') is distinct from 'string'
     or not exists (select 1 from jsonb_array_elements_text(p_outlets) o where o = c ->> 'attributedTo')) then return false; end if;
  return coalesce(case p
    when 'match_result' then sk = 'team' and ok = 'team' and c ->> 'subject' <> c ->> 'object'
    when 'transfer_fee' then sk = 'person' and (not c ? 'object' or ok = 'team')
    when 'transfer_status' then sk = 'person' and (not c ? 'object' or ok = 'team')
    else true
  end, false);
end $$;
revoke all on function contentpilot_private.cv_claim_in_registry(jsonb, jsonb, jsonb) from public, anon, authenticated, service_role;

create or replace function public.ingest_story_source(p_workspace_id uuid, p_hub_id uuid, p_story_id uuid, p_event_key text, p_identity_version text, p_identity_resolved boolean,
  p_follows_story_id uuid, p_source_url text, p_title text, p_summary text, p_rss_image_url text, p_facts jsonb, p_registry_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_out jsonb; v_pinned uuid; v_was_final boolean; v_ent jsonb; v_outl jsonb; f jsonb;
begin
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  if p_registry_id is null or not exists (select 1 from public.cv_entity_registries r where (r.workspace_id, r.hub_id, r.id) = (p_workspace_id, p_hub_id, p_registry_id)) then
    raise exception 'Registry not found' using errcode = 'CP404';
  end if;
  -- claim membership against the pinned registry BEFORE any write (caller cannot bypass: the 12-arg writer is not executable by the engine)
  select r.entities, r.outlets into v_ent, v_outl from public.cv_entity_registries r where (r.workspace_id, r.hub_id, r.id) = (p_workspace_id, p_hub_id, p_registry_id);
  if jsonb_typeof(p_facts) = 'array' then
    for f in select * from jsonb_array_elements(p_facts) loop
      -- malformed claims keep the inner 22023 rejection; only well-formed ones are checked for membership
      if contentpilot_private.cv_claim_valid(f -> 'claim') and not contentpilot_private.cv_claim_in_registry(f -> 'claim', v_ent, v_outl) then
        raise exception 'claim_not_in_registry' using errcode = 'CP622';
      end if;
    end loop;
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
commit;
