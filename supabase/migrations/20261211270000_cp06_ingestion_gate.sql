-- CP06: close the trusted-ingestion bypass (design §2.1/§2.2/§9). Additive; applied migrations are untouched.
--  1. The engine role loses EXECUTE on create_canonical_story / append_source_revision / add_story_facts / pin_source_rss_image. They stay as internal
--     building blocks (SECURITY DEFINER, so ingest_story_source still reaches them as the owner). ingest_story_source is the ONLY engine entrypoint
--     that writes source revisions, facts, evidence and the RSS pin.
--  2. cv_ingestions: one immutable row per FINALIZED source revision, written last by ingest_story_source with a payload hash over the recomputed source
--     hash + RSS pin + every (fact id, claim hash, evidence span). Same payload = exact replay (no writes); changed facts/evidence/pin = CP602.
--     A revision that already has evidence or a pin but no ingestion row (legacy path) is never finalized by guessing: CP602.
--  3. cv_selections BEFORE INSERT refuses (CP607) a story whose latest revision of any source URL is not finalized. Once finalized, no engine path can
--     add facts/evidence/pin to that revision, so the selection's fact/evidence identity cannot drift.
--  4. cv_claim_valid: closed per-predicate shape (required fields, value format, unit/stage/modality/polarity enums, length bounds) checked BEFORE any write.
--     Source URL / event key / identity version / RSS URL shape are also checked here, not only in TS.
-- Not claimed: the span hash and the closed claim shape prove nothing about semantic truth. D-13 (trusted runner role), entity/outlet registry and source
-- rights policy stay pending. Rollback: supabase/rollback/20261211270000_cp06_ingestion_gate_down.sql
begin;

create table public.cv_ingestions (
  workspace_id   uuid not null,
  hub_id         uuid not null,
  story_id       uuid not null,
  revision       integer not null,
  payload_sha256 text not null check (payload_sha256 ~ '^[0-9a-f]{64}$'),
  created_at     timestamptz not null default now(),
  primary key (story_id, revision),
  constraint cv_ingestions_revision_fkey foreign key (workspace_id, hub_id, story_id, revision)
    references public.cv_source_revisions (workspace_id, hub_id, story_id, revision) on delete restrict
);
create trigger cv_ingestions_immutable before update or delete on public.cv_ingestions for each row execute function contentpilot_private.refuse_change();
create trigger cv_ingestions_no_truncate before truncate on public.cv_ingestions for each statement execute function contentpilot_private.refuse_change();
alter table public.cv_ingestions enable row level security;
revoke all on table public.cv_ingestions from public, anon, authenticated, service_role;
grant select on table public.cv_ingestions to authenticated;
create policy "HUB viewers read cv_ingestions" on public.cv_ingestions for select to authenticated using (public.has_hub_access(workspace_id, hub_id, 'viewer'));

create function contentpilot_private.cv_selection_requires_finalized() returns trigger language plpgsql set search_path = '' as $$
begin
  if exists (select 1 from (select distinct on (r.source_url) r.revision from public.cv_source_revisions r where r.story_id = new.story_id
                             order by r.source_url, r.revision desc) x
              where not exists (select 1 from public.cv_ingestions i where i.story_id = new.story_id and i.revision = x.revision)) then
    raise exception 'source_unfinalized' using errcode = 'CP607';
  end if;
  return new;
end $$;
create trigger cv_selections_finalized before insert on public.cv_selections for each row execute function contentpilot_private.cv_selection_requires_finalized();

-- Closed claim shape per predicate (the key set itself is enforced by cv_claim_sha256 returning NULL for unknown keys / non-scalar values).
create function contentpilot_private.cv_claim_valid(c jsonb) returns boolean
language plpgsql immutable set search_path = '' as $$
declare p text; v text; u text;
begin
  if jsonb_typeof(c) is distinct from 'object' then return false; end if;
  p := c ->> 'predicate'; v := c ->> 'value'; u := c ->> 'unit';
  if p is null or p <> all (array['match_result','transfer_fee','transfer_status','contract_length','injury_duration','availability','appointment','quote'])
     or coalesce(c ->> 'polarity', '') <> all (array['affirmed','negated']) or coalesce(c ->> 'modality', '') <> all (array['stated','reported','rumour','hedged'])
     or char_length(coalesce(c ->> 'subject', '')) not between 1 and 200
     or (c ? 'unit' and u <> all (array['goals','eur','usd','gbp','vnd','days','weeks','months','years','minutes']))
     or (c ? 'stage' and (c ->> 'stage') <> all (array['interest','talks','agreed','medical','completed','denied']))
     or (c ? 'directed' and (p <> 'match_result' or jsonb_typeof(c -> 'directed') <> 'boolean'))
     or exists (select 1 from unnest(array['object','attributedTo','speaker','time','value','unit','stage']) k where c ? k and char_length(c ->> k) not between 1 and 200)
     or (c ? 'text' and char_length(c ->> 'text') not between 1 and 1000)
     or (p <> 'quote' and (c ? 'speaker' or c ? 'text')) then
    return false;
  end if;
  return case p
    when 'match_result' then coalesce(v ~ '^[0-9]{1,2}-[0-9]{1,2}$', false) and u = 'goals' and (c ->> 'object') is not null
    when 'transfer_fee' then coalesce(v ~ '^[0-9]+(\.[0-9]+)?$', false) and u in ('eur','usd','gbp','vnd')
    when 'transfer_status' then (c ->> 'stage') is not null
    when 'contract_length' then coalesce(v ~ '^[0-9]+(\.[0-9]+)?$', false) and u in ('days','weeks','months','years')
    when 'injury_duration' then coalesce(v ~ '^[0-9]+(\.[0-9]+)?$', false) and u in ('days','weeks','months','years')
    when 'appointment' then (c ->> 'object') is not null
    when 'quote' then (c ->> 'speaker') is not null and (c ->> 'text') is not null
    else true -- availability
  end;
end $$;
revoke all on function contentpilot_private.cv_claim_valid(jsonb), contentpilot_private.cv_selection_requires_finalized() from public, anon, authenticated, service_role;

create or replace function public.ingest_story_source(p_workspace_id uuid, p_hub_id uuid, p_story_id uuid, p_event_key text, p_identity_version text, p_identity_resolved boolean,
  p_follows_story_id uuid, p_source_url text, p_title text, p_summary text, p_rss_image_url text, p_facts jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_hash text; v_story uuid; v_rev integer; f jsonb; e jsonb; v_sha text; v_id text; v_ev jsonb; v_out jsonb := '[]'::jsonb; v_n integer;
  v_parts text[] := array[]::text[]; v_evs text[]; v_payload text; v_prev text; v_ids jsonb;
begin
  perform contentpilot_private.cp06_assert_enabled(p_workspace_id, p_hub_id);
  if jsonb_typeof(p_facts) is distinct from 'array' or jsonb_array_length(p_facts) > 40 or p_title is null or p_summary is null
     or p_source_url is null or p_source_url !~ '^https://[^/@[:space:]]+(/[^[:space:]]*)?$' or char_length(p_source_url) > 2048
     or (p_story_id is null and (p_event_key is null or char_length(p_event_key) not between 1 and 200 or p_identity_version is distinct from 'event-v4'))
     or (p_rss_image_url is not null and (p_rss_image_url !~ '^https://[^/@[:space:]]+(/[^[:space:]]*)?$' or char_length(p_rss_image_url) > 2048)) then
    raise exception 'Invalid facts' using errcode = '22023';
  end if;
  v_hash := contentpilot_private.cv_source_sha256(p_title, p_summary);
  if p_story_id is null then
    v_story := public.create_canonical_story(p_workspace_id, p_hub_id, p_event_key, p_identity_version, p_identity_resolved, p_follows_story_id, p_source_url, p_title, p_summary, v_hash);
    v_rev := 1;
  else
    v_story := p_story_id;
    v_rev := public.append_source_revision(p_workspace_id, p_hub_id, p_story_id, p_source_url, p_title, p_summary, v_hash);
  end if;
  for f in select * from jsonb_array_elements(p_facts) loop
    v_sha := contentpilot_private.cv_claim_sha256(f -> 'claim');
    if v_sha is null or not contentpilot_private.cv_claim_valid(f -> 'claim') or jsonb_typeof(f -> 'evidence') is distinct from 'array'
       or jsonb_array_length(f -> 'evidence') not between 1 and 8 then
      raise exception 'Invalid facts' using errcode = '22023';
    end if;
    v_id := 'f_' || left(encode(sha256(convert_to(v_story::text || '|' || v_sha, 'UTF8')), 'hex'), 16);
    v_ev := '[]'::jsonb; v_evs := array[]::text[];
    for e in select * from jsonb_array_elements(f -> 'evidence') loop
      if jsonb_typeof(e) is distinct from 'object' or (e ->> 'field') not in ('title', 'summary') or (e ->> 'start') !~ '^[0-9]{1,6}$' or (e ->> 'end') !~ '^[0-9]{1,6}$'
         or (e ->> 'span_sha256') !~ '^[0-9a-f]{64}$' or (e ->> 'end')::integer <= (e ->> 'start')::integer then
        raise exception 'Invalid facts' using errcode = '22023';
      end if;
      v_ev := v_ev || jsonb_build_object('source_revision', v_rev, 'field', e ->> 'field', 'start', (e ->> 'start')::integer, 'end', (e ->> 'end')::integer, 'span_sha256', e ->> 'span_sha256');
      v_evs := v_evs || ((e ->> 'field') || ':' || (e ->> 'start')::integer || ':' || (e ->> 'end')::integer || ':' || (e ->> 'span_sha256'));
    end loop;
    v_parts := v_parts || (v_id || ':' || v_sha || ':' || (select string_agg(x, ',' order by x) from unnest(v_evs) x));
    v_out := v_out || jsonb_build_object('claim', f -> 'claim', 'fact_id', v_id, 'claim_sha256', v_sha, 'evidence', v_ev);
  end loop;
  v_payload := contentpilot_private.sha256_hex('cv_ingest_v1|' || v_story || '|' || v_rev || '|' || v_hash || '|rss:' || coalesce(p_rss_image_url, '-') || '|'
    || coalesce((select string_agg(x, ';' order by x) from unnest(v_parts) x), ''));
  v_ids := (select coalesce(jsonb_agg(x ->> 'fact_id'), '[]'::jsonb) from jsonb_array_elements(v_out) x);

  select i.payload_sha256 into v_prev from public.cv_ingestions i where (i.story_id, i.revision) = (v_story, v_rev);
  if found then -- finalized: exact replay writes nothing; anything else (changed facts/evidence/RSS pin) is a conflict
    if v_prev <> v_payload then raise exception 'idempotency_conflict' using errcode = 'CP602'; end if;
    return jsonb_build_object('story_id', v_story, 'revision', v_rev, 'source_sha256', v_hash, 'new_facts', 0, 'fact_ids', v_ids);
  end if;
  if exists (select 1 from public.cv_fact_evidence ev where (ev.story_id, ev.source_revision) = (v_story, v_rev))
     or exists (select 1 from public.cv_source_images si where (si.story_id, si.revision) = (v_story, v_rev)) then
    raise exception 'idempotency_conflict' using errcode = 'CP602'; -- half-written revision from a non-atomic path: never finalized by guessing
  end if;
  perform public.pin_source_rss_image(p_workspace_id, p_hub_id, v_story, v_rev, p_rss_image_url);
  v_n := public.add_story_facts(p_workspace_id, p_hub_id, v_story, v_out);
  insert into public.cv_ingestions (workspace_id, hub_id, story_id, revision, payload_sha256) values (p_workspace_id, p_hub_id, v_story, v_rev, v_payload);
  return jsonb_build_object('story_id', v_story, 'revision', v_rev, 'source_sha256', v_hash, 'new_facts', v_n, 'fact_ids', v_ids);
end $$;

revoke execute on function public.create_canonical_story(uuid, uuid, text, text, boolean, uuid, text, text, text, text),
  public.append_source_revision(uuid, uuid, uuid, text, text, text, text), public.add_story_facts(uuid, uuid, uuid, jsonb),
  public.pin_source_rss_image(uuid, uuid, uuid, integer, text) from contentpilot_cp06_engine;
commit;
