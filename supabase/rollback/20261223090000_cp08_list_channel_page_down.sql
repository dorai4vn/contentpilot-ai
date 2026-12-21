-- Down for 20261223090000_cp08_list_channel_page.sql: drops only the additive read function (no table/data/grant of any other object is touched).
begin;
drop function public.cp08_list_channel_page(uuid, uuid, integer, text, text, text, text, text, uuid, text);
commit;
