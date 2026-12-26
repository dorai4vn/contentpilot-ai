-- bring ONE item (:pn) to claimable: enqueue(worker) [+ request/approve(manager) for semi] + release(manager). Needs :ws :worker :mgr :pn :pmode
set role authenticated; select pg_temp.as_user(:'worker'); select pg_temp.w_enq(:pn);
select pg_temp.as_user(:'mgr');
select pg_temp.w_req(:pn) where :'pmode' = 'semi';
select pg_temp.w_appr(:pn) where :'pmode' = 'semi';
select pg_temp.w_rel(:pn);
reset role;
