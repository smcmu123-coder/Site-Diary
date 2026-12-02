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
