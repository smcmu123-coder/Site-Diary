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
