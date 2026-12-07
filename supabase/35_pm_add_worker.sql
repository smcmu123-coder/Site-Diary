-- 35_pm_add_worker.sql  (applied to SiteHUB by Claude on 7 Dec 2026 — kept here as a record)
-- "Add someone without a login" from the app's Team screen. Project managers
-- (anyone who can invite, allocate or manage labour) can add a person to the
-- company's no-login list. If someone with the same name is already on it, that
-- record is reused (and given the phone/email if it had none) so names aren't doubled.
create or replace function public.add_worker(p_name text, p_trade text default null, p_phone text default null, p_email text default null)
 returns uuid language plpgsql security definer set search_path to ''
as $function$
declare v_id uuid; v_co uuid := private.my_company_id(); v_name text := nullif(btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g')), '');
begin
  if auth.uid() is null or v_co is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  if v_name is null then raise exception 'Add their name' using errcode = '22023'; end if;
  if not (private.perm_scope('labour', 'manage') = 'all' or private.perm_scope('invites', 'manage') = 'all'
          or private.perm_scope('labour', 'allocate') in ('all', 'allocated')) then
    raise exception 'Your role can''t add people' using errcode = '42501';
  end if;
  select id into v_id from public.workers
   where company_id = v_co and not archived and lower(btrim(name)) = lower(v_name) limit 1;
  if v_id is not null then
    update public.workers set
      phone = coalesce(phone, nullif(btrim(p_phone), '')),
      email = coalesce(email, nullif(btrim(p_email), ''))
     where id = v_id;
    return v_id;
  end if;
  insert into public.workers (company_id, name, trade, employer, phone, email, created_by)
  values (v_co, v_name, nullif(btrim(p_trade), ''),
          (select name from public.companies where id = v_co),
          nullif(btrim(p_phone), ''), nullif(btrim(p_email), ''), auth.uid())
  returning id into v_id;
  return v_id;
end $function$;
revoke all on function public.add_worker(text, text, text, text) from public, anon;
grant execute on function public.add_worker(text, text, text, text) to authenticated;
