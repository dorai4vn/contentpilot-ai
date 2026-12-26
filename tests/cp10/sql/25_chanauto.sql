-- per-channel Channel Automation (Auto = Owner act OD-1, Semi = manager). Needs :owner :mgr :ch :mode
set role authenticated; select pg_temp.as_user(case when :'mode' = 'auto' then :'owner' else :'mgr' end);
select public.cp08_set_channel_automation(:'ch', null,
  case when :'mode' = 'auto'
    then '{"participates":true,"configured_mode":"auto","auto_persistent_opt_in":true,"window_start_min":0,"window_end_min":1440,"days_mask":127,"daily_quota":1}'::jsonb
    else '{"participates":true,"configured_mode":"semi","daily_quota":1}'::jsonb end);
reset role;
