-- CP06 step 2c: create_variant_selection (design §3.1, §4.8, §5.6). Additive: one private helper + one RPC, no new table.
-- Class N (new work, refused while the HUB switch is Off). Caller must be a HUB manager; the client supplies only ids + a request key: channels
-- are re-read, eligibility, CP05 snapshots, pinned source revisions, pinned evidence-backed facts, conflict flags and snapshot_hash are all derived
-- in the DB. No fact/source write happens here (no manager fact write), no service-role.
-- Lock order (design §5.6): (0) hub switch row FOR SHARE -> (1) cv_story:<story> advisory -> (2) content_profile_snapshots:<channel> advisory in
-- ASCENDING channel_id (the same key the CP05 snapshot RPC and assign_channel_brand use). Never content_profiles:<hub> and no profile row locks.
-- Contract (checkpoint 3): EVERY distinct requested channel gets a cv_selection_channels row and, when not draftable, a durable 'skipped' outcome.
-- A channel whose CP05 profile cannot be resolved has snapshot_id NULL (constrained: only with eligibility code 'profile_unresolvable') and outcome
-- skipped/profile_unresolvable; it can never reach generation. Duplicate channel ids in the request are REJECTED (22023), matching the TS
-- DuplicateChannelError; there is no dedup. Count is structurally bounded to 1..500 (largest designed D-8 selection_cap); the configured D-8
-- selection_cap is enforced by create_generation_batches (absent config => generation refused); selection itself is dry metadata.
-- Policy: the caller-supplied CP05 policy pair must be registered AND be the newest registered one (no downgrade of mandatory rules).
-- Known limits (tracked, not hidden): (a) language (vi-only, §4.4): the effective language is resolved in TS (profile.ts) from CP05 layers, not stored in SQL, so selection derives no language code; the engine passes it per channel to create_generation_batches, which records skipped/language_unsupported for anything but 'vi' (engine-asserted input, D-13). (b) Eligibility is a draft/cost gate read under the channel snapshot lock; credential/enable changes do NOT take that lock, so state can
-- drift after selection; the version is pinned in the hash and CP08 rechecks before any send. It is NOT send authority.
-- Conflict authority = TS pinSelection: slot (predicate, subject, object, time); a fact conflicts when another pinned fact in its slot has a different
-- claim_sha256 (value/unit/stage/polarity/modality/attribution all live in that hash).
-- Rollback: supabase/rollback/20261211100000_cp06_variant_selection_down.sql
begin;

-- Unresolvable profile = durable row without a snapshot (never generated). The FK is MATCH SIMPLE, so NULL skips it; the check ties NULL to the code.
alter table public.cv_selection_channels alter column snapshot_id drop not null;
alter table public.cv_selection_channels add constraint cv_selection_channels_snapshot_null_check
  check (snapshot_id is not null or (eligibility -> 'codes') ? 'profile_unresolvable');

-- Pinned facts of a story for a set of pinned source revisions: a fact needs >= 1 evidence span in a pinned revision. Slot/conflict = TS pinSelection.
create function contentpilot_private.cv_pinned_facts(p_story_id uuid, p_revs integer[])
returns table (fact_id text, claim_sha256 text, conflict boolean)
language sql stable security definer set search_path = '' as $$
  with pinned as (
    select f.* from public.cv_facts f
     where f.story_id = p_story_id
       and exists (select 1 from public.cv_fact_evidence e where e.story_id = f.story_id and e.fact_id = f.fact_id and e.source_revision = any (p_revs))
  )
  select p.fact_id, p.claim_sha256,
         exists (select 1 from pinned g where g.fact_id <> p.fact_id and g.predicate = p.predicate and g.subject = p.subject
                   and g.object is not distinct from p.object and (g.claim -> 'time') is not distinct from (p.claim -> 'time')
                   and g.claim_sha256 <> p.claim_sha256)
    from pinned p order by p.fact_id
$$;
revoke all on function contentpilot_private.cv_pinned_facts(uuid, integer[]) from public, anon, authenticated, service_role;

create function public.create_variant_selection(p_workspace_id uuid, p_hub_id uuid, p_story_id uuid, p_channel_ids uuid[],
  p_policy_version text, p_policy_hash text, p_qc_code_version text, p_request_key text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_story public.cv_stories; v_ch public.social_channels; v_cid uuid; v_snap uuid; v_codes text[]; v_revs integer[];
  v_src text; v_facts text; v_chtext text := ''; v_chans jsonb := '[]'::jsonb; v_hash text; v_existing public.cv_selections; v_sel uuid; r jsonb;
begin
  -- Authorisation first (no existence oracle for outsiders), then input shape, then the Off switch.
  perform contentpilot_private.assert_hub_access(p_workspace_id, p_hub_id, 'manager');
  if p_request_key is null or p_request_key !~ '^[A-Za-z0-9_-]{8,64}$' or p_channel_ids is null or cardinality(p_channel_ids) not between 1 and 500
     or exists (select 1 from unnest(p_channel_ids) c where c is null)
     or (select count(distinct c) from unnest(p_channel_ids) c) <> cardinality(p_channel_ids)
     or p_qc_code_version is null or char_length(p_qc_code_version) not between 1 and 64 then
    raise exception 'Invalid selection request' using errcode = '22023';
  end if;
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  if (select (v.policy_version, v.policy_hash) from public.content_policy_versions v order by v.registered_at desc, v.policy_version desc limit 1)
     is distinct from (p_policy_version, p_policy_hash) then
    raise exception 'Unknown or superseded policy version' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('cv_story:' || p_story_id, 0));
  select * into v_story from public.cv_stories s where (s.workspace_id, s.hub_id, s.id) = (p_workspace_id, p_hub_id, p_story_id);
  if not found then raise exception 'Story not found' using errcode = 'CP404'; end if;
  if not v_story.identity_resolved then raise exception 'story_unresolved' using errcode = 'CP605'; end if;

  -- (2) channels in ascending id: lock, read eligibility under the lock, create/reuse the CP05 snapshot (mandatory policy precedence is CP05's resolver).
  for v_cid in select distinct c from unnest(p_channel_ids) c order by c loop
    perform pg_advisory_xact_lock(hashtextextended('content_profile_snapshots:' || v_cid, 0));
    select * into v_ch from public.social_channels c where (c.workspace_id, c.hub_id, c.id) = (p_workspace_id, p_hub_id, v_cid);
    if not found then raise exception 'Channel not found' using errcode = 'CP404'; end if;
    v_codes := array[]::text[];
    if v_ch.status <> 'active' then v_codes := array_append(v_codes, 'channel_not_active'::text); end if;
    if not v_ch.enabled then v_codes := array_append(v_codes, 'channel_disabled'::text); end if;
    if v_ch.credential_status <> 'active' or not exists (select 1 from public.channel_credentials cc
         where cc.channel_id = v_cid and cc.version = v_ch.credential_version and cc.revoked_at is null) then
      v_codes := array_append(v_codes, 'credential_inactive'::text);
    end if;
    begin
      v_snap := public.create_content_profile_snapshot(p_workspace_id, p_hub_id, v_cid, p_policy_version, p_policy_hash);
    exception when sqlstate '22023' then
      v_snap := null; v_codes := array_append(v_codes, 'profile_unresolvable'::text);
    end;
    v_codes := (select coalesce(array_agg(x order by x), array[]::text[]) from unnest(v_codes) x);
    v_chans := v_chans || jsonb_build_object('channel_id', v_cid, 'platform', v_ch.platform, 'snapshot_id', v_snap, 'codes', to_jsonb(v_codes),
      'credential_version', v_ch.credential_version);
    v_chtext := v_chtext || v_cid || ':' || coalesce(v_snap::text, '-') || ':' || v_ch.credential_version || ':' || array_to_string(v_codes, '+') || ',';
  end loop;

  -- Pin the LATEST revision of every distinct source URL of the story, then the evidence-backed facts of exactly those revisions.
  select array_agg(x.revision order by x.revision), string_agg(x.revision || ':' || x.content_sha256, ',' order by x.revision) into v_revs, v_src
    from (select distinct on (r2.source_url) r2.revision, r2.content_sha256 from public.cv_source_revisions r2
           where r2.story_id = p_story_id order by r2.source_url, r2.revision desc) x;
  select string_agg(f.fact_id || ':' || f.claim_sha256 || ':' || f.conflict::text, ',' order by f.fact_id) into v_facts
    from contentpilot_private.cv_pinned_facts(p_story_id, v_revs) f;
  if v_revs is null or v_facts is null then raise exception 'facts_unresolved' using errcode = 'CP606'; end if;

  v_hash := contentpilot_private.sha256_hex('cv_selection_v1|story:' || p_story_id || '|idv:' || v_story.identity_version || '|src:' || v_src
    || '|facts:' || v_facts || '|ch:' || v_chtext || '|pol:' || p_policy_version || ':' || p_policy_hash || '|qc:' || p_qc_code_version);

  -- Exact retry vs conflict (§4.8): same key + same hash = the existing selection; same key + different hash = request_key_conflict.
  select * into v_existing from public.cv_selections s where (s.workspace_id, s.hub_id, s.story_id, s.request_key) = (p_workspace_id, p_hub_id, p_story_id, p_request_key);
  if found then
    if v_existing.snapshot_hash <> v_hash then raise exception 'request_key_conflict' using errcode = 'CP602'; end if;
    return v_existing.id;
  end if;

  insert into public.cv_selections (workspace_id, hub_id, story_id, request_key, snapshot_hash, requested_by, policy_version, policy_hash, qc_code_version)
  values (p_workspace_id, p_hub_id, p_story_id, p_request_key, v_hash, (select auth.uid()), p_policy_version, p_policy_hash, p_qc_code_version)
  returning id into v_sel;
  insert into public.cv_selection_sources (workspace_id, hub_id, selection_id, story_id, source_revision)
  select p_workspace_id, p_hub_id, v_sel, p_story_id, x from unnest(v_revs) x;
  insert into public.cv_selection_facts (workspace_id, hub_id, selection_id, story_id, fact_id, conflict)
  select p_workspace_id, p_hub_id, v_sel, p_story_id, f.fact_id, f.conflict from contentpilot_private.cv_pinned_facts(p_story_id, v_revs) f;
  for r in select * from jsonb_array_elements(v_chans) loop
    insert into public.cv_selection_channels (workspace_id, hub_id, selection_id, story_id, channel_id, platform, snapshot_id, eligibility)
    values (p_workspace_id, p_hub_id, v_sel, p_story_id, (r ->> 'channel_id')::uuid, r ->> 'platform', (r ->> 'snapshot_id')::uuid,
            jsonb_build_object('codes', r -> 'codes', 'credential_version', (r ->> 'credential_version')::integer));
    if jsonb_array_length(r -> 'codes') > 0 then
      insert into public.cv_channel_outcomes (workspace_id, hub_id, selection_id, channel_id, story_id, seq, outcome, reason_code)
      values (p_workspace_id, p_hub_id, v_sel, (r ->> 'channel_id')::uuid, p_story_id, 1, 'skipped',
              case when r -> 'codes' ? 'profile_unresolvable' then 'profile_unresolvable' else 'channel_ineligible' end);
    end if;
  end loop;
  insert into contentpilot_private.cv_audit_log (workspace_id, hub_id, actor_id, action, detail)
  values (p_workspace_id, p_hub_id, (select auth.uid()), 'create_variant_selection', jsonb_build_object('selection_id', v_sel, 'channels', jsonb_array_length(v_chans)));
  return v_sel;
end $$;

revoke all on function public.create_variant_selection(uuid, uuid, uuid, uuid[], text, text, text, text) from public, anon, authenticated, service_role;
grant execute on function public.create_variant_selection(uuid, uuid, uuid, uuid[], text, text, text, text) to authenticated;
commit;
