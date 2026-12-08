-- 37_push_notifications.sql  (applied to SiteHUB by Claude on 8 Dec 2026 — kept here as a record)
-- Phone notifications ("Daily Activities Briefing ready to sign").
-- * push_subscriptions: one row per phone that has allowed notifications.
--   Nobody reads it directly: phones add/remove their own through the two RPCs,
--   and the send-push edge function reads it with the master key.
-- * private.push_config: the VAPID keys the edge function signs with (the
--   private key is set separately, not kept in this file).
-- * push_briefing_targets(): who still needs to sign a briefing, as SiteHUB
--   users — only for someone on that job who's a site manager or above.

create table if not exists public.push_subscriptions (
  endpoint   text primary key,
  user_id    uuid not null references auth.users(id) on delete cascade,
  p256dh     text not null,
  auth       text not null,
  ua         text,
  created_at timestamptz not null default now(),
  last_ok_at timestamptz
);
create index if not exists push_subscriptions_user on public.push_subscriptions(user_id);
alter table public.push_subscriptions enable row level security;

create or replace function public.push_subscribe(p_endpoint text, p_p256dh text, p_auth text, p_ua text default null)
 returns void language sql security definer set search_path to ''
as $f$
  insert into public.push_subscriptions (endpoint, user_id, p256dh, auth, ua)
  select p_endpoint, auth.uid(), p_p256dh, p_auth, left(p_ua, 300)
   where auth.uid() is not null and p_endpoint ~ '^https://'
  on conflict (endpoint) do update set user_id = excluded.user_id, p256dh = excluded.p256dh,
    auth = excluded.auth, ua = excluded.ua;
$f$;
create or replace function public.push_unsubscribe(p_endpoint text)
 returns void language sql security definer set search_path to ''
as $f$ delete from public.push_subscriptions where endpoint = p_endpoint and user_id = auth.uid(); $f$;
create or replace function public.push_am_subscribed(p_endpoint text)
 returns boolean language sql stable security definer set search_path to ''
as $f$ select exists (select 1 from public.push_subscriptions where endpoint = p_endpoint and user_id = auth.uid()); $f$;
revoke all on function public.push_subscribe(text, text, text, text), public.push_unsubscribe(text), public.push_am_subscribed(text) from public, anon;
grant execute on function public.push_subscribe(text, text, text, text), public.push_unsubscribe(text), public.push_am_subscribed(text) to authenticated;

create table if not exists private.push_config (
  id int primary key default 1 check (id = 1),
  vapid_public  text not null,
  vapid_private text not null,
  subject       text not null
);
create or replace function public.push_vapid()
 returns table(vapid_public text, vapid_private text, subject text)
 language sql stable security definer set search_path to ''
as $f$ select vapid_public, vapid_private, subject from private.push_config where id = 1 $f$;
revoke all on function public.push_vapid() from public, anon, authenticated;
grant execute on function public.push_vapid() to service_role;

-- who on a briefing hasn't signed yet, as SiteHUB users (p_people narrows it to
-- particular labour-list ids, for the Remind button)
create or replace function public.push_briefing_targets(p_job uuid, p_record text, p_people text[] default null)
 returns table(user_id uuid, person text, name text)
 language plpgsql stable security definer set search_path to ''
as $f$
declare v_rec jsonb;
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  if not exists (
       select 1 from public.job_members m join public.profiles p on p.id = m.user_id
         left join public.roles r on r.id = p.role_id
        where m.job_id = p_job and m.user_id = auth.uid() and coalesce(r.rank, 0) >= 40)
     and not exists (
       select 1 from public.profiles p left join public.roles r on r.id = p.role_id
        where p.id = auth.uid() and coalesce(r.rank, 0) >= 70) then
    raise exception 'Only a site manager or above on this job can send this' using errcode = '42501';
  end if;
  select i.data into v_rec from public.job_items i
   where i.job_id = p_job and i.kind = 'records' and i.item_id = p_record and not coalesce(i.deleted, false);
  if v_rec is null then return; end if;
  return query
    select distinct pr.id, a->>'id', pr.full_name
      from jsonb_array_elements(coalesce(v_rec->'data'->'attendees', '[]'::jsonb)) a
      join public.job_items l on l.job_id = p_job and l.kind = 'labour' and l.item_id = a->>'id' and not coalesce(l.deleted, false)
      join public.profiles pr on pr.active
       and (coalesce(l.data->>'staffId', '') = pr.id::text
            or (coalesce(pr.full_name, '') <> '' and lower(trim(coalesce(l.data->>'name', ''))) = lower(trim(pr.full_name)))
            or (coalesce(pr.email, '') <> '' and lower(trim(coalesce(l.data->>'email', ''))) = lower(pr.email)))
      join public.job_members m on m.job_id = p_job and m.user_id = pr.id
     where coalesce(a->'sig'->>'src', '') = ''
       and not exists (select 1 from public.job_items s where s.job_id = p_job and s.kind = 'signs'
                        and not coalesce(s.deleted, false) and s.item_id = p_record || ':attendees:' || (a->>'id'))
       and (p_people is null or (a->>'id') = any (p_people))
       and pr.id <> auth.uid();
end $f$;
revoke all on function public.push_briefing_targets(uuid, text, text[]) from public, anon;
grant execute on function public.push_briefing_targets(uuid, text, text[]) to authenticated;
