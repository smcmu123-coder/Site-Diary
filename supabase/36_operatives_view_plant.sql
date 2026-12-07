-- 36_operatives_view_plant.sql  (applied to SiteHUB by Claude on 7 Dec 2026 — kept here as a record)
-- Operatives could do plant checks but couldn't read the job's plant list, so
-- their app showed "No machines on site". Let them see the plant on jobs they're on.
insert into public.role_permissions (company_id, role_id, module, action, scope)
select r.company_id, r.id, 'plant', 'view', 'allocated'
  from public.roles r
 where r.key = 'operative'
   and not exists (select 1 from public.role_permissions x where x.role_id = r.id and x.module = 'plant' and x.action = 'view');
-- Phones only pull changes newer than their last sync, so the existing plant was
-- re-stamped once to make every phone fetch it:
--   update public.job_items set updated_at = now() where kind = 'plant' and not deleted;
