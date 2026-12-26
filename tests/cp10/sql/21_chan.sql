-- one Telegram channel + credential + route. Needs :ws :owner :hub :proj :hslug :n :tg. Output ch.
set role authenticated; select pg_temp.as_user(:'owner');
select public.create_channel(:'ws', :'hub', 'telegram', 'C10 ' || :'hslug' || ' ' || :'n', :'tg') as ch \gset
select public.store_channel_credential(:'ws', :'hub', :'ch', 1, 'k1abcd', pg_temp.env('k1abcd', repeat('A', 40)));
select public.set_sports_delivery_route(:'ws', :'proj', 'dynamic', :'ch');
reset role;
