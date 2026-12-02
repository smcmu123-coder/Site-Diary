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
