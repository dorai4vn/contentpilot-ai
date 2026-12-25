-- cap readback (read-only): per hub in creation order
reset role;
do $$
begin
  raise notice 'READBACK %', (select coalesce(json_agg(x order by x.first_n), '[]') from (
    select min(i.n) first_n, count(*)::int as channels,
      (select max(c.daily_cap) from contentpilot_private.cp08_quota_caps c where c.hub_id = i.hub and c.scope_kind = 'hub') as "hubCap",
      (select max(c.daily_cap) from contentpilot_private.cp08_quota_caps c where c.hub_id = i.hub and c.scope_kind = 'platform' and c.platform = 'telegram') as "platformCap",
      (select max(m.daily_quota) from contentpilot_private.sports_automation_modes m where m.project_id = i.proj) as "fn12Daily",
      (select max(a.daily_quota) from public.cp08_channel_automation a where a.channel_id = any (array_agg(i.ch))) as "channelDaily"
    from items i group by i.hub, i.proj) x);
end $$;
