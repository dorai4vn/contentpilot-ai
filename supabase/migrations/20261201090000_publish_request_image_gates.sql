-- FN12-R2.1: read-only image-gate status for publish requests (IPL approval UX).
--
-- PURPOSE: the approval UI must tell an owner/admin, BEFORE approving, whether the existing database delivery gate
-- (contentpilot_private.rss_image_ok, enforced in claim_social_deliveries / claim_sports_auto_publish) would refuse this exact
-- request version, and why. It changes NO gate, NO evidence, NO skip log, NO approval/reject RPC. Purely additive + read-only.
--
-- GATE TRUTH: 'ok' iff contentpilot_private.rss_image_ok(post, version) (exact-byte + version + workspace + active policy
-- evidence). A skip-log row never overrides valid evidence. When the gate would refuse, the reason is derived ONLY from records
-- of that exact post version: latest matching skip row (no_image / image_source_invalid / image_duplicate / image_invalid),
-- else absent stored bytes (no_image), else evidence that exists but is stale (evidence_stale), else evidence_missing.
-- Internal destinations and manual (non-RSS) posts are 'not_applicable' (their paths are unchanged).
--
-- SAFE OUTPUT: request id + gate + reason code. Never hashes, bytes, other post ids, skip ids or raw errors.
-- ACCESS: authenticated workspace members only (read-only status of requests they can already see); max 30 items;
-- items whose workspace / version / destination do not match the stored request are omitted (caller fails closed).
-- ROLLBACK: drop function public.get_publish_request_image_gates(uuid,jsonb); drop function contentpilot_private.publish_image_gate(uuid,uuid,integer,text).
begin;

create function contentpilot_private.publish_image_gate(p_workspace_id uuid, p_post_id uuid, p_version integer, p_kind text)
returns table (gate text, reason text)
language plpgsql stable security definer set search_path = '' as $$
declare v_stored text; v_has_ev boolean; v_skip text;
begin
  if p_kind = 'internal' or not exists (select 1 from public.sports_news_items i where i.post_id = p_post_id) then
    return query select 'not_applicable'::text, null::text; return;
  end if;
  if not exists (select 1 from public.sports_news_items i where (i.post_id, i.workspace_id) = (p_post_id, p_workspace_id)) then
    return query select 'blocked'::text, 'unverified'::text; return;
  end if;
  if contentpilot_private.rss_image_ok(p_post_id, p_version) then
    return query select 'ok'::text, null::text; return;
  end if;

  select s.reason_code into v_skip from contentpilot_private.sports_image_skips s
   where (s.post_id, s.post_version) = (p_post_id, p_version) and s.workspace_id = p_workspace_id
     and s.reason_code in ('no_image', 'image_source_invalid', 'image_duplicate', 'image_invalid', 'image_qc_rejected')
   order by s.created_at desc limit 1;
  if v_skip is not null then
    return query select 'blocked'::text, case v_skip when 'image_qc_rejected' then 'image_invalid' else v_skip end; return;
  end if;

  if p_version = 1 then
    select i.image_base64 into v_stored from public.sports_news_items i where i.post_id = p_post_id;
  else
    select r.image_base64 into v_stored from public.sports_news_revision_photos r where (r.post_id, r.post_version) = (p_post_id, p_version);
  end if;
  if v_stored is null or v_stored = '' then
    return query select 'blocked'::text, 'no_image'::text; return;
  end if;
  if contentpilot_private.rss_image_hash(p_post_id, p_version) is null then
    return query select 'blocked'::text, 'image_invalid'::text; return;
  end if;
  select true into v_has_ev from contentpilot_private.sports_image_evidence e where (e.post_id, e.post_version) = (p_post_id, p_version);
  return query select 'blocked'::text, case when v_has_ev then 'evidence_stale' else 'evidence_missing' end;
end $$;
revoke all on function contentpilot_private.publish_image_gate(uuid,uuid,integer,text) from public, anon, authenticated, service_role;

create function public.get_publish_request_image_gates(p_workspace_id uuid, p_items jsonb)
returns table (request_id uuid, gate text, reason text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if (select auth.uid()) is null then
    raise exception 'Not authenticated' using errcode = '42501';
  end if;
  if p_workspace_id is null or p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) > 30 then
    raise exception 'Invalid items' using errcode = '22023';
  end if;
  if not public.is_workspace_member(p_workspace_id) then
    raise exception 'Workspace not found' using errcode = 'CP404';
  end if;
  return query
    select r.id, g.gate, g.reason
    from (select distinct (e->>'request_id')::uuid as rid, (e->>'post_version')::integer as ver, (e->>'destination_id')::uuid as did
            from jsonb_array_elements(p_items) e) w
    join public.content_publish_requests r
      on r.id = w.rid and r.workspace_id = p_workspace_id and r.post_version = w.ver and r.destination_id = w.did
    join public.publishing_destinations d on d.id = r.destination_id and d.workspace_id = r.workspace_id
    cross join lateral contentpilot_private.publish_image_gate(r.workspace_id, r.post_id, r.post_version, d.kind::text) g;
end $$;
revoke all on function public.get_publish_request_image_gates(uuid,jsonb) from public, anon, authenticated, service_role;
grant execute on function public.get_publish_request_image_gates(uuid,jsonb) to authenticated;

commit;
