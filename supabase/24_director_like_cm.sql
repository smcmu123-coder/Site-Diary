-- 24_director_like_cm.sql
-- Director / QS gets everything a contracts manager can do.
--
-- Copies every permission the contracts_manager role has onto director_qs.
-- Anything director_qs already has is kept; nothing is taken away.
--
-- Run once: Supabase > SQL Editor > New query > paste all of this > Run.
-- Safe to run again.

do $$
declare
  v_cm  uuid;
  v_dir uuid;
  p     record;
  n     int := 0;
begin
  select id into v_cm  from roles where key = 'contracts_manager';
  select id into v_dir from roles where key = 'director_qs';
  if v_cm is null or v_dir is null then
    raise exception 'Couldn''t find the contracts_manager or director_qs role';
  end if;

  for p in select module, action, scope from role_permissions where role_id = v_cm loop
    if exists (select 1 from role_permissions where role_id = v_dir and module = p.module and action = p.action) then
      -- keep the wider of the two: 'all' beats anything narrower
      update role_permissions set scope = p.scope
       where role_id = v_dir and module = p.module and action = p.action
         and p.scope = 'all' and scope is distinct from 'all';
    else
      insert into role_permissions (role_id, module, action, scope) values (v_dir, p.module, p.action, p.scope);
      n := n + 1;
    end if;
  end loop;

  raise notice 'Director / QS now has everything a contracts manager has (% added).', n;
end
$$;
