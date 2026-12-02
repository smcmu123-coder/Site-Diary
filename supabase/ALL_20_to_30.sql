-- SiteHUB: every database update from 2 December (20 to 30), in order.
-- Run once in Supabase > SQL Editor > New query > paste all > Run. Safe to run again.


-- ======================================================== 20_sign_record.sql
-- 20_sign_record.sql
-- Operatives read and sign toolbox talks and daily briefings from their own login.
--
-- Operatives can't read or change records directly (row-level security stops
-- them), so these two functions run with the database's own rights and check
-- everything themselves. An operative only ever sees, and can only sign, a
-- briefing or toolbox talk they are on the attendance list for, and only as
-- themselves: the labour register entry linked to their login, or the entry
-- with the same name as their profile.
--
-- A signature is kept as its own small entry (kind 'signs'), never written into
-- the record, so a manager editing the briefing at the same moment can't wipe
-- it out. The manager's phone folds it into the attendance list.
--
-- Run once: Supabase > SQL Editor > New query > paste all of this > Run.
-- Safe to run again.

-- which labour register entries on a job are the signed-in person
create or replace function public.sitehub_my_labour_ids(p_job uuid)
returns setof text
language sql
security definer
set search_path = public
stable
as $$
  select l.item_id
    from job_items l
    left join profiles p on p.id = auth.uid()
   where l.job_id = p_job
     and l.kind = 'labour'
     and coalesce(l.deleted, false) = false
     and auth.uid() is not null
     and exists (select 1 from job_members m where m.job_id = p_job and m.user_id = auth.uid())
     and (coalesce(l.data->>'staffId', '') = auth.uid()::text
          or (coalesce(p.full_name, '') <> ''
              and lower(trim(coalesce(l.data->>'name', ''))) = lower(trim(p.full_name))));
$$;
revoke all on function public.sitehub_my_labour_ids(uuid) from public;

-- the briefings and toolbox talks from the last fortnight that I'm on
create or replace function public.my_sheets_to_sign(p_job uuid)
returns table(rec_id text, rec jsonb, person_id text, signed boolean)
language sql
security definer
set search_path = public
stable
as $$
  with me as (select x as person from public.sitehub_my_labour_ids(p_job) x)
  select r.item_id, r.data, me.person,
         exists (select 1 from jsonb_array_elements(coalesce(r.data->'data'->'attendees', '[]'::jsonb)) a
                  where a->>'id' = me.person and coalesce(a->'sig'->>'src', '') <> '')
      or exists (select 1 from job_items s
                  where s.job_id = p_job and s.kind = 'signs' and coalesce(s.deleted, false) = false
                    and s.item_id = r.item_id || ':attendees:' || me.person)
    from job_items r
    join me on exists (select 1 from jsonb_array_elements(coalesce(r.data->'data'->'attendees', '[]'::jsonb)) a
                        where a->>'id' = me.person)
   where r.job_id = p_job
     and r.kind = 'records'
     and coalesce(r.deleted, false) = false
     and coalesce(r.data->>'form', '') in ('briefing', 'toolboxtalk')
     and coalesce(r.data->>'date', '') >= to_char(current_date - 14, 'YYYY-MM-DD')
   order by r.data->>'date' desc;
$$;
revoke all on function public.my_sheets_to_sign(uuid) from public;
grant execute on function public.my_sheets_to_sign(uuid) to authenticated;

-- sign one of them, as myself
create or replace function public.sign_record(p_job uuid, p_record text, p_sig text)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_rec    jsonb;
  v_person text;
  v_key    text;
  v_ms     bigint := (extract(epoch from now()) * 1000)::bigint;
begin
  if auth.uid() is null then
    raise exception 'not signed in' using errcode = '42501';
  end if;
  if p_sig is null or length(p_sig) < 20 then
    raise exception 'no signature';
  end if;

  select i.data into v_rec
    from job_items i
   where i.job_id = p_job and i.kind = 'records' and i.item_id = p_record
     and coalesce(i.deleted, false) = false;
  if v_rec is null then
    raise exception 'that sheet has not reached the cloud yet';
  end if;
  if coalesce(v_rec->>'form', '') not in ('briefing', 'toolboxtalk') then
    raise exception 'that form cannot be signed here';
  end if;

  select a->>'id' into v_person
    from jsonb_array_elements(coalesce(v_rec->'data'->'attendees', '[]'::jsonb)) a
   where a->>'id' in (select public.sitehub_my_labour_ids(p_job))
   limit 1;
  if v_person is null then
    raise exception 'you are not on the attendance list' using errcode = '42501';
  end if;

  v_key := p_record || ':attendees:' || v_person;

  insert into job_items (job_id, kind, item_id, data, deleted, client_stamp)
  values (
    p_job, 'signs', v_key,
    jsonb_build_object(
      'id', v_key, 'record', p_record, 'field', 'attendees', 'personId', v_person,
      'userId', auth.uid(), 'createdAt', v_ms,
      'sig', jsonb_build_object('src', p_sig, 'signedAt', v_ms)),
    false, v_ms)
  on conflict (job_id, kind, item_id) do update
     set data = excluded.data,
         deleted = false,
         client_stamp = excluded.client_stamp,
         updated_at = now();
end
$$;
revoke all on function public.sign_record(uuid, text, text) from public;
grant execute on function public.sign_record(uuid, text, text) to authenticated;


-- ======================================================== 21_fleet_on_site.sql
-- 21_fleet_on_site.sql
-- Project managers bring company plant on and off their jobs from the app.
--
-- The company plant list (fleet_items) is kept in the admin hub. On the app's
-- Plant, Lifting gear and Work equipment screens a project manager sees that
-- list with where each item is now, and taps to bring it on site or take it off.
-- A manager can't normally see other jobs, so these two functions do the
-- cross-job part themselves, limited to the caller's own company:
--   fleet_where           where every company item is on site right now
--   fleet_take_off_elsewhere  takes an item off whichever other job it's on,
--                         from today, so it can come onto this one
--
-- Needs 10_fleet.sql to have been run first.
-- Run once: Supabase > SQL Editor > New query > paste all of this > Run.
-- Safe to run again.

-- is the caller allowed to manage plant on this job?
create or replace function public.sitehub_can_run_job(p_job uuid)
returns boolean
language sql
security definer
set search_path = public
stable
as $$
  select exists (
    select 1
      from profiles p
      join roles r on r.id = p.role_id
      join jobs j on j.id = p_job and j.company_id = p.company_id
     where p.id = auth.uid()
       and coalesce(p.active, true)
       and (r.key in ('admin', 'director_qs', 'contracts_manager', 'hire_controller')
            or (r.key in ('project_manager', 'site_manager')
                and exists (select 1 from job_members m where m.job_id = p_job and m.user_id = p.id)))
  );
$$;
revoke all on function public.sitehub_can_run_job(uuid) from public;

create or replace function public.fleet_where(p_job uuid)
returns table(fleet_id text, kind text, job_id uuid, job_name text, on_date text)
language sql
security definer
set search_path = public
stable
as $$
  select distinct on (i.data->>'fleetId')
         i.data->>'fleetId', i.kind, i.job_id, j.name, i.data->>'onDate'
    from job_items i
    join jobs j on j.id = i.job_id
   where public.sitehub_can_run_job(p_job)
     and j.company_id = (select company_id from jobs where id = p_job)
     and coalesce(j.status, '') not in ('archived', 'deleted')
     and i.kind in ('plant', 'lifting', 'tools')
     and coalesce(i.deleted, false) = false
     and coalesce(i.data->>'fleetId', '') <> ''
     and (coalesce(i.data->>'offDate', '') = '' or i.data->>'offDate' > to_char(current_date, 'YYYY-MM-DD'))
   order by i.data->>'fleetId', i.data->>'onDate' desc nulls last;
$$;
revoke all on function public.fleet_where(uuid) from public;
grant execute on function public.fleet_where(uuid) to authenticated;

create or replace function public.fleet_take_off_elsewhere(p_job uuid, p_fleet text)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  v_today text   := to_char(current_date, 'YYYY-MM-DD');
  v_ms    bigint := (extract(epoch from now()) * 1000)::bigint;
  v_names text;
begin
  if not public.sitehub_can_run_job(p_job) then
    raise exception 'you can''t move plant on this job' using errcode = '42501';
  end if;

  with moved as (
    update job_items i
       set data = i.data || jsonb_build_object('offDate', v_today, 'updatedAt', v_ms),
           client_stamp = v_ms,
           updated_at = now()
      from jobs j
     where j.id = i.job_id
       and j.company_id = (select company_id from jobs where id = p_job)
       and i.job_id <> p_job
       and i.kind in ('plant', 'lifting', 'tools')
       and coalesce(i.deleted, false) = false
       and i.data->>'fleetId' = p_fleet
       and (coalesce(i.data->>'offDate', '') = '' or i.data->>'offDate' > v_today)
    returning j.name
  )
  select string_agg(distinct name, ', ') into v_names from moved;
  return v_names;
end
$$;
revoke all on function public.fleet_take_off_elsewhere(uuid, text) from public;
grant execute on function public.fleet_take_off_elsewhere(uuid, text) to authenticated;


-- ======================================================== 22_my_havs.sql
-- 22_my_havs.sql
-- An operative sees their own hand-arm vibration exposure on their home screen.
--
-- HAVs records are filled in by the site manager, and operatives can't read
-- records directly, so this hands back only the caller's own entries from the
-- last seven days on a job: the rows whose operative is them (their labour
-- register entry, or their profile name).
--
-- Needs 20_sign_record.sql to have been run first (it uses sitehub_my_labour_ids).
-- Run once: Supabase > SQL Editor > New query > paste all of this > Run.
-- Safe to run again.

create or replace function public.my_havs(p_job uuid)
returns table(rec_date text, entry jsonb)
language sql
security definer
set search_path = public
stable
as $$
  with names as (
    select lower(trim(l.data->>'name')) as nm
      from job_items l
     where l.job_id = p_job and l.kind = 'labour'
       and l.item_id in (select public.sitehub_my_labour_ids(p_job))
    union
    select lower(trim(p.full_name)) from profiles p
     where p.id = auth.uid() and coalesce(p.full_name, '') <> ''
       and exists (select 1 from job_members m where m.job_id = p_job and m.user_id = auth.uid())
  )
  select r.data->>'date', e
    from job_items r
    cross join lateral jsonb_array_elements(coalesce(r.data->'data'->'entries', '[]'::jsonb)) e
   where r.job_id = p_job
     and r.kind = 'records'
     and coalesce(r.deleted, false) = false
     and r.data->>'form' = 'havs'
     and coalesce(r.data->>'date', '') >= to_char(current_date - 6, 'YYYY-MM-DD')
     and lower(trim(coalesce(e->>'operative', ''))) in (select nm from names where nm <> '');
$$;
revoke all on function public.my_havs(uuid) from public;
grant execute on function public.my_havs(uuid) to authenticated;


-- ======================================================== 23_pm_invites.sql
-- 23_pm_invites.sql
-- Lets project managers see the Team section in the app and invite people.
--
-- Gives the project_manager role two permissions:
--   team.view       see the Team section on the Profile page
--   invites.manage  invite people, and resend or cancel invites
-- They still can't change anyone's role, remove anyone, or hand out a role
-- above their own: the app only offers roles up to their own level.
--
-- Run once: Supabase > SQL Editor > New query > paste all of this > Run.
-- Safe to run again. If it stops with "role_permissions has columns: ...",
-- send that message to Sam/Claude so the column names can be matched.

do $$
declare
  v_role uuid;
  v_cols text;
  p record;
begin
  select string_agg(column_name, ', ' order by ordinal_position) into v_cols
    from information_schema.columns
   where table_schema = 'public' and table_name = 'role_permissions';
  if v_cols is null then
    raise exception 'There is no role_permissions table in this database';
  end if;
  if not (v_cols like '%role_id%' and v_cols like '%module%' and v_cols like '%action%' and v_cols like '%scope%') then
    raise exception 'role_permissions has columns: %', v_cols;
  end if;

  select id into v_role from roles where key = 'project_manager';
  if v_role is null then
    raise exception 'There is no project_manager role';
  end if;

  for p in select * from (values ('team', 'view', 'all'), ('invites', 'manage', 'all')) as t(module, action, scope) loop
    update role_permissions set scope = p.scope
     where role_id = v_role and module = p.module and action = p.action;
    if not found then
      insert into role_permissions (role_id, module, action, scope)
      values (v_role, p.module, p.action, p.scope);
    end if;
  end loop;

  raise notice 'Project managers can now see the team and invite people.';
end
$$;


-- ======================================================== 24_director_like_cm.sql
-- 24_director_like_cm.sql
-- Director / QS gets everything a contracts manager can do.
--
-- Copies every permission the contracts_manager role has onto director_qs.
-- Anything director_qs already has is kept; nothing is taken away.
--
-- Run once: Supabase > SQL Editor > New query > paste all of this > Run.
-- Safe to run again.

do $$
declare
  v_cm  uuid;
  v_dir uuid;
  p     record;
  n     int := 0;
begin
  select id into v_cm  from roles where key = 'contracts_manager';
  select id into v_dir from roles where key = 'director_qs';
  if v_cm is null or v_dir is null then
    raise exception 'Couldn''t find the contracts_manager or director_qs role';
  end if;

  for p in select module, action, scope from role_permissions where role_id = v_cm loop
    if exists (select 1 from role_permissions where role_id = v_dir and module = p.module and action = p.action) then
      -- keep the wider of the two: 'all' beats anything narrower
      update role_permissions set scope = p.scope
       where role_id = v_dir and module = p.module and action = p.action
         and p.scope = 'all' and scope is distinct from 'all';
    else
      insert into role_permissions (role_id, module, action, scope) values (v_dir, p.module, p.action, p.scope);
      n := n + 1;
    end if;
  end loop;

  raise notice 'Director / QS now has everything a contracts manager has (% added).', n;
end
$$;


-- ======================================================== 25_operative_havs.sql
-- 25_operative_havs.sql
-- Operatives log their own HAVs: pick a tool, enter how long, submit.
--
-- Each entry is kept as its own small record (kind 'havslog') with the
-- operative's name, the tool, its vibration magnitude and the trigger time.
-- The project manager's phone folds each one into that day's HAVs record,
-- so it shows against the operative there, in the H&S pack and on the hub.
-- The operative's own HAVs bar counts it straight away.
--
-- Needs 20_sign_record.sql and 22_my_havs.sql to have been run first.
-- Run once: Supabase > SQL Editor > New query > paste all of this > Run.
-- Safe to run again.

-- the tools used on this job so far, with their magnitudes, for the picker
create or replace function public.my_havs_tools(p_job uuid)
returns table(name text, magnitude numeric)
language sql
security definer
set search_path = public
stable
as $$
  select distinct on (lower(t.nm)) t.nm, t.mag
    from (
      select case when e->>'tool' = 'Other' then trim(coalesce(e->>'toolOther', '')) else trim(coalesce(e->>'tool', '')) end as nm,
             (e->>'magnitude')::numeric as mag, r.data->>'date' as d
        from job_items r
        cross join lateral jsonb_array_elements(coalesce(r.data->'data'->'entries', '[]'::jsonb)) e
       where r.job_id = p_job and r.kind = 'records' and coalesce(r.deleted, false) = false
         and r.data->>'form' = 'havs'
         and coalesce(e->>'magnitude', '') ~ '^[0-9]+(\.[0-9]+)?$'
    ) t
   where t.nm <> '' and t.nm <> 'Other' and t.mag > 0
     and exists (select 1 from job_members m where m.job_id = p_job and m.user_id = auth.uid())
   order by lower(t.nm), t.d desc;
$$;
revoke all on function public.my_havs_tools(uuid) from public;
grant execute on function public.my_havs_tools(uuid) to authenticated;

-- log one use of a tool, as myself
create or replace function public.log_my_havs(p_job uuid, p_date text, p_tool text, p_magnitude numeric, p_minutes int)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  v_person text;
  v_name   text;
  v_ms     bigint := (extract(epoch from now()) * 1000)::bigint;
  v_id     text;
begin
  if auth.uid() is null then raise exception 'not signed in' using errcode = '42501'; end if;
  if coalesce(trim(p_tool), '') = '' then raise exception 'pick a tool'; end if;
  if p_magnitude is null or p_magnitude <= 0 or p_magnitude > 60 then raise exception 'that magnitude doesn''t look right'; end if;
  if p_minutes is null or p_minutes < 1 or p_minutes > 720 then raise exception 'enter between 1 minute and 12 hours'; end if;
  if p_date is null or p_date !~ '^\d{4}-\d{2}-\d{2}$'
     or p_date > to_char(current_date, 'YYYY-MM-DD')
     or p_date < to_char(current_date - 7, 'YYYY-MM-DD') then
    raise exception 'pick a day in the last week';
  end if;

  select x into v_person from public.sitehub_my_labour_ids(p_job) x limit 1;
  if v_person is null then
    raise exception 'you''re not on this job''s labour register yet — ask your site manager' using errcode = '42501';
  end if;
  select data->>'name' into v_name from job_items
   where job_id = p_job and kind = 'labour' and item_id = v_person;

  v_id := 'hvl_' || v_ms || '_' || substr(md5(random()::text), 1, 6);
  insert into job_items (job_id, kind, item_id, data, deleted, client_stamp)
  values (p_job, 'havslog', v_id,
    jsonb_build_object('id', v_id, 'date', p_date, 'personId', v_person, 'operative', coalesce(v_name, ''),
      'tool', trim(p_tool), 'magnitude', p_magnitude, 'minutes', p_minutes,
      'userId', auth.uid(), 'createdAt', v_ms),
    false, v_ms);
  return v_id;
end
$$;
revoke all on function public.log_my_havs(uuid, text, text, numeric, int) from public;
grant execute on function public.log_my_havs(uuid, text, text, numeric, int) to authenticated;

-- my own HAVs: what's on the HAVs records, plus anything I've logged that
-- hasn't been folded into a record yet
create or replace function public.my_havs(p_job uuid)
returns table(rec_date text, entry jsonb)
language sql
security definer
set search_path = public
stable
as $$
  with mine as (select x as person from public.sitehub_my_labour_ids(p_job) x),
  names as (
    select lower(trim(l.data->>'name')) as nm
      from job_items l
     where l.job_id = p_job and l.kind = 'labour' and l.item_id in (select person from mine)
    union
    select lower(trim(p.full_name)) from profiles p
     where p.id = auth.uid() and coalesce(p.full_name, '') <> ''
       and exists (select 1 from job_members m where m.job_id = p_job and m.user_id = auth.uid())
  ),
  rec as (
    select r.data->>'date' as d, e
      from job_items r
      cross join lateral jsonb_array_elements(coalesce(r.data->'data'->'entries', '[]'::jsonb)) e
     where r.job_id = p_job and r.kind = 'records' and coalesce(r.deleted, false) = false
       and r.data->>'form' = 'havs'
       and coalesce(r.data->>'date', '') >= to_char(current_date - 6, 'YYYY-MM-DD')
  )
  select d, e from rec
   where lower(trim(coalesce(e->>'operative', ''))) in (select nm from names where nm <> '')
  union all
  select l.data->>'date',
         jsonb_build_object('operative', l.data->>'operative', 'tool', l.data->>'tool',
           'magnitude', l.data->'magnitude', 'logId', l.data->>'id',
           'triggerTime', jsonb_build_object('h', ((l.data->>'minutes')::int / 60), 'm', ((l.data->>'minutes')::int % 60)))
    from job_items l
   where l.job_id = p_job and l.kind = 'havslog' and coalesce(l.deleted, false) = false
     and l.data->>'userId' = auth.uid()::text
     and coalesce(l.data->>'date', '') >= to_char(current_date - 6, 'YYYY-MM-DD')
     and not exists (select 1 from rec where rec.e->>'logId' = l.data->>'id');
$$;
revoke all on function public.my_havs(uuid) from public;
grant execute on function public.my_havs(uuid) to authenticated;


-- ======================================================== 26_cm_create_jobs.sql
-- 26_cm_create_jobs.sql
-- Contracts managers (and Director / QS) can create jobs and edit job details,
-- the same as an admin. Deleting a job stays admin-only.
--
-- Run once: Supabase > SQL Editor > New query > paste all of this > Run.
-- Safe to run again.

do $$
declare
  r record;
  p record;
begin
  for r in select id, key from roles where key in ('contracts_manager', 'director_qs') loop
    for p in select * from (values ('jobs', 'create', 'all'), ('jobs', 'edit', 'all'), ('jobs', 'view', 'all')) as t(module, action, scope) loop
      update role_permissions set scope = p.scope
       where role_id = r.id and module = p.module and action = p.action;
      if not found then
        insert into role_permissions (role_id, module, action, scope) values (r.id, p.module, p.action, p.scope);
      end if;
    end loop;
    raise notice '% can now create and edit jobs', r.key;
  end loop;
end
$$;


-- ======================================================== 27_short_invite_links.sql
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


-- ======================================================== 28_havs_manage.sql
-- 28_havs_manage.sql
-- Managers can take out HAVs an operative logged by mistake.
--
-- When a site manager or project manager removes an operative's logged entry
-- from a HAVs record (or deletes the record), their phone calls this so the
-- operative's log is withdrawn too. That way it doesn't come back into the
-- record, and it no longer counts on the operative's own HAVs bar.
--
-- Needs 21_fleet_on_site.sql (for sitehub_can_run_job) and 25_operative_havs.sql.
-- Run once: Supabase > SQL Editor > New query > paste all of this > Run.
-- Safe to run again.

create or replace function public.dismiss_havs_logs(p_job uuid, p_ids text[])
returns int
language plpgsql
security definer
set search_path = public
as $$
declare
  v_ms bigint := (extract(epoch from now()) * 1000)::bigint;
  v_n  int;
begin
  if not public.sitehub_can_run_job(p_job) then
    raise exception 'only a manager on this job can remove HAVs entries' using errcode = '42501';
  end if;
  update job_items
     set deleted = true, client_stamp = v_ms, updated_at = now()
   where job_id = p_job and kind = 'havslog' and item_id = any(p_ids) and coalesce(deleted, false) = false;
  get diagnostics v_n = row_count;
  return v_n;
end
$$;
revoke all on function public.dismiss_havs_logs(uuid, text[]) from public;
grant execute on function public.dismiss_havs_logs(uuid, text[]) to authenticated;


-- ======================================================== 29_delete_havs_record.sql
-- 29_delete_havs_record.sql
-- Site managers and project managers can delete a HAVs record put in wrongly.
--
-- Ordinarily only admins may delete records, so a manager's delete was refused
-- when their phone synced and the record came back. This deletes a HAVs record
-- (and only a HAVs record) for a manager on that job, and withdraws any entries
-- operatives logged on their phones for it.
--
-- Needs 21_fleet_on_site.sql (for sitehub_can_run_job).
-- Run once: Supabase > SQL Editor > New query > paste all of this > Run.
-- Safe to run again.

create or replace function public.delete_havs_record(p_job uuid, p_record text)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_ms   bigint := (extract(epoch from now()) * 1000)::bigint;
  v_data jsonb;
begin
  if not public.sitehub_can_run_job(p_job) then
    raise exception 'only a manager on this job can delete HAVs records' using errcode = '42501';
  end if;

  select data into v_data from job_items
   where job_id = p_job and kind = 'records' and item_id = p_record and coalesce(deleted, false) = false;
  if v_data is null then return false; end if;
  if coalesce(v_data->>'form', '') <> 'havs' then
    raise exception 'only HAVs records can be deleted this way';
  end if;

  update job_items
     set deleted = true, data = data || jsonb_build_object('updatedAt', v_ms), client_stamp = v_ms, updated_at = now()
   where job_id = p_job and kind = 'records' and item_id = p_record;

  -- the operatives' own logs for it go too
  update job_items
     set deleted = true, client_stamp = v_ms, updated_at = now()
   where job_id = p_job and kind = 'havslog' and coalesce(deleted, false) = false
     and item_id in (select e->>'logId' from jsonb_array_elements(coalesce(v_data->'data'->'entries', '[]'::jsonb)) e
                      where coalesce(e->>'logId', '') <> '');
  return true;
end
$$;
revoke all on function public.delete_havs_record(uuid, text) from public;
grant execute on function public.delete_havs_record(uuid, text) to authenticated;


-- ======================================================== 30_progress_photos.sql
-- 30_progress_photos.sql
-- Anyone on a job, operatives included, can add progress photos.
--
-- Managers' photos sync like everything else. Operatives can't write to the
-- job directly, so their phone hands each photo to this function, which checks
-- they're on the job and files it as a progress photo (kind 'progress'). They
-- all show together on the job's Project photos page.
--
-- Run once: Supabase > SQL Editor > New query > paste all of this > Run.
-- Safe to run again. (Updated 2 Dec: if you ran an earlier copy, run this one too.)

drop function if exists public.add_progress_photo(uuid, text, bigint, text);

create or replace function public.add_progress_photo(p_job uuid, p_src text, p_taken bigint, p_caption text default '', p_bare boolean default false)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  v_ms   bigint := (extract(epoch from now()) * 1000)::bigint;
  v_id   text;
  v_name text;
begin
  if auth.uid() is null then raise exception 'not signed in' using errcode = '42501'; end if;
  if not exists (select 1 from job_members m where m.job_id = p_job and m.user_id = auth.uid()) then
    raise exception 'you''re not on this job' using errcode = '42501';
  end if;
  if p_src is null or not (p_src like 'data:image/jpeg;base64,%' or p_src like 'sbimg:%') then
    raise exception 'that isn''t a photo';
  end if;
  if length(p_src) > 4000000 then raise exception 'that photo is too big'; end if;

  select full_name into v_name from profiles where id = auth.uid();
  v_id := 'pp_' || v_ms || '_' || substr(md5(random()::text), 1, 6);
  insert into job_items (job_id, kind, item_id, data, deleted, client_stamp)
  values (p_job, 'progress', v_id,
    jsonb_build_object('id', v_id, 'date', to_char(current_date, 'YYYY-MM-DD'),
      'src', p_src, 'takenAt', coalesce(p_taken, v_ms), 'caption', coalesce(p_caption, ''),
      'bare', coalesce(p_bare, false), 'by', coalesce(v_name, ''), 'userId', auth.uid(), 'createdAt', v_ms, 'updatedAt', v_ms),
    false, v_ms);
  return v_id;
end
$$;
revoke all on function public.add_progress_photo(uuid, text, bigint, text, boolean) from public;
grant execute on function public.add_progress_photo(uuid, text, bigint, text, boolean) to authenticated;

-- Managers' own progress photos sync as kind 'progress'. File them under the
-- site diary permission so anyone who can write the diary can add them.
do $$
begin
  if not exists (select 1 from item_kind_modules where kind = 'progress') then
    insert into item_kind_modules (kind, form, module) values ('progress', '*', 'site_diary');
  end if;
exception when others then
  raise notice 'item_kind_modules not updated (%): progress photos fall back to the default', sqlerrm;
end
$$;
