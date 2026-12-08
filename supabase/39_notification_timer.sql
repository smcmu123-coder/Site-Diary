-- 39_notification_timer.sql  (applied to SiteHUB by Claude on 8 Dec 2026, with Sam's OK — kept here as a record)
-- The timer for scheduled notifications: pg_cron pokes the send-push function every
-- 5 minutes ({type:"tick"} with a shared secret); the function sends any push_rules
-- that are due (UK time, within 30 minutes of their time, once a day).
create extension if not exists pg_net;
create extension if not exists pg_cron;
alter table private.push_config add column if not exists cron_secret text not null default replace(gen_random_uuid()::text, '-', '');
alter table private.push_config add column if not exists fn_url text;      -- .../functions/v1/send-push
alter table private.push_config add column if not exists anon_key text;    -- the public anon key (a JWT the function gate accepts)
create or replace function public.push_cron_secret() returns text language sql stable security definer set search_path to ''
as $f$ select cron_secret from private.push_config where id = 1 $f$;
revoke all on function public.push_cron_secret() from public, anon, authenticated;
grant execute on function public.push_cron_secret() to service_role;
create or replace function public.push_rule_targets(p_rule uuid)
 returns table(user_id uuid, name text) language sql stable security definer set search_path to ''
as $f$
  select distinct p.id, p.full_name from public.push_rules pr
    join public.profiles p on p.company_id = pr.company_id and p.active
    join public.roles r on r.id = p.role_id and r.key = any (pr.roles)
    join public.job_members m on m.user_id = p.id
    join public.jobs j on j.id = m.job_id and coalesce(j.status, 'live') not in ('archived', 'deleted')
   where pr.id = p_rule;
$f$;
revoke all on function public.push_rule_targets(uuid) from public, anon, authenticated;
grant execute on function public.push_rule_targets(uuid) to service_role;
create or replace function private.push_poke() returns void language plpgsql security definer set search_path to ''
as $f$
declare c record;
begin
  select fn_url, anon_key, cron_secret into c from private.push_config where id = 1;
  if c.fn_url is null or c.anon_key is null then return; end if;
  perform net.http_post(url := c.fn_url,
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || c.anon_key),
    body := jsonb_build_object('type', 'tick', 'secret', c.cron_secret));
end $f$;
select cron.schedule('sitehub-push-tick', '*/5 * * * *', $c$ select private.push_poke(); $c$);
