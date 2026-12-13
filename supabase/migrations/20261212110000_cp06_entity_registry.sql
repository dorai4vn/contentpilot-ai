-- CP06 D-13 (partial): versioned, immutable, Owner-published entity/outlet registry pinned per source revision (design §2.1/D-13). Additive.
--  * cv_entity_registries: (hub, version) -> entities [{id, kind, aliases}] + outlets, with a DB-computed sha256. Written ONLY by publish_entity_registry (Owner, authenticated);
--    the engine role can only READ one (get_entity_registry). Same version + same content = replay; same version + different content = CP602.
--  * ingest_story_source gains p_registry_id (13 args). The registry is pinned to the source revision in cv_source_registries (immutable, scoped composite FKs); a replay with
--    another registry, or a late pin on an already finalized revision, is CP602. The 12-arg ingest_story_source stays as an internal building block (engine EXECUTE revoked).
--  * get_generation_inputs also returns the DISTINCT registries pinned by the selection's source revisions; the TS result runner fails closed unless exactly one resolves.
-- Not claimed: deployment credential provisioning for the engine identity (activation gate D-13) and semantic truth of any claim. Rollback: supabase/rollback/20261212110000_cp06_entity_registry_down.sql
begin;

create table public.cv_entity_registries (
  workspace_id    uuid not null,
  hub_id          uuid not null,
  id              uuid not null default gen_random_uuid(),
  version         text not null check (char_length(version) between 1 and 64),
  entities        jsonb not null,
  outlets         jsonb not null,
  registry_sha256 text not null check (registry_sha256 ~ '^[0-9a-f]{64}$'),
  created_by      uuid,
  created_at      timestamptz not null default now(),
  primary key (id),
  unique (workspace_id, hub_id, id),
  unique (workspace_id, hub_id, version),
  constraint cv_entity_registries_hub_fkey foreign key (workspace_id, hub_id) references public.hubs (workspace_id, id) on delete restrict
);
create table public.cv_source_registries (
  workspace_id uuid not null,
  hub_id       uuid not null,
  story_id     uuid not null,
  revision     integer not null,
  registry_id  uuid not null,
  created_at   timestamptz not null default now(),
  primary key (story_id, revision),
  constraint cv_source_registries_revision_fkey foreign key (workspace_id, hub_id, story_id, revision)
    references public.cv_source_revisions (workspace_id, hub_id, story_id, revision) on delete restrict,
  constraint cv_source_registries_registry_fkey foreign key (workspace_id, hub_id, registry_id)
    references public.cv_entity_registries (workspace_id, hub_id, id) on delete restrict
);
create trigger cv_entity_registries_immutable before update or delete on public.cv_entity_registries for each row execute function contentpilot_private.refuse_change();
create trigger cv_entity_registries_no_truncate before truncate on public.cv_entity_registries for each statement execute function contentpilot_private.refuse_change();
create trigger cv_source_registries_immutable before update or delete on public.cv_source_registries for each row execute function contentpilot_private.refuse_change();
create trigger cv_source_registries_no_truncate before truncate on public.cv_source_registries for each statement execute function contentpilot_private.refuse_change();
alter table public.cv_entity_registries enable row level security;
alter table public.cv_source_registries enable row level security;
revoke all on table public.cv_entity_registries, public.cv_source_registries from public, anon, authenticated, service_role;
grant select on table public.cv_entity_registries, public.cv_source_registries to authenticated;
create policy "HUB viewers read cv_entity_registries" on public.cv_entity_registries for select to authenticated using (public.has_hub_access(workspace_id, hub_id, 'viewer'));
create policy "HUB viewers read cv_source_registries" on public.cv_source_registries for select to authenticated using (public.has_hub_access(workspace_id, hub_id, 'viewer'));

-- Closed shape: entities = [{id, kind, aliases}] (exact keys, unique ids, no alias shared by two entities = no ambiguous binding); outlets = [text].
create function contentpilot_private.cv_registry_valid(p_entities jsonb, p_outlets jsonb) returns boolean
language plpgsql immutable set search_path = '' as $$
declare e jsonb; a jsonb;
begin
  if jsonb_typeof(p_entities) is distinct from 'array' or jsonb_array_length(p_entities) not between 1 and 500
     or jsonb_typeof(p_outlets) is distinct from 'array' or jsonb_array_length(p_outlets) > 100 then return false; end if;
  for e in select * from jsonb_array_elements(p_entities) loop
    if jsonb_typeof(e) is distinct from 'object' or (select array_agg(k order by k) from jsonb_object_keys(e) k) is distinct from array['aliases', 'id', 'kind']
       or jsonb_typeof(e -> 'id') is distinct from 'string' or char_length(e ->> 'id') not between 1 and 200
       or (e ->> 'kind') is null or (e ->> 'kind') <> all (array['team', 'person', 'competition'])
       or jsonb_typeof(e -> 'aliases') is distinct from 'array' or jsonb_array_length(e -> 'aliases') not between 1 and 20 then return false; end if;
    for a in select * from jsonb_array_elements(e -> 'aliases') loop
      if jsonb_typeof(a) is distinct from 'string' or char_length(a #>> '{}') not between 1 and 200 then return false; end if;
    end loop;
  end loop;
  for a in select * from jsonb_array_elements(p_outlets) loop
    if jsonb_typeof(a) is distinct from 'string' or char_length(a #>> '{}') not between 1 and 200 then return false; end if;
  end loop;
  if (select count(distinct x ->> 'id') from jsonb_array_elements(p_entities) x) <> jsonb_array_length(p_entities) then return false; end if;
  -- an alias (case-insensitive) owned by two entities, or twice by one, cannot be bound to a role
  if exists (select 1 from (select lower(al) al, x ->> 'id' id from jsonb_array_elements(p_entities) x, jsonb_array_elements_text(x -> 'aliases') al) t
              group by al having count(*) > 1) then return false; end if;
  return true;
end $$;
revoke all on function contentpilot_private.cv_registry_valid(jsonb, jsonb) from public, anon, authenticated, service_role;

create function public.publish_entity_registry(p_workspace_id uuid, p_hub_id uuid, p_version text, p_entities jsonb, p_outlets jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_sha text; v_cur public.cv_entity_registries; v_id uuid;
begin
  if not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then
    raise exception 'Only the Owner can change this' using errcode = '42501';
  end if;
  if not exists (select 1 from public.hubs h where (h.workspace_id, h.id) = (p_workspace_id, p_hub_id)) then
    raise exception 'HUB not found' using errcode = 'CP404';
  end if;
  if p_version is null or char_length(p_version) not between 1 and 64 or not contentpilot_private.cv_registry_valid(p_entities, p_outlets) then
    raise exception 'Invalid registry' using errcode = '22023';
  end if;
  v_sha := contentpilot_private.sha256_hex('cv_registry_v1|' || p_entities::text || '|' || p_outlets::text);
  perform pg_advisory_xact_lock(hashtextextended('cv_registry:' || p_hub_id || ':' || p_version, 0));
  select * into v_cur from public.cv_entity_registries r where (r.workspace_id, r.hub_id, r.version) = (p_workspace_id, p_hub_id, p_version);
  if found then
    if v_cur.registry_sha256 <> v_sha then raise exception 'idempotency_conflict' using errcode = 'CP602'; end if;
    return v_cur.id;
  end if;
  insert into public.cv_entity_registries (workspace_id, hub_id, version, entities, outlets, registry_sha256, created_by)
  values (p_workspace_id, p_hub_id, p_version, p_entities, p_outlets, v_sha, (select auth.uid())) returning id into v_id;
  insert into contentpilot_private.cv_audit_log (workspace_id, hub_id, actor_id, action, detail)
  values (p_workspace_id, p_hub_id, (select auth.uid()), 'publish_entity_registry', jsonb_build_object('registry_id', v_id, 'version', p_version, 'sha256', v_sha));
  return v_id;
end $$;

create function public.get_entity_registry(p_workspace_id uuid, p_hub_id uuid, p_registry_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare r public.cv_entity_registries;
begin
  select * into r from public.cv_entity_registries x where (x.workspace_id, x.hub_id, x.id) = (p_workspace_id, p_hub_id, p_registry_id);
  if not found then raise exception 'Registry not found' using errcode = 'CP404'; end if;
  return jsonb_build_object('id', r.id, 'version', r.version, 'registry_sha256', r.registry_sha256, 'entities', r.entities, 'outlets', r.outlets);
end $$;

-- 13-arg entrypoint: pins the registry atomically with the (existing, atomic) ingestion.
create function public.ingest_story_source(p_workspace_id uuid, p_hub_id uuid, p_story_id uuid, p_event_key text, p_identity_version text, p_identity_resolved boolean,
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

create or replace function public.get_generation_inputs(p_workspace_id uuid, p_hub_id uuid, p_batch_id uuid, p_claim_token uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare b public.cv_generation_batches; st public.cv_batch_state; v_revs integer[];
begin
  if p_claim_token is null then raise exception 'Invalid claim' using errcode = '22023'; end if;
  select * into b from public.cv_generation_batches x where (x.workspace_id, x.hub_id, x.id) = (p_workspace_id, p_hub_id, p_batch_id);
  if not found then raise exception 'Batch not found' using errcode = 'CP404'; end if;
  select * into st from public.cv_batch_state s where s.batch_id = p_batch_id;
  if st.claim_token is distinct from p_claim_token then raise exception 'claim_mismatch' using errcode = 'CP616'; end if;
  -- a settled batch stays readable under the SAME claim token so an exact retry reaches record_generation_result's idempotent replay (no new model call);
  -- any other state (planned/reserved/failed/ambiguous) is refused
  if st.status <> 'sent' and not (st.status = 'settled' and exists (select 1 from public.cv_batch_results r where r.batch_id = p_batch_id)) then raise exception 'Batch is not awaiting a result' using errcode = 'CP615'; end if;
  select array_agg(s.source_revision order by s.source_revision) into v_revs from public.cv_selection_sources s where s.selection_id = b.selection_id;
  return jsonb_build_object(
    'batch_id', b.id, 'selection_id', b.selection_id, 'story_id', b.story_id, 'platform', b.platform,
    'qc_code_version', (select x.qc_code_version from public.cv_selections x where x.id = b.selection_id),
    'outputs', coalesce((select jsonb_agg(jsonb_build_object('output_id', c.output_id, 'channel_id', c.channel_id, 'snapshot_id', sc.snapshot_id) order by c.output_id)
        from public.cv_batch_channels c join public.cv_selection_channels sc on (sc.selection_id, sc.channel_id) = (c.selection_id, c.channel_id) where c.batch_id = b.id), '[]'::jsonb),
    'facts', coalesce((select jsonb_agg(jsonb_build_object('fact_id', f.fact_id, 'claim_sha256', f.claim_sha256, 'conflict', pf.conflict,
        'claim', f.claim || case when f.attributed_to is not null then jsonb_build_object('attributedTo', f.attributed_to) else '{}'::jsonb end) order by f.fact_id)
        from contentpilot_private.cv_pinned_facts(b.story_id, v_revs) pf join public.cv_selection_facts sf on (sf.selection_id, sf.fact_id) = (b.selection_id, pf.fact_id)
        join public.cv_facts f on (f.story_id, f.fact_id) = (b.story_id, pf.fact_id)), '[]'::jsonb),
    'registries', coalesce((select jsonb_agg(jsonb_build_object('id', g.id, 'version', g.version, 'registry_sha256', g.registry_sha256, 'entities', g.entities, 'outlets', g.outlets) order by g.id)
        from public.cv_entity_registries g where g.id in (select sr.registry_id from public.cv_source_registries sr join public.cv_selection_sources ss on (ss.story_id, ss.source_revision) = (sr.story_id, sr.revision) where ss.selection_id = b.selection_id)), '[]'::jsonb),
    'profiles', coalesce((select jsonb_agg(jsonb_build_object('snapshot_id', ps.id, 'platform', ps.platform, 'layers', (
          select coalesce(jsonb_agg(jsonb_build_object('scope', l.scope, 'profile_id', l.pid, 'revision', l.rev, 'rules_hash', r.rules_hash, 'rules', r.rules) order by l.ord), '[]'::jsonb)
            from (values (1, 'hub', ps.hub_profile_id, ps.hub_revision), (2, 'platform', ps.platform_profile_id, ps.platform_revision),
                         (3, 'brand', ps.brand_profile_id, ps.brand_revision), (4, 'channel', ps.channel_profile_id, ps.channel_revision)) l(ord, scope, pid, rev)
            join public.content_profile_revisions r on (r.workspace_id, r.hub_id, r.profile_id, r.revision) = (ps.workspace_id, ps.hub_id, l.pid, l.rev)
           where l.pid is not null)) order by ps.id)
        from public.content_profile_snapshots ps
        where ps.id in (select sc.snapshot_id from public.cv_batch_channels c join public.cv_selection_channels sc on (sc.selection_id, sc.channel_id) = (c.selection_id, c.channel_id) where c.batch_id = b.id)), '[]'::jsonb));
end $$;

revoke all on function public.publish_entity_registry(uuid, uuid, text, jsonb, jsonb), public.get_entity_registry(uuid, uuid, uuid),
  public.ingest_story_source(uuid, uuid, uuid, text, text, boolean, uuid, text, text, text, text, jsonb, uuid) from public, anon, authenticated, service_role;
grant execute on function public.publish_entity_registry(uuid, uuid, text, jsonb, jsonb) to authenticated;
grant execute on function public.get_entity_registry(uuid, uuid, uuid), public.ingest_story_source(uuid, uuid, uuid, text, text, boolean, uuid, text, text, text, text, jsonb, uuid) to contentpilot_cp06_engine;
-- the 12-arg writer is now an internal building block (reached through the 13-arg SECURITY DEFINER wrapper only)
revoke execute on function public.ingest_story_source(uuid, uuid, uuid, text, text, boolean, uuid, text, text, text, text, jsonb) from contentpilot_cp06_engine;
commit;
