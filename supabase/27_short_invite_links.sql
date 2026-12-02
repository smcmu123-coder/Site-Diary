-- 27_short_invite_links.sql
-- Short invite links: ...Site-Diary/?i=K7P2QX9M instead of a long token.
--
-- The invite helper keeps each sign-up token against a short random code here.
-- Opening the short link asks for the token by its code (that's all anyone can
-- do with this table), then signs up exactly as the long link did. A code is
-- only good for 7 days, and the token behind it still works once only.
--
-- Run once, then update the invite-user helper.
-- Supabase > SQL Editor > New query > paste all of this > Run. Safe to run again.

create table if not exists public.invite_links (
  code       text primary key,
  token_hash text not null,
  email      text,
  created_at timestamptz not null default now()
);
alter table public.invite_links enable row level security;   -- no policies: nobody reads it directly

create or replace function public.invite_token(p_code text)
returns text
language sql
security definer
set search_path = public
stable
as $$
  select token_hash from invite_links
   where code = upper(trim(p_code)) and created_at > now() - interval '7 days'
   limit 1;
$$;
revoke all on function public.invite_token(text) from public;
grant execute on function public.invite_token(text) to anon, authenticated;
