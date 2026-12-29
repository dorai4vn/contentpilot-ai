set role authenticated; select pg_temp.as_user(:'worker');
select pg_temp.f8_claim(:'ws');
select format('select pg_temp.f8_begin(%L)', d) from c where bs is null \gexec
select format('select pg_temp.f8_pre(%L)', d) from c where bs = 'sending' and pc is null \gexec
reset role;
select format('select pg_temp.f8_mock(%L)', d) from c where pc = 'allow' and mock = 0 \gexec
set role authenticated; select pg_temp.as_user(:'worker');
select format('select pg_temp.f8_fin(%L)', d) from c where mock = 1 and fin is null \gexec
reset role;
select pg_sleep(0.2);
