-- 34_team_last_seen.sql  (applied to SiteHUB by Claude on 7 Dec 2026 — kept here as a record)
-- "Last used" on the Team screen. The app notes when each person last opened it
-- (at most every few minutes). Kept in its own small table so it doesn't touch
-- profiles.updated_at. Nobody reads or writes the table directly: only through
-- touch_last_seen() (your own row) and team_list() (people you can already see).

create table if not exists public.user_activity (
  user_id      uuid primary key references auth.users(id) on delete cascade,
  last_seen_at timestamptz not null default now()
);
alter table public.user_activity enable row level security;

create or replace function public.touch_last_seen()
 returns void language sql security definer set search_path to ''
as $function$
  insert into public.user_activity (user_id, last_seen_at)
  select auth.uid(), now() where auth.uid() is not null
  on conflict (user_id) do update set last_seen_at = excluded.last_seen_at
   where public.user_activity.last_seen_at < now() - interval '2 minutes';
$function$;
revoke all on function public.touch_last_seen() from public, anon;
grant execute on function public.touch_last_seen() to authenticated;

-- team_list gains last_seen_at (the later of last opened and last signed in)
drop function if exists public.team_list();
create function public.team_list()
 returns table(id uuid, full_name text, email text, active boolean, role_id uuid, role_key text,
               role_name text, rank integer, joined boolean, last_sign_in_at timestamptz, last_seen_at timestamptz)
 language sql stable security definer set search_path to ''
as $function$
  select p.id, p.full_name, p.email, p.active,
         p.role_id, r.key, r.name, coalesce(r.rank, 0),
         p.joined_at is not null,
         u.last_sign_in_at,
         greatest(a.last_seen_at, u.last_sign_in_at)
  from public.profiles p
  join auth.users u on u.id = p.id
  left join public.roles r on r.id = p.role_id
  left join public.user_activity a on a.user_id = p.id
  where p.company_id = private.my_company_id()
    and case private.perm_scope('team', 'view')
          when 'all' then true
          when 'allocated' then exists (
            select 1 from public.job_members a2 join public.job_members b on a2.job_id = b.job_id
            where a2.user_id = auth.uid() and b.user_id = p.id)
          when 'own' then p.id = auth.uid()
          else false end
  order by coalesce(r.rank, 0) desc, p.full_name
$function$;
revoke all on function public.team_list() from public, anon;
grant execute on function public.team_list() to authenticated;
