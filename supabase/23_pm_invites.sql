-- 23_pm_invites.sql
-- Lets project managers see the Team section in the app and invite people.
--
-- Gives the project_manager role two permissions:
--   team.view       see the Team section on the Profile page
--   invites.manage  invite people, and resend or cancel invites
-- They still can't change anyone's role, remove anyone, or hand out a role
-- above their own: the app only offers roles up to their own level.
--
-- Run once: Supabase > SQL Editor > New query > paste all of this > Run.
-- Safe to run again. If it stops with "role_permissions has columns: ...",
-- send that message to Sam/Claude so the column names can be matched.

do $$
declare
  v_role uuid;
  v_cols text;
  p record;
begin
  select string_agg(column_name, ', ' order by ordinal_position) into v_cols
    from information_schema.columns
   where table_schema = 'public' and table_name = 'role_permissions';
  if v_cols is null then
    raise exception 'There is no role_permissions table in this database';
  end if;
  if not (v_cols like '%role_id%' and v_cols like '%module%' and v_cols like '%action%' and v_cols like '%scope%') then
    raise exception 'role_permissions has columns: %', v_cols;
  end if;

  select id into v_role from roles where key = 'project_manager';
  if v_role is null then
    raise exception 'There is no project_manager role';
  end if;

  for p in select * from (values ('team', 'view', 'all'), ('invites', 'manage', 'all')) as t(module, action, scope) loop
    update role_permissions set scope = p.scope
     where role_id = v_role and module = p.module and action = p.action;
    if not found then
      insert into role_permissions (role_id, module, action, scope)
      values (v_role, p.module, p.action, p.scope);
    end if;
  end loop;

  raise notice 'Project managers can now see the team and invite people.';
end
$$;
