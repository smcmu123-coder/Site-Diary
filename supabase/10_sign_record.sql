-- 10_sign_record.sql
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
