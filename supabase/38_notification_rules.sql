-- 38_notification_rules.sql  (applied to SiteHUB by Claude on 8 Dec 2026 — kept here as a record)
-- * push_rules: scheduled notifications set up in the console (Notifications).
--   Contracts managers and above look after them. They're sent once a timer is
--   switched on to check them every few minutes (not set up yet).
-- * push_sent: what's already been notified (plant defects, HAVs), so nothing goes twice.
-- * push_job_managers(): the project and site managers on a job, for someone on that job.
-- (The fixed notifications — defects, HAVs — are sent from the app via send-push.)
create table if not exists public.push_rules (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null default private.my_company_id(),
  title text not null, body text not null default '',
  roles text[] not null default '{}', days int[] not null default '{1,2,3,4,5}',
  at_time time not null default '08:00', active boolean not null default false,
  last_run_date date, created_by uuid default auth.uid(),
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
alter table public.push_rules enable row level security;
create policy push_rules_rw on public.push_rules for all
  using (company_id = private.my_company_id() and exists (select 1 from public.profiles p left join public.roles r on r.id = p.role_id where p.id = auth.uid() and coalesce(r.rank, 0) >= 70))
  with check (company_id = private.my_company_id() and exists (select 1 from public.profiles p left join public.roles r on r.id = p.role_id where p.id = auth.uid() and coalesce(r.rank, 0) >= 70));
grant select, insert, update, delete on public.push_rules to authenticated;
create table if not exists public.push_sent (key text primary key, sent_at timestamptz not null default now());
alter table public.push_sent enable row level security;
create or replace function public.push_job_managers(p_job uuid)
 returns table(user_id uuid, name text) language plpgsql stable security definer set search_path to ''
as $f$
begin
  if auth.uid() is null or not exists (select 1 from public.job_members m where m.job_id = p_job and m.user_id = auth.uid()) then
    raise exception 'Not on this job' using errcode = '42501';
  end if;
  return query select p.id, p.full_name from public.job_members m join public.profiles p on p.id = m.user_id and p.active
    left join public.roles r on r.id = p.role_id
   where m.job_id = p_job and r.key in ('project_manager', 'site_manager') and p.id <> auth.uid();
end $f$;
revoke all on function public.push_job_managers(uuid) from public, anon;
grant execute on function public.push_job_managers(uuid) to authenticated;
-- seeded switched off: "Daily diary reminder" (site & project managers, Mon–Fri 16:00)
-- and "Plant inspections" (operatives, Mon–Fri 07:30)

-- contracts managers and QSs in the company, told when a site diary is submitted
create or replace function public.push_diary_targets(p_job uuid)
 returns table(user_id uuid, name text) language plpgsql stable security definer set search_path to ''
as $f$
begin
  if auth.uid() is null or not exists (select 1 from public.job_members m where m.job_id = p_job and m.user_id = auth.uid()) then
    raise exception 'Not on this job' using errcode = '42501';
  end if;
  return query select p.id, p.full_name from public.profiles p left join public.roles r on r.id = p.role_id
   where p.active and p.company_id = private.my_company_id() and r.key in ('contracts_manager', 'qs') and p.id <> auth.uid();
end $f$;
revoke all on function public.push_diary_targets(uuid) from public, anon;
grant execute on function public.push_diary_targets(uuid) to authenticated;

-- who in the company has notifications switched on (console "Send a test"), contracts managers and above
create or replace function public.push_people_with_phones()
 returns table(user_id uuid, name text, role_name text, phones int) language plpgsql stable security definer set search_path to ''
as $f$
begin
  if not exists (select 1 from public.profiles p left join public.roles r on r.id = p.role_id where p.id = auth.uid() and coalesce(r.rank, 0) >= 70) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  return query select p.id, p.full_name, r.name, count(s.endpoint)::int from public.profiles p
    join public.push_subscriptions s on s.user_id = p.id left join public.roles r on r.id = p.role_id
   where p.company_id = private.my_company_id() and p.active group by p.id, p.full_name, r.name order by p.full_name;
end $f$;
revoke all on function public.push_people_with_phones() from public, anon;
grant execute on function public.push_people_with_phones() to authenticated;
