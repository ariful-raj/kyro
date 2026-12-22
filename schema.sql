-- Kyro schema. Run in the Supabase SQL editor. All money mutations happen ONLY in the SECURITY DEFINER RPCs below,
-- which are executable by service_role only (called from the Edge Function after Telegram initData verification).
-- IDEMPOTENT: safe to re-run (create ... if not exists / create or replace / drop policy if exists / add column if not exists).
-- 0) legacy cleanup: old signatures that would clash with the new ones (errors 42723 / 42725)
drop function if exists credit(bigint,text,numeric,text,text);
drop function if exists rpc_restart_step(bigint,text);
drop function if exists rpc_complete_task(bigint,bigint,text,bool);
drop function if exists ad_gate(bigint);
create table if not exists app_settings(id int primary key default 1 check(id=1),req_ads int not null default 5,cycle_sec int not null default 14400,kyro_rate numeric not null default 500,usdt_rate numeric not null default 0.02,energy_drain int not null default 20,refill_cur text not null default 'kyro' check(refill_cur in('kyro','usdt')),refill_amt numeric not null default 200,dia_per_invite int not null default 2,theme text not null default 'coral' check(theme in('coral','cyan','emerald','amber','custom')),ads jsonb not null default '{"primary":"monetag","fallback":"adsgram","cooldown":30,"dailyCap":50}',theme_colors jsonb not null default '{"pr":"#ef4444","or":"#f97316","bg":"#080d14","card":"#101824","tx":"#eef2f7","btn":"#ef4444"}',ad_networks jsonb not null default '{"adsgram":{"on":true,"block_id":"","reward":0,"cooldown":30,"daily_cap":50,"mode":"s2s"},"monetag":{"on":true,"zone_id":"","format":"rewarded_interstitial","reward":0,"cooldown":30,"daily_cap":50,"mode":"s2s"},"richads":{"on":false,"pub_id":"","widget_id":"","reward":0,"cooldown":30,"daily_cap":50,"mode":"timed"}}');
insert into app_settings(id) values(1) on conflict do nothing;
create table if not exists withdraw_methods(id text primary key,name text not null,active bool not null default true,min numeric not null,max numeric not null,icon_url text check(icon_url is null or icon_url ~ '^(https://|data:image/)'),color text default '#444444');
create table if not exists tasks(id bigserial primary key,type text not null check(type in('channel','sponsor','ad')),name text not null,net text,url text check(url is null or url ~ '^(@[A-Za-z0-9_]{4,32}|https://.+|t\.me/.+)$'),chat_id text check(chat_id is null or chat_id ~ '^(-?[0-9]+|@[A-Za-z0-9_]{4,32})$'),verify text not null default 'api' check(verify in('timer','api','manual')),views int not null default 1 check(views>0),rwd text not null check(rwd in('kyro','usdt','diamond')),amt numeric not null check(amt>=0),active bool not null default true);
create table if not exists users(tg_id bigint primary key,first_name text,username text,kyro_balance numeric not null default 0 check(kyro_balance>=0),usdt_balance numeric not null default 0 check(usdt_balance>=0),diamond_balance numeric not null default 0 check(diamond_balance>=0),energy int not null default 100 check(energy between 0 and 100),phase text not null default 'idle',cycle_start timestamptz,ads_step int not null default 0,is_banned bool not null default false,ban_reason text,banned_at timestamptz,referrer_tg_id bigint references users(tg_id),created_at timestamptz default now());
create table if not exists user_tasks(tg_id bigint references users,task_id bigint references tasks on delete cascade,progress int not null default 0,done bool not null default false,started_at timestamptz,primary key(tg_id,task_id));
create table if not exists withdrawals(id bigserial primary key,tg_id bigint not null references users,method_id text not null references withdraw_methods,address text not null,amount numeric not null check(amount>0),status text not null default 'pending' check(status in('pending','approved','rejected')),admin_note text,created_at timestamptz default now(),decided_at timestamptz);
create table if not exists points_ledger(id bigserial primary key,tg_id bigint not null,currency text not null check(currency in('kyro','usdt','diamond')),kind text not null check(kind in('credit','debit','deduct','admin_adjust')),delta numeric not null,balance_after numeric,reason text not null,note text,admin_id uuid,ref_key text unique not null,created_at timestamptz default now()); -- every balance change, incl. admin deductions
create index if not exists points_ledger_tg_idx on points_ledger(tg_id,created_at desc);
create table if not exists action_keys(ref_key text primary key,tg_id bigint,created_at timestamptz default now()); -- idempotency
create table if not exists ad_sessions(token uuid primary key default gen_random_uuid(),tg_id bigint not null references users,network text not null check(network in('adsgram','monetag','richads')),status text not null default 'issued' check(status in('issued','confirmed','consumed','revoked')),created_at timestamptz default now(),confirmed_at timestamptz,consumed_at timestamptz);
create table if not exists ad_postbacks(network text not null,event_id text not null,token uuid,created_at timestamptz default now(),primary key(network,event_id)); -- S2S dedupe: a replayed postback is a no-op
create table if not exists ad_views(id bigserial primary key,tg_id bigint not null,network text not null,verified_by text not null check(verified_by in('s2s','timed')),created_at timestamptz default now()); -- one row per verified ad view (stats + daily counters)
create index if not exists ad_views_net_idx on ad_views(network,created_at);
create table if not exists admin_roles(user_id uuid primary key references auth.users,role text not null default 'admin'); -- insert your admin's auth.users id manually
create table if not exists admin_logs(id bigserial primary key,admin_id uuid,action text,detail jsonb,created_at timestamptz default now());
-- upgrade older installs in place
alter table users add column if not exists is_banned bool not null default false,add column if not exists ban_reason text,add column if not exists banned_at timestamptz;
alter table app_settings add column if not exists theme_colors jsonb not null default '{"pr":"#ef4444","or":"#f97316","bg":"#080d14","card":"#101824","tx":"#eef2f7","btn":"#ef4444"}',add column if not exists ad_networks jsonb not null default '{"adsgram":{"on":true,"block_id":"","reward":0,"cooldown":30,"daily_cap":50,"mode":"s2s"},"monetag":{"on":true,"zone_id":"","format":"rewarded_interstitial","reward":0,"cooldown":30,"daily_cap":50,"mode":"s2s"},"richads":{"on":false,"pub_id":"","widget_id":"","reward":0,"cooldown":30,"daily_cap":50,"mode":"timed"}}';
alter table tasks add column if not exists chat_id text;
alter table app_settings drop constraint if exists app_settings_theme_check;
alter table app_settings add constraint app_settings_theme_check check(theme in('coral','cyan','emerald','amber','custom'));
alter table ad_sessions drop constraint if exists ad_sessions_status_check;
alter table ad_sessions add constraint ad_sessions_status_check check(status in('issued','confirmed','consumed','revoked'));
alter table withdrawals replica identity full;

-- RLS: Mini App JWT (minted by the Edge Function) carries tg_id; users only ever read their own rows.
alter table app_settings enable row level security;alter table withdraw_methods enable row level security;alter table tasks enable row level security;alter table users enable row level security;alter table user_tasks enable row level security;alter table withdrawals enable row level security;alter table points_ledger enable row level security;alter table action_keys enable row level security;alter table admin_roles enable row level security;alter table admin_logs enable row level security;
alter table ad_sessions enable row level security;alter table ad_postbacks enable row level security;alter table ad_views enable row level security;alter table points_ledger enable row level security;
drop policy if exists r_cfg on app_settings;
create policy r_cfg on app_settings for select using(true);
drop policy if exists r_m on withdraw_methods;
create policy r_m on withdraw_methods for select using(true); -- client filters active so deactivations still reach Realtime
drop policy if exists r_t on tasks;
create policy r_t on tasks for select using(true);
drop policy if exists r_u on users;
create policy r_u on users for select to authenticated using(tg_id=(auth.jwt()->>'tg_id')::bigint);
drop policy if exists r_ut on user_tasks;
create policy r_ut on user_tasks for select to authenticated using(tg_id=(auth.jwt()->>'tg_id')::bigint);
drop policy if exists r_w on withdrawals;
create policy r_w on withdrawals for select to authenticated using(tg_id=(auth.jwt()->>'tg_id')::bigint);
create or replace function is_admin() returns bool language sql stable security definer set search_path=public,pg_temp as $$
 select coalesce(auth.jwt()->>'aal','')='aal2' and exists(select 1 from admin_roles where user_id=auth.uid()) $$;
drop policy if exists a_users on users;create policy a_users on users for select to authenticated using(is_admin());
drop policy if exists a_wd on withdrawals;create policy a_wd on withdrawals for select to authenticated using(is_admin());
drop policy if exists a_adv on ad_views;create policy a_adv on ad_views for select to authenticated using(is_admin());
-- no insert/update/delete policies anywhere: clients cannot write. ledger/action_keys/admin_* have no policies (service_role only).
do $$ declare t text; begin foreach t in array array['app_settings','withdraw_methods','tasks','users','user_tasks','withdrawals','ad_views'] loop
 if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename=t) then execute format('alter publication supabase_realtime add table public.%I',t);end if;end loop;end $$;

create or replace function seen(p_key text,p_tg bigint) returns bool language sql security definer set search_path=public,pg_temp as $$
 with i as(insert into action_keys(ref_key,tg_id) values(p_key,p_tg) on conflict do nothing returning 1) select not exists(select 1 from i) $$;
create or replace function credit(p_tg bigint,p_cur text,p_amt numeric,p_reason text,p_key text,p_kind text default null,p_admin uuid default null,p_note text default null) returns numeric language plpgsql security definer set search_path=public,pg_temp as $$
declare nb numeric;
begin execute format('update users set %I=%I+$1 where tg_id=$2 returning %I',p_cur||'_balance',p_cur||'_balance',p_cur||'_balance') into nb using p_amt,p_tg; -- CHECK (>=0) rejects overdrafts
 insert into points_ledger(tg_id,currency,kind,delta,balance_after,reason,note,admin_id,ref_key) values(p_tg,p_cur,coalesce(p_kind,case when p_amt>=0 then 'credit' else 'debit' end),p_amt,nb,p_reason,p_note,p_admin,p_key);return nb; end $$;

create or replace function consume_ad(p_tg bigint,p_sess uuid) returns void language plpgsql security definer set search_path=public,pg_temp as $$
declare s ad_sessions;n jsonb;
begin select * into s from ad_sessions where token=p_sess and tg_id=p_tg for update;
 if not found or s.status in('consumed','revoked') then raise exception 'E_AD';end if;
 select ad_networks->s.network into n from app_settings;
 if n is null or not coalesce((n->>'on')::bool,false) then raise exception 'E_AD';end if;
 -- s2s: needs the network postback (status confirmed). timed: timed-click fallback, only checks 15s elapsed (weaker, gameable)
 if not(s.status='confirmed' or (n->>'mode'='timed' and now()>=s.created_at+interval '15 seconds')) then raise exception 'E_AD';end if;
 if (select count(*) from ad_sessions where tg_id=p_tg and network=s.network and status='consumed' and consumed_at>=date_trunc('day',now()))>=(n->>'daily_cap')::int then raise exception 'E_CAP';end if;
 if exists(select 1 from ad_sessions where tg_id=p_tg and network=s.network and status='consumed' and consumed_at>now()-make_interval(secs=>(n->>'cooldown')::int)) then raise exception 'E_COOLDOWN';end if;
 update ad_sessions set status='consumed',consumed_at=now() where token=p_sess;
 insert into ad_views(tg_id,network,verified_by) values(p_tg,s.network,case when s.status='confirmed' then 's2s' else 'timed' end);
 if coalesce((n->>'reward')::numeric,0)>0 then perform credit(p_tg,'kyro',(n->>'reward')::numeric,'ad_reward','adr:'||p_sess);end if; end $$;
create or replace function rpc_ad_start(p_tg bigint,p_net text) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare n jsonb;t uuid;
begin select ad_networks->p_net into n from app_settings;
 if n is null or not coalesce((n->>'on')::bool,false) then raise exception 'E_AD';end if;
 if not exists(select 1 from users where tg_id=p_tg and not is_banned) then raise exception 'E_AUTH';end if;
 insert into ad_sessions(tg_id,network) values(p_tg,p_net) returning token into t;return jsonb_build_object('token',t); end $$;
create or replace function rpc_ad_postback(p_net text,p_event text,p_token uuid,p_uid bigint) returns text language plpgsql security definer set search_path=public,pg_temp as $$
begin insert into ad_postbacks(network,event_id,token) values(p_net,p_event,p_token) on conflict do nothing;
 if not found then return 'dup';end if;
 update ad_sessions set status='confirmed',confirmed_at=now() where network=p_net and status='issued' and token=coalesce(p_token,(select token from ad_sessions where tg_id=p_uid and network=p_net and status='issued' order by created_at desc limit 1));
 return 'ok'; end $$;
create or replace function rpc_register(p_tg bigint,p_first text,p_user text,p_ref bigint) returns void language plpgsql security definer set search_path=public,pg_temp as $$
declare ins bool;r bigint;d int;
begin r:=case when p_ref is not null and p_ref<>p_tg and exists(select 1 from users where tg_id=p_ref) then p_ref end;
 insert into users(tg_id,first_name,username,referrer_tg_id) values(p_tg,p_first,p_user,r) on conflict(tg_id) do update set first_name=excluded.first_name,username=excluded.username returning (xmax=0) into ins;
 if ins and r is not null then select dia_per_invite into d from app_settings;perform credit(r,'diamond',d,'referral','ref:'||p_tg);end if; end $$;

create or replace function rpc_claim(p_tg bigint,p_ref text) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare u users;s app_settings;
begin select * into s from app_settings;select * into u from users where tg_id=p_tg for update; -- row lock: serialises concurrent claims
 if not found then raise exception 'E_AUTH';end if; if u.is_banned then raise exception 'E_BANNED';end if;
 if seen(p_ref,p_tg) then return '{"ok":true,"replay":true}';end if;
 if u.phase<>'running' or now()<u.cycle_start+make_interval(secs=>s.cycle_sec) then raise exception 'E_STATE';end if;
 perform credit(p_tg,'kyro',s.kyro_rate,'claim',p_ref||':k');perform credit(p_tg,'usdt',s.usdt_rate,'claim',p_ref||':u');
 update users set phase='idle',ads_step=0,energy=greatest(0,energy-s.energy_drain) where tg_id=p_tg;return '{"ok":true}'; end $$;

create or replace function rpc_restart_step(p_tg bigint,p_ref text,p_sess uuid) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare u users;s app_settings;
begin select * into s from app_settings;select * into u from users where tg_id=p_tg for update;
 if not found then raise exception 'E_AUTH';end if; if u.is_banned then raise exception 'E_BANNED';end if;
 if seen(p_ref,p_tg) then return '{"ok":true,"replay":true}';end if;
 if u.phase<>'idle' then raise exception 'E_STATE';end if;
 if u.energy<=0 then raise exception 'E_ENERGY';end if;
 perform consume_ad(p_tg,p_sess);
 update users set ads_step=case when ads_step+1>=s.req_ads then 0 else ads_step+1 end,phase=case when ads_step+1>=s.req_ads then 'running' else phase end,cycle_start=case when ads_step+1>=s.req_ads then now() else cycle_start end where tg_id=p_tg;
 return '{"ok":true}'; end $$;

create or replace function rpc_refill(p_tg bigint,p_ref text) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare u users;s app_settings;
begin select * into s from app_settings;select * into u from users where tg_id=p_tg for update;
 if not found then raise exception 'E_AUTH';end if; if u.is_banned then raise exception 'E_BANNED';end if;
 if seen(p_ref,p_tg) then return '{"ok":true,"replay":true}';end if;
 if u.energy>=100 then raise exception 'E_STATE';end if;
 perform credit(p_tg,s.refill_cur,-s.refill_amt,'refill',p_ref);update users set energy=100 where tg_id=p_tg;return '{"ok":true}'; end $$;

create or replace function rpc_complete_task(p_tg bigint,p_task bigint,p_ref text,p_verified bool,p_sess uuid) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare u users;k tasks;ut user_tasks;
begin select * into u from users where tg_id=p_tg for update;if not found then raise exception 'E_AUTH';end if; if u.is_banned then raise exception 'E_BANNED';end if;
 select * into k from tasks where id=p_task and active;if not found then raise exception 'E_STATE';end if;
 if seen(p_ref,p_tg) then return '{"ok":true,"replay":true}';end if;
 insert into user_tasks(tg_id,task_id) values(p_tg,p_task) on conflict do nothing;
 select * into ut from user_tasks where tg_id=p_tg and task_id=p_task for update;
 if ut.done then raise exception 'E_STATE';end if;
 if k.type='ad' then perform consume_ad(p_tg,p_sess);
 elsif k.verify='api' and not p_verified then raise exception 'E_VERIFY';
 elsif k.verify='manual' then raise exception 'E_VERIFY'; -- manual review queue not wired in this build
 elsif k.verify='timer' then
  if ut.started_at is null then update user_tasks set started_at=now() where tg_id=p_tg and task_id=p_task;return '{"ok":true,"started":true}';end if;
  if now()<ut.started_at+interval '5 seconds' then raise exception 'E_COOLDOWN';end if;
 end if;
 update user_tasks set progress=progress+1,done=(progress+1>=k.views) where tg_id=p_tg and task_id=p_task;
 if ut.progress+1>=k.views then perform credit(p_tg,k.rwd,k.amt,'task:'||k.id,p_ref);end if;
 return '{"ok":true}'; end $$;

create or replace function rpc_request_withdrawal(p_tg bigint,p_method text,p_addr text,p_amt numeric,p_ref text) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare u users;m withdraw_methods;
begin select * into u from users where tg_id=p_tg for update;if not found then raise exception 'E_AUTH';end if; if u.is_banned then raise exception 'E_BANNED';end if;
 select * into m from withdraw_methods where id=p_method and active;if not found then raise exception 'E_STATE';end if;
 if p_amt<m.min or p_amt>m.max or length(trim(p_addr))<4 then raise exception 'E_LIMIT';end if;
 if seen(p_ref,p_tg) then return '{"ok":true,"replay":true}';end if;
 perform credit(p_tg,'usdt',-p_amt,'withdraw',p_ref);
 insert into withdrawals(tg_id,method_id,address,amount) values(p_tg,p_method,trim(p_addr),p_amt);return '{"ok":true}'; end $$;

create or replace function rpc_admin_decide(p_id bigint,p_status text,p_note text,p_admin uuid) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare w withdrawals;
begin select * into w from withdrawals where id=p_id for update;
 if not found or w.status<>'pending' or p_status not in('approved','rejected') then raise exception 'E_STATE';end if;
 update withdrawals set status=p_status,admin_note=p_note,decided_at=now() where id=p_id;
 if p_status='rejected' then perform credit(w.tg_id,'usdt',w.amount,'wd_refund','wd-refund:'||p_id);end if; -- atomic refund + ledger row
 insert into admin_logs(admin_id,action,detail) values(p_admin,'withdraw_'||p_status,jsonb_build_object('id',p_id,'note',p_note));return '{"ok":true}'; end $$;

create or replace function rpc_admin_adjust(p_tg bigint,p_cur text,p_amt numeric,p_reason text,p_admin uuid,p_ref text) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare u users;nb numeric;
begin if p_cur not in('kyro','usdt','diamond') or p_amt=0 or length(trim(coalesce(p_reason,'')))<3 then raise exception 'E_LIMIT';end if;
 select * into u from users where tg_id=p_tg for update;if not found then raise exception 'E_STATE';end if;
 if seen('adm:'||p_ref,p_tg) then return '{"ok":true,"replay":true}';end if;
 nb:=credit(p_tg,p_cur,p_amt,'admin_adjust','adm:'||p_ref,case when p_amt<0 then 'deduct' else 'admin_adjust' end,p_admin,p_reason); -- negative = deduct; overdraft raises
 insert into admin_logs(admin_id,action,detail) values(p_admin,'points_adjust',jsonb_build_object('tg_id',p_tg,'cur',p_cur,'amt',p_amt,'reason',p_reason));
 return jsonb_build_object('ok',true,'balance',nb); end $$;
create or replace function rpc_admin_ban(p_tg bigint,p_ban bool,p_reason text,p_admin uuid) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare u users;
begin select * into u from users where tg_id=p_tg for update;if not found then raise exception 'E_STATE';end if;
 update users set is_banned=p_ban,ban_reason=case when p_ban then left(p_reason,300) end,banned_at=case when p_ban then now() end where tg_id=p_tg;
 if p_ban then update ad_sessions set status='revoked' where tg_id=p_tg and status in('issued','confirmed');end if; -- kill in-flight ad sessions
 insert into admin_logs(admin_id,action,detail) values(p_admin,case when p_ban then 'user_ban' else 'user_unban' end,jsonb_build_object('tg_id',p_tg,'reason',p_reason));
 return '{"ok":true}'; end $$;
create or replace function rpc_admin_toggle_net(p_net text,p_on bool,p_admin uuid) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
begin if p_net not in('adsgram','monetag','richads') then raise exception 'E_STATE';end if;
 update app_settings set ad_networks=jsonb_set(ad_networks,array[p_net,'on'],to_jsonb(p_on)) where id=1;
 insert into admin_logs(admin_id,action,detail) values(p_admin,'ad_network_toggle',jsonb_build_object('net',p_net,'on',p_on));return '{"ok":true}'; end $$;
create or replace function rpc_admin_ad_stats() returns jsonb language sql security definer stable set search_path=public,pg_temp as $$
 select jsonb_build_object('total',(select count(*) from ad_views),'today',(select count(*) from ad_views where created_at>=date_trunc('day',now())),
 'by_network',(select jsonb_agg(r) from(select n.network,(select count(*) from ad_views v where v.network=n.network) total,(select count(*) from ad_views v where v.network=n.network and v.created_at>=date_trunc('day',now())) today,(select count(*) from ad_views v where v.network=n.network and v.verified_by='timed') timed from(values('adsgram'),('monetag'),('richads'))n(network))r)) $$;
create or replace function leaderboard() returns jsonb language sql security definer stable set search_path=public,pg_temp as $$
 select jsonb_build_object('top',(select coalesce(jsonb_agg(x),'[]') from(select coalesce(first_name,'user') n,kyro_balance k from users order by kyro_balance desc limit 50)x),
 'me',(select jsonb_build_object('rank',1+(select count(*) from users o where o.kyro_balance>u.kyro_balance),'kyro',u.kyro_balance) from users u where u.tg_id=(auth.jwt()->>'tg_id')::bigint)) $$;
create or replace function referral_stats() returns jsonb language sql security definer stable set search_path=public,pg_temp as $$
 with m as(select (auth.jwt()->>'tg_id')::bigint id)
 select jsonb_build_object('count',(select count(*) from users,m where referrer_tg_id=m.id),'reward',coalesce((select sum(delta) from points_ledger,m where tg_id=m.id and reason='referral'),0),
 'friends',(select coalesce(jsonb_agg(first_name),'[]') from(select first_name from users,m where referrer_tg_id=m.id order by created_at desc limit 30)f)) $$;

-- strict privileges: clients can only SELECT the rows RLS allows; every write goes through service_role (Edge Function)
revoke all on all tables in schema public from anon,authenticated;
revoke all on all sequences in schema public from anon,authenticated;
grant select on app_settings,withdraw_methods,tasks to anon,authenticated;
grant select on users,user_tasks,withdrawals,ad_views to authenticated;
revoke execute on all functions in schema public from public,anon,authenticated;
grant execute on function leaderboard(),referral_stats(),is_admin() to authenticated;
