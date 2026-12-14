-- Project managers: the contracts manager's job-level permissions, but only on
-- the jobs they're allocated to. Company-wide areas stay with CM and above.
-- (Applied 14 Dec 2026.) admin.html lets project managers into the console.
insert into public.role_permissions (company_id, role_id, module, action, scope)
select cm.company_id, pm.id, cm.module, cm.action, 'allocated'
from public.role_permissions cm
join public.roles cr on cr.id = cm.role_id and cr.key = 'contracts_manager'
join public.roles pm on pm.key = 'project_manager'
  and pm.company_id is not distinct from cr.company_id
where cm.module not in ('bulk_email','company_reporting','team','invites','training')
  and not (cm.module = 'jobs' and cm.action in ('create','delete','allocate'))
  and not exists (select 1 from public.role_permissions x
    where x.role_id = pm.id and x.module = cm.module and x.action = cm.action
      and x.company_id is not distinct from cm.company_id);
