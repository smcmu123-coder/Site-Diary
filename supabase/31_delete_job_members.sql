-- 31_delete_job_members.sql  (already applied to SiteHUB by Claude on 2 Dec 2026 — kept here as a record)
-- Deleting a job also takes everybody off it, so it drops off every list.
CREATE OR REPLACE FUNCTION public.delete_job(p_job uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
declare j public.jobs;
begin
  select * into j from public.jobs where id = p_job;
  if j.id is null or j.company_id is distinct from private.my_company_id() then
    raise exception 'That job can''t be found' using errcode = '42501';
  end if;
  if not private.is_admin() or not private.can('jobs', 'delete', p_job) then
    raise exception 'Only an Admin can delete a job' using errcode = '42501';
  end if;
  if j.status = 'deleted' then return; end if;
  delete from public.job_items where job_id = p_job;
  delete from public.job_members where job_id = p_job;
  update public.jobs
     set status = 'deleted',
         name = j.name || ' (deleted ' || to_char(now(), 'DD Mon YYYY HH24:MI') || ')',
         code = j.code || '-DEL-' || left(j.id::text, 6)
   where id = p_job;
  insert into public.audit_log (company_id, actor, action, entity, entity_id, detail)
  values (j.company_id, auth.uid(), 'delete', 'jobs', p_job::text, jsonb_build_object('name', j.name, 'code', j.code));
end $function$;
delete from public.job_members m using public.jobs j where j.id = m.job_id and j.status = 'deleted';
