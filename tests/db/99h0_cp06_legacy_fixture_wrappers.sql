\set ON_ERROR_STOP on
-- CP06 TEST-ONLY privileged setup. Production gives the engine role NO execute on create_canonical_story / append_source_revision / add_story_facts /
-- pin_source_rss_image (migration 20261211270000): only ingest_story_source writes source data. Fixtures that need hand-built stories/facts call these
-- SECURITY DEFINER wrappers (created here by the superuser, never by a migration, engine-only). create/append also insert a cv_ingestions row with a
-- fixed fixture payload hash so the selection finalization gate (CP607) treats the hand-built revision as finalized. The real gate is tested in 99o.
create schema if not exists cp06_test;
revoke all on schema cp06_test from public;
grant usage on schema cp06_test to contentpilot_cp06_engine;

create function cp06_test.create_canonical_story(uuid, uuid, text, text, boolean, uuid, text, text, text, text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare s uuid;
begin
  s := public.create_canonical_story($1, $2, $3, $4, $5, $6, $7, $8, $9, $10);
  insert into public.cv_ingestions (workspace_id, hub_id, story_id, revision, payload_sha256)
  values ($1, $2, s, 1, encode(sha256('cp06_test_fixture'::bytea), 'hex')) on conflict do nothing;
  return s;
end $$;
create function cp06_test.append_source_revision(uuid, uuid, uuid, text, text, text, text) returns integer
language plpgsql security definer set search_path = '' as $$
declare r integer;
begin
  r := public.append_source_revision($1, $2, $3, $4, $5, $6, $7);
  insert into public.cv_ingestions (workspace_id, hub_id, story_id, revision, payload_sha256)
  values ($1, $2, $3, r, encode(sha256('cp06_test_fixture'::bytea), 'hex')) on conflict do nothing;
  return r;
end $$;
create function cp06_test.add_story_facts(uuid, uuid, uuid, jsonb) returns integer
language sql security definer set search_path = '' as $$ select public.add_story_facts($1, $2, $3, $4) $$;
create function cp06_test.pin_source_rss_image(uuid, uuid, uuid, integer, text) returns void
language sql security definer set search_path = '' as $$ select public.pin_source_rss_image($1, $2, $3, $4, $5) $$;
revoke all on function cp06_test.create_canonical_story(uuid, uuid, text, text, boolean, uuid, text, text, text, text), cp06_test.append_source_revision(uuid, uuid, uuid, text, text, text, text),
  cp06_test.add_story_facts(uuid, uuid, uuid, jsonb), cp06_test.pin_source_rss_image(uuid, uuid, uuid, integer, text) from public;
grant execute on function cp06_test.create_canonical_story(uuid, uuid, text, text, boolean, uuid, text, text, text, text), cp06_test.append_source_revision(uuid, uuid, uuid, text, text, text, text),
  cp06_test.add_story_facts(uuid, uuid, uuid, jsonb), cp06_test.pin_source_rss_image(uuid, uuid, uuid, integer, text) to contentpilot_cp06_engine;
-- Pins a fixture entity registry (fixed fixture content, DB-computed-style hash) to a hand-built source revision. Production pins ONLY through the 13-arg
-- ingest_story_source; get_generation_inputs refuses any selected revision without a pin (registry_not_pinned), so fixtures that read inputs must call this
-- BEFORE create_variant_selection. p_version lets a test pin DIFFERENT registries; p_skip tests use "do not call".
create function cp06_test.pin_registry(uuid, uuid, uuid, integer, text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare r uuid; e jsonb := '[{"id":"t_fx","kind":"team","aliases":["Fixture FC"]}]'; o jsonb := '[]';
begin
  insert into public.cv_entity_registries (workspace_id, hub_id, version, entities, outlets, registry_sha256)
  values ($1, $2, $5, e, o, encode(sha256(convert_to('cv_registry_v1|' || e::text || '|' || o::text, 'UTF8')), 'hex')) on conflict (workspace_id, hub_id, version) do nothing;
  select id into r from public.cv_entity_registries where (workspace_id, hub_id, version) = ($1, $2, $5);
  insert into public.cv_source_registries (workspace_id, hub_id, story_id, revision, registry_id) values ($1, $2, $3, $4, r);
  return r;
end $$;
revoke all on function cp06_test.pin_registry(uuid, uuid, uuid, integer, text) from public;
grant execute on function cp06_test.pin_registry(uuid, uuid, uuid, integer, text) to contentpilot_cp06_engine;
-- Pins a fixture source-rights policy (hosts: example.test + subdomains, reuse authorized) to a hand-built source revision. Production pins ONLY through
-- ingest_story_source_rights; record_story_image / bind_variant_asset refuse (CP621) without an authorizing pin, so fixtures that persist or bind images call this
-- once per hand-built story revision. p_authorized=false pins a DENYING policy ('fx-rights-deny'); p_host replaces the host list for host-denial tests.
create function cp06_test.pin_rights(uuid, uuid, uuid, integer, boolean default true, text default 'img.example.test') returns uuid
language plpgsql security definer set search_path = '' as $$
declare r uuid; v text := case when $5 then 'fx-rights-' || $6 else 'fx-rights-deny-' || $6 end;
begin
  insert into public.cv_source_rights_policies (workspace_id, hub_id, version, allowed_hosts, reuse_authorized, policy_sha256)
  values ($1, $2, v, array[$6], $5, encode(sha256(convert_to('cp06_test_rights|' || v, 'UTF8')), 'hex')) on conflict (workspace_id, hub_id, version) do nothing;
  select id into r from public.cv_source_rights_policies where (workspace_id, hub_id, version) = ($1, $2, v);
  insert into public.cv_source_rights_pins (workspace_id, hub_id, story_id, revision, policy_id) values ($1, $2, $3, $4, r);
  return r;
end $$;
revoke all on function cp06_test.pin_rights(uuid, uuid, uuid, integer, boolean, text) from public;
grant execute on function cp06_test.pin_rights(uuid, uuid, uuid, integer, boolean, text) to contentpilot_cp06_engine;
