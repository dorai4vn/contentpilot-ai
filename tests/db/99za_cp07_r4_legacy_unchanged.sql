-- CP07 R-4 (design 8): FN12 legacy behaviour unchanged. The pinned fingerprints below were taken from a scratch database built from ONLY the migrations older than
-- the first CP07 one (before) and are asserted against the live catalog after CP07 (after): claim_social_deliveries / finish_social_delivery signature, source
-- text, SECURITY DEFINER, search_path and execute grants; guard_delivery_claim; the publish_deliveries column list and trigger set. A legitimate later FN12 change must
-- update these pins in the same PR (intentional tripwire). Source text (prosrc) is compared by md5, so the check does not depend on the PG version's pretty printer.
do $$
declare v_fail text;
begin
  with live as (
    select 'fn|' || p.oid::regprocedure::text || '|' || md5(p.prosrc) || '|' || p.prosecdef || '|' || coalesce(p.proconfig::text, '') || '|' || has_function_privilege('authenticated', p.oid, 'execute') || '|' || has_function_privilege('anon', p.oid, 'execute') || '|' || has_function_privilege('public', p.oid, 'execute') as l
      from pg_proc p where p.oid in ('public.claim_social_deliveries(uuid,uuid[])'::regprocedure, 'public.finish_social_delivery(uuid,uuid,text,text)'::regprocedure, 'contentpilot_private.guard_delivery_claim()'::regprocedure)
    union all
    select 'cols|public.publish_deliveries|' || md5(string_agg(attname || ':' || format_type(atttypid, atttypmod) || ':' || attnotnull, ',' order by attnum)) from pg_attribute where attrelid = 'public.publish_deliveries'::regclass and attnum > 0 and not attisdropped
    union all
    select 'trg|public.publish_deliveries|' || md5(string_agg(tgname || ':' || tgenabled::text, ',' order by tgname)) from pg_trigger where tgrelid = 'public.publish_deliveries'::regclass and not tgisinternal
  ), pinned (l) as (values
    ('cols|public.publish_deliveries|f81a9097890862d9a76a6f26981463a4'),
    -- re-pinned by multi-channel P2b (S2: a channel destination of the mode's project is claimable; route_send_state still gates the claim)
    ('fn|claim_social_deliveries(uuid,uuid[])|776d5c8fa5a31d69d435d863990e1dc4|true|{"search_path=\"\""}|true|false|false'),
    -- re-pinned by multi-channel P2b (review #208 B1: fan-out destinations pass the Semi/Auto barrier; route_send_state decides)
    ('fn|contentpilot_private.guard_delivery_claim()|6d29fa6668a960234945a17fadda90f7|true|{"search_path=\"\""}|false|false|false'),
    ('fn|finish_social_delivery(uuid,uuid,text,text)|f6eac04cc41ba5913c6dc353fbf2d2f4|true|{"search_path=\"\""}|true|false|false'),
    ('trg|public.publish_deliveries|36d25a19a09d125635efa5f9f1a5dc6b')
  )
  select string_agg(coalesce(a.l, '-') || '  <>  ' || coalesce(b.l, '-'), E'\n') into v_fail from live a full join pinned b on a.l = b.l where a.l is null or b.l is null;
  if v_fail is not null then raise exception 'R-4 FN12 legacy fingerprint changed (live <> pinned before-CP07):%', E'\n' || v_fail; end if;
  raise notice 'ok - R-4: claim_social_deliveries / finish_social_delivery / guard_delivery_claim / publish_deliveries identical to the pre-CP07 catalog (source md5, grants, columns, triggers)';
end $$;
