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
