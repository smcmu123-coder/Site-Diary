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
