-- one measured wave: claim (<= claim_batch) -> begin_send -> precall -> mock ONLY after allow -> finish. Each gexec statement is its own autocommit. Needs :ws :worker
set role authenticated; select pg_temp.as_user(:'worker');
select pg_temp.w_claim(:'ws');
select format('select pg_temp.w_begin(%s)', n) from items where tok is not null and bs is null order by n \gexec
select format('select pg_temp.w_pre(%s)', n) from items where bs = 'sending' and pc is null order by n \gexec
reset role;
select format('select pg_temp.mock_publish(%s)', n) from items where pc = 'allow' and mock = 0 order by n \gexec
set role authenticated; select pg_temp.as_user(:'worker');
select format('select pg_temp.w_fin(%s)', n) from items where mock = 1 and fin is null order by n \gexec
reset role;
