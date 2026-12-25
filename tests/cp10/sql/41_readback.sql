-- cap readback (read-only): one READBACK line per hub in creation order (jsonb text is single-line, so no split/unparsable lines at any scale)
reset role;
do $$
declare r record;
begin
  for r in
    select min(i.n) first_n, count(*)::int as channels,
      (select max(c.daily_cap) from contentpilot_private.cp08_quota_caps c where c.hub_id = i.hub and c.scope_kind = 'hub') as hub_cap,
      (select max(c.daily_cap) from contentpilot_private.cp08_quota_caps c where c.hub_id = i.hub and c.scope_kind = 'platform' and c.platform = 'telegram') as platform_cap,
      (select max(m.daily_quota) from contentpilot_private.sports_automation_modes m where m.project_id = i.proj) as fn12_daily,
      (select max(a.daily_quota) from public.cp08_channel_automation a where a.channel_id = any (array_agg(i.ch))) as channel_daily
    from items i group by i.hub, i.proj order by 1
  loop
    raise notice 'READBACK %', jsonb_build_object('channels', r.channels, 'hubCap', r.hub_cap, 'platformCap', r.platform_cap, 'fn12Daily', r.fn12_daily, 'channelDaily', r.channel_daily)::text;
  end loop;
end $$;
