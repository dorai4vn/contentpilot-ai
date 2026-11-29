-- FN11-B2a: bind image evidence to the QC-validated bytes and the ACTIVE policy; harden retention and logging progress.
-- Additive + transactional. ROLLBACK: restore rss_image_ok / log_image_skip / attest_sports_image from 20261128210000
-- (drop attest_sports_image(uuid,uuid,integer,text,bytea), verify_sports_image, image_policy_ok, prune_image_skips).
-- No backfill: evidence recorded under any other policy string is simply not accepted (stale), legacy rows stay blocked.
begin;

-- The ONLY policy version evidence is valid for. Bumping the app's IMAGE_POLICY_VERSION requires a new migration that
-- replaces this function; evidence from the previous policy then stops authorising sends (re-attestation required).
create function contentpilot_private.image_policy_ok(p_policy text)
returns boolean language sql immutable set search_path = '' as $$ select p_policy = 'fn11-a3e.1' $$;
revoke all on function contentpilot_private.image_policy_ok(text) from public, anon, authenticated, service_role;

create or replace function contentpilot_private.rss_image_ok(p_post_id uuid, p_version integer)
returns boolean language sql stable security definer set search_path = '' as $$
  select case
    when not exists (select 1 from public.sports_news_items i where i.post_id = p_post_id) then true
    else coalesce((select e.decision = 'accept'
                          and contentpilot_private.image_policy_ok(e.policy_version)
                          and e.workspace_id = (select i.workspace_id from public.sports_news_items i where i.post_id = p_post_id)
                          and e.image_sha256 = contentpilot_private.rss_image_hash(p_post_id, p_version)
                   from contentpilot_private.sports_image_evidence e
                   where (e.post_id, e.post_version) = (p_post_id, p_version)), false)
  end
$$;

-- Bounded retention: age (30 days) AND a per-workspace row cap, run on every claim and every log call.
create function contentpilot_private.prune_image_skips(p_workspace_id uuid) returns void
language sql security definer set search_path = '' as $$
  delete from contentpilot_private.sports_image_skips s where s.id in (
    select x.id from contentpilot_private.sports_image_skips x
    where x.workspace_id = p_workspace_id
      and (x.created_at < clock_timestamp() - interval '30 days'
        or x.id in (select y.id from contentpilot_private.sports_image_skips y where y.workspace_id = p_workspace_id
                    order by y.created_at desc offset 2000))
    limit 200)
$$;
revoke all on function contentpilot_private.prune_image_skips(uuid) from public, anon, authenticated, service_role;

create or replace function contentpilot_private.log_image_skip(
  p_workspace_id uuid, p_project_id uuid, p_post_id uuid, p_version integer, p_destination_id uuid, p_stage text, p_reason text
) returns void language plpgsql security definer set search_path = '' as $$
begin
  insert into contentpilot_private.sports_image_skips(workspace_id, project_id, post_id, post_version, destination_id, stage, reason_code)
  values (p_workspace_id, p_project_id, p_post_id, p_version, p_destination_id, p_stage, p_reason)
  on conflict do nothing;
  perform contentpilot_private.prune_image_skips(p_workspace_id);
end $$;

-- Replace the attestation: the worker supplies the digest of the exact QC-validated bytes; the database recomputes the
-- digest of what is stored, under a row lock, and refuses on any difference. Old 4-argument form is removed.
drop function public.attest_sports_image(uuid, uuid, integer, text);
create function public.attest_sports_image(
  p_workspace_id uuid, p_post_id uuid, p_post_version integer, p_policy_version text, p_expected_sha256 bytea
) returns boolean language plpgsql security definer set search_path = '' as $$
declare h bytea; n public.sports_news_items;
begin
  if not contentpilot_private.can_run_news(p_workspace_id) then
    raise exception 'Worker is not authorized' using errcode = '42501';
  end if;
  if p_policy_version is null or not contentpilot_private.image_policy_ok(p_policy_version) then
    raise exception 'Invalid policy version' using errcode = '22023';
  end if;
  if p_expected_sha256 is null or octet_length(p_expected_sha256) <> 32 or p_post_version is null or p_post_version < 1 then
    raise exception 'Invalid evidence' using errcode = '22023';
  end if;
  -- Lock the row holding the bytes: no concurrent writer can change them between recompute and evidence insert.
  select * into n from public.sports_news_items i where (i.post_id, i.workspace_id) = (p_post_id, p_workspace_id) for update;
  if not found then return false; end if;
  if not exists (select 1 from public.content_post_versions v where (v.post_id, v.version) = (p_post_id, p_post_version)) then
    return false;
  end if;
  if p_post_version > 1 then
    perform 1 from public.sports_news_revision_photos r where (r.post_id, r.post_version) = (p_post_id, p_post_version) for update;
  end if;
  h := contentpilot_private.rss_image_hash(p_post_id, p_post_version);
  if h is null or h <> p_expected_sha256 then return false; end if;
  insert into contentpilot_private.sports_image_evidence(post_id, post_version, workspace_id, image_sha256, policy_version, recorded_by)
  values (p_post_id, p_post_version, p_workspace_id, h, p_policy_version, (select auth.uid()))
  on conflict (post_id, post_version) do update
    set image_sha256 = excluded.image_sha256, policy_version = excluded.policy_version,
        recorded_by = excluded.recorded_by, recorded_at = clock_timestamp()
    where contentpilot_private.sports_image_evidence.workspace_id = p_workspace_id;
  return true;
end $$;
revoke all on function public.attest_sports_image(uuid,uuid,integer,text,bytea) from public, anon, authenticated, service_role;
grant execute on function public.attest_sports_image(uuid,uuid,integer,text,bytea) to authenticated;

-- Final-send check: the app passes the digest of the exact stored bytes it is about to send; true only if the evidence
-- (current policy, this version, this workspace) matches both the stored bytes and that digest. Manual posts: true.
create function public.verify_sports_image(p_workspace_id uuid, p_post_id uuid, p_post_version integer, p_sha256 bytea)
returns boolean language plpgsql stable security definer set search_path = '' as $$
begin
  if not contentpilot_private.can_run_news(p_workspace_id) then
    raise exception 'Worker is not authorized' using errcode = '42501';
  end if;
  if not exists (select 1 from public.sports_news_items i where i.post_id = p_post_id) then
    return not exists (select 1 from public.content_posts p where p.id = p_post_id and p.workspace_id <> p_workspace_id);
  end if;
  if not exists (select 1 from public.sports_news_items i where (i.post_id, i.workspace_id) = (p_post_id, p_workspace_id)) then
    return false;
  end if;
  return p_sha256 is not null and contentpilot_private.rss_image_ok(p_post_id, p_post_version)
    and contentpilot_private.rss_image_hash(p_post_id, p_post_version) = p_sha256;
end $$;
revoke all on function public.verify_sports_image(uuid,uuid,integer,bytea) from public, anon, authenticated, service_role;
grant execute on function public.verify_sports_image(uuid,uuid,integer,bytea) to authenticated;

-- claim_social_deliveries: log only rows NOT yet logged (so a backlog of >20 unsafe rows cannot hide newer ones), order by
-- age, and prune on every call. Unsafe rows are excluded from candidates before LIMIT 6, so they never starve safe rows.
create or replace function public.claim_social_deliveries(p_workspace_id uuid, p_destinations uuid[])
returns table (
  id uuid, destination_id uuid, kind text, target_ref text,
  idempotency_key text, post_id uuid, post_version integer, title text, body text
) language plpgsql security definer set search_path = '' as $$
begin
  if not contentpilot_private.can_run_news(p_workspace_id) then
    raise exception 'Worker is not authorized' using errcode = '42501';
  end if;

  update public.publish_deliveries q
     set status = 'failed', completed_at = now(), next_attempt_at = null,
         last_error_code = 'delivery_unconfirmed'
   where q.workspace_id = p_workspace_id and q.destination_id = any(p_destinations)
     and q.status = 'sending' and q.updated_at < now() - interval '5 minutes';

  perform contentpilot_private.log_image_skip(u.workspace_id, null, u.post_id, u.post_version, u.destination_id, 'queue_claim', 'image_evidence_missing')
    from (
      select q.workspace_id, q.post_id, q.post_version, q.destination_id
      from public.publish_deliveries q
      join public.publishing_destinations d on d.id = q.destination_id
      where q.workspace_id = p_workspace_id and q.destination_id = any(p_destinations)
        and q.status in ('queued', 'failed') and q.next_attempt_at <= now()
        and d.status = 'active' and d.kind <> 'internal' and q.attempt_count < 4
        and not contentpilot_private.rss_image_ok(q.post_id, q.post_version)
        and not exists (select 1 from contentpilot_private.sports_image_skips s
          where (s.post_id, s.post_version, s.destination_id, s.reason_code) = (q.post_id, q.post_version, q.destination_id, 'image_evidence_missing'))
      order by q.next_attempt_at, q.id
      limit 20) u;
  perform contentpilot_private.prune_image_skips(p_workspace_id);

  return query
  with candidates as (
    select q.id
    from public.publish_deliveries q
    join public.publishing_destinations d on d.id = q.destination_id
    where q.workspace_id = p_workspace_id and q.destination_id = any(p_destinations)
      and q.status in ('queued', 'failed') and q.next_attempt_at <= now()
      and d.status = 'active' and d.kind <> 'internal' and q.attempt_count < 4
      and contentpilot_private.rss_image_ok(q.post_id, q.post_version)
      and exists (select 1 from contentpilot_private.sports_automation_modes m
        where m.workspace_id = p_workspace_id and m.destination_id = q.destination_id and m.mode in ('semi','auto'))
    order by q.next_attempt_at, q.id
    limit 6 for update of q skip locked
  ), claimed as (
    update public.publish_deliveries q
       set status = 'sending', attempt_count = q.attempt_count + 1, completed_at = null,
           next_attempt_at = null, last_error_code = null
    from candidates c where q.id = c.id
    returning q.*
  )
  select q.id, d.id, d.kind, d.target_ref, q.idempotency_key, q.post_id, q.post_version, v.title, v.body
  from claimed q
  join public.publishing_destinations d on d.id = q.destination_id
  join public.content_post_versions v on (v.post_id, v.version) = (q.post_id, q.post_version);
end
$$;
revoke all on function public.claim_social_deliveries(uuid, uuid[]) from public, anon, authenticated, service_role;
grant execute on function public.claim_social_deliveries(uuid, uuid[]) to authenticated;

commit;
