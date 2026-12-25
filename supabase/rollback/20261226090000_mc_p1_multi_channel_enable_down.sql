-- Down for 20261226090000_mc_p1_multi_channel_enable.sql: restores the CP04.1 single-Telegram-channel invariant exactly.
-- Data note: disabled first are (a) enabled non-Telegram channels (the restored CHECK forbids them) and (b) channels enabled through
-- set_route_channel_enabled (audit action channel_enabled) that are not a dynamic route's channel, so the CP04.1 single-channel
-- state returns. Channels enabled before P1 are untouched. Nothing is deleted except pq_config rows for the new key.
begin;
drop function public.set_route_channel_enabled(uuid, uuid, boolean);
drop function public.set_fanout_cap(uuid, integer);
drop index public.social_channels_enabled_hub_idx;
update public.social_channels c set enabled = false
 where c.enabled and (c.platform <> 'telegram'
   or (exists (select 1 from public.hub_audit_events e where e.target_id = c.id and e.action = 'channel_enabled')
       and not exists (select 1 from contentpilot_private.sports_delivery_routes r
                        where r.workspace_id = c.workspace_id and r.route = 'dynamic' and r.channel_id = c.id)));
delete from contentpilot_private.pq_config where key = 'fanout_channels_per_hub';
create or replace function contentpilot_private.guard_channel_enabled()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.enabled and (tg_op = 'INSERT' or not old.enabled) then
    if new.platform <> 'telegram' or new.status <> 'active' or new.credential_status <> 'active'
       or not exists (select 1 from contentpilot_private.sports_delivery_routes r
                      where r.workspace_id = new.workspace_id and r.route = 'dynamic' and r.channel_id = new.id) then
      raise exception 'Channel cannot be enabled outside the dynamic route' using errcode = 'CP409';
    end if;
  end if;
  return new;
end $$;
create or replace function contentpilot_private.sync_route_channel_enabled()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'UPDATE' and old.channel_id is not null and old.channel_id is distinct from new.channel_id then
    update public.social_channels set enabled = false where id = old.channel_id and enabled;
  end if;
  if new.route = 'dynamic' and new.channel_id is not null then
    update public.social_channels set enabled = true where id = new.channel_id and not enabled;
  end if;
  return null;
end $$;
drop function contentpilot_private.fanout_cap(uuid);
create or replace function contentpilot_private.pq_config_cap(p_key text) returns integer
language sql immutable set search_path = '' as $$
  select case p_key
    when 'worker_concurrency' then 16 when 'claim_batch' then 10 when 'lease_leased_s' then 120 when 'lease_sending_s' then 300
    when 'http_timeout_s' then 30 when 'lease_generation_s' then 1200 when 'generation_total_lease_s' then 1200
    when 'retry_max_delivery' then 8 when 'retry_max_generation' then 5 when 'backoff_cap_s' then 3600
    when 'inflight_channel' then 4 when 'inflight_hub' then 8 when 'inflight_platform' then 16
    when 'provider_429_rejects_telegram' then 1 when 'provider_429_rejects_discord' then 1 when 'provider_429_rejects_facebook' then 1
  end
$$;
alter table public.social_channels add constraint social_channels_enabled_telegram_only check (not enabled or platform = 'telegram');
commit;
