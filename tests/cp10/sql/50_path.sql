-- one send attempt of item :pn: claim -> begin_send -> precall -> (mock only after allow) -> finish. Needs :ws :worker :pn
set role authenticated; select pg_temp.as_user(:'worker');
select pg_temp.w_claim_until(:'ws', :pn);
select pg_temp.w_begin(:pn) where (select tok is not null and bs is null from items where n = :pn);
select pg_temp.w_pre(:pn) where (select bs = 'sending' and pc is null from items where n = :pn);
reset role;
select pg_temp.mock_publish(:pn) where (select pc = 'allow' and mock = 0 from items where n = :pn);
set role authenticated; select pg_temp.as_user(:'worker');
select pg_temp.w_fin(:pn) where (select mock = 1 and fin is null from items where n = :pn);
reset role;
