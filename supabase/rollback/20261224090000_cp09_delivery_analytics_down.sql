-- Down for 20261224090000_cp09_delivery_analytics.sql: drops only the additive read function (no table/data/grant of any other object is touched).
begin;
drop function public.cp09_delivery_analytics(uuid, uuid, date, date, text, uuid, integer);
commit;
