-- CP06: source-specific reuse-rights policy (Owner-published, versioned, immutable) pinned atomically with source ingestion, read by the engine for image acquisition.
--  A public RSS item is NOT permission: acquisition needs a pinned policy with reuse_authorized = true; hosts (and their subdomains) come ONLY from it, never from callers.
--  Missing pin => acquisition refuses before any fetch/persist; reuse_authorized = false => explicit denial. Also: get_generation_inputs refuses any selected revision without a registry pin.
-- Rollback: supabase/rollback/20261212120000_cp06_source_rights_down.sql
begin;

create table public.cv_source_rights_policies (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null,
  hub_id uuid not null,
  version text not null check (char_length(version) between 1 and 64),
  allowed_hosts text[] not null check (cardinality(allowed_hosts) between 1 and 20),
  reuse_authorized boolean not null,
  policy_sha256 text not null check (policy_sha256 ~ '^[0-9a-f]{64}$'),
  created_by uuid,
  created_at timestamptz not null default now(),
  unique (workspace_id, hub_id, version),
  unique (workspace_id, hub_id, id),
  constraint cv_source_rights_policies_hub_fkey foreign key (workspace_id, hub_id) references public.hubs (workspace_id, id) on delete restrict
);
create table public.cv_source_rights_pins (
  workspace_id uuid not null,
  hub_id uuid not null,
  story_id uuid not null,
  revision integer not null,
  policy_id uuid not null,
  created_at timestamptz not null default now(),
  primary key (story_id, revision),
  constraint cv_source_rights_pins_revision_fkey foreign key (workspace_id, hub_id, story_id, revision)
    references public.cv_source_revisions (workspace_id, hub_id, story_id, revision) on delete restrict,
  constraint cv_source_rights_pins_policy_fkey foreign key (workspace_id, hub_id, policy_id)
    references public.cv_source_rights_policies (workspace_id, hub_id, id) on delete restrict
);
create trigger cv_source_rights_policies_immutable before update or delete on public.cv_source_rights_policies for each row execute function contentpilot_private.refuse_change();
create trigger cv_source_rights_policies_no_truncate before truncate on public.cv_source_rights_policies for each statement execute function contentpilot_private.refuse_change();
create trigger cv_source_rights_pins_immutable before update or delete on public.cv_source_rights_pins for each row execute function contentpilot_private.refuse_change();
create trigger cv_source_rights_pins_no_truncate before truncate on public.cv_source_rights_pins for each statement execute function contentpilot_private.refuse_change();
alter table public.cv_source_rights_policies enable row level security;
alter table public.cv_source_rights_pins enable row level security;
revoke all on table public.cv_source_rights_policies, public.cv_source_rights_pins from public, anon, authenticated, service_role;
grant select on table public.cv_source_rights_policies, public.cv_source_rights_pins to authenticated;
create policy "HUB viewers read cv_source_rights_policies" on public.cv_source_rights_policies for select to authenticated using (public.has_hub_access(workspace_id, hub_id, 'viewer'));
create policy "HUB viewers read cv_source_rights_pins" on public.cv_source_rights_pins for select to authenticated using (public.has_hub_access(workspace_id, hub_id, 'viewer'));

create function public.publish_source_rights_policy(p_workspace_id uuid, p_hub_id uuid, p_version text, p_allowed_hosts text[], p_reuse_authorized boolean) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_sha text; v_cur public.cv_source_rights_policies; v_id uuid; v_hosts text[];
begin
  if not public.has_workspace_role(p_workspace_id, array['owner']::public.workspace_role[]) then
    raise exception 'Only the Owner can change this' using errcode = '42501';
  end if;
  if not exists (select 1 from public.hubs h where (h.workspace_id, h.id) = (p_workspace_id, p_hub_id)) then
    raise exception 'HUB not found' using errcode = 'CP404';
  end if;
  if p_version is null or char_length(p_version) not between 1 and 64 or p_reuse_authorized is null or p_allowed_hosts is null
     or cardinality(p_allowed_hosts) not between 1 and 20
     or exists (select 1 from unnest(p_allowed_hosts) h where h is null or h !~ '^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$' or char_length(h) > 253) then
    raise exception 'Invalid policy' using errcode = '22023';
  end if;
  select array_agg(distinct h order by h) into v_hosts from unnest(p_allowed_hosts) h; -- canonical: sorted, de-duplicated
  v_sha := contentpilot_private.sha256_hex('cv_rights_v1|' || p_reuse_authorized::text || '|' || array_to_string(v_hosts, ','));
  perform pg_advisory_xact_lock(hashtextextended('cv_rights:' || p_hub_id || ':' || p_version, 0));
  select * into v_cur from public.cv_source_rights_policies r where (r.workspace_id, r.hub_id, r.version) = (p_workspace_id, p_hub_id, p_version);
  if found then
    if v_cur.policy_sha256 <> v_sha then raise exception 'idempotency_conflict' using errcode = 'CP602'; end if;
    return v_cur.id;
  end if;
  insert into public.cv_source_rights_policies (workspace_id, hub_id, version, allowed_hosts, reuse_authorized, policy_sha256, created_by)
  values (p_workspace_id, p_hub_id, p_version, v_hosts, p_reuse_authorized, v_sha, (select auth.uid())) returning id into v_id;
  insert into contentpilot_private.cv_audit_log (workspace_id, hub_id, actor_id, action, detail)
  values (p_workspace_id, p_hub_id, (select auth.uid()), 'publish_source_rights_policy', jsonb_build_object('policy_id', v_id, 'version', p_version, 'sha256', v_sha));
  return v_id;
end $$;

-- Atomic: the existing registry-pinned ingestion + the rights pin in ONE transaction (a conflicting pin rolls the whole ingestion back).
create function public.ingest_story_source_rights(p_workspace_id uuid, p_hub_id uuid, p_story_id uuid, p_event_key text, p_identity_version text, p_identity_resolved boolean,
  p_follows_story_id uuid, p_source_url text, p_title text, p_summary text, p_rss_image_url text, p_facts jsonb, p_registry_id uuid, p_rights_policy_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_out jsonb; v_pinned uuid;
begin
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  if p_rights_policy_id is null or not exists (select 1 from public.cv_source_rights_policies r where (r.workspace_id, r.hub_id, r.id) = (p_workspace_id, p_hub_id, p_rights_policy_id)) then
    raise exception 'Policy not found' using errcode = 'CP404';
  end if;
  v_out := public.ingest_story_source(p_workspace_id, p_hub_id, p_story_id, p_event_key, p_identity_version, p_identity_resolved, p_follows_story_id, p_source_url, p_title, p_summary, p_rss_image_url, p_facts, p_registry_id);
  select p.policy_id into v_pinned from public.cv_source_rights_pins p where (p.story_id, p.revision) = ((v_out ->> 'story_id')::uuid, (v_out ->> 'revision')::integer);
  if found then
    if v_pinned <> p_rights_policy_id then raise exception 'idempotency_conflict' using errcode = 'CP602'; end if;
  else
    -- a revision already used by a selection is never pinned late (its image inputs must not drift)
    if exists (select 1 from public.cv_selection_sources ss where (ss.story_id, ss.source_revision) = ((v_out ->> 'story_id')::uuid, (v_out ->> 'revision')::integer)) then
      raise exception 'idempotency_conflict' using errcode = 'CP602';
    end if;
    insert into public.cv_source_rights_pins (workspace_id, hub_id, story_id, revision, policy_id)
    values (p_workspace_id, p_hub_id, (v_out ->> 'story_id')::uuid, (v_out ->> 'revision')::integer, p_rights_policy_id);
  end if;
  return v_out || jsonb_build_object('rights_policy_id', p_rights_policy_id);
end $$;

-- Engine read for the selection's LATEST pinned source revision (same revision as get_source_rss_image). pinned=false => no policy: acquisition must refuse.
create function public.get_source_rights(p_workspace_id uuid, p_hub_id uuid, p_selection_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare s public.cv_selections; v_rev integer; p public.cv_source_rights_policies;
begin
  select * into s from public.cv_selections x where (x.workspace_id, x.hub_id, x.id) = (p_workspace_id, p_hub_id, p_selection_id);
  if not found then raise exception 'Selection not found' using errcode = 'CP404'; end if;
  select ss.source_revision into v_rev from public.cv_selection_sources ss where ss.selection_id = s.id order by ss.source_revision desc limit 1;
  select r.* into p from public.cv_source_rights_pins pn join public.cv_source_rights_policies r on r.id = pn.policy_id where (pn.story_id, pn.revision) = (s.story_id, v_rev);
  if not found then return jsonb_build_object('revision', v_rev, 'pinned', false); end if;
  return jsonb_build_object('revision', v_rev, 'pinned', true, 'policy_id', p.id, 'version', p.version, 'reuse_authorized', p.reuse_authorized, 'allowed_hosts', to_jsonb(p.allowed_hosts));
end $$;

revoke all on function public.publish_source_rights_policy(uuid, uuid, text, text[], boolean), public.ingest_story_source_rights(uuid, uuid, uuid, text, text, boolean, uuid, text, text, text, text, jsonb, uuid, uuid),
  public.get_source_rights(uuid, uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function public.publish_source_rights_policy(uuid, uuid, text, text[], boolean) to authenticated;
grant execute on function public.ingest_story_source_rights(uuid, uuid, uuid, text, text, boolean, uuid, text, text, text, text, jsonb, uuid, uuid), public.get_source_rights(uuid, uuid, uuid) to contentpilot_cp06_engine;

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
  -- every selected source revision must carry a registry pin: a DISTINCT/IN read below would otherwise hide a missing one
  if exists (select 1 from public.cv_selection_sources s where s.selection_id = b.selection_id and not exists (select 1 from public.cv_source_registries sr where (sr.story_id, sr.revision) = (s.story_id, s.source_revision))) then
    raise exception 'registry_not_pinned' using errcode = 'CP620';
  end if;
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

revoke all on function public.get_generation_inputs(uuid, uuid, uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function public.get_generation_inputs(uuid, uuid, uuid, uuid) to contentpilot_cp06_engine;
commit;
