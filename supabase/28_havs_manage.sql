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
