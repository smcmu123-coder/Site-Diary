-- Puts back everything 43_audit_fixes.sql changed, exactly as it was on 29 Dec 2026.
begin;
CREATE OR REPLACE FUNCTION public.sign_rams(p_job uuid, p_item text, p_add text, p_sig text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_me     uuid := auth.uid();
  v_name   text;
  v_row    public.job_items;
  v_data   jsonb;
  v_person text;
  v_entry  jsonb;
  v_i      int;
  v_target jsonb;
begin
  if v_me is null then raise exception 'Sign in first'; end if;
  if not private.can('rams', 'view', p_job) then
    raise exception 'You can''t see the RAMS on this job' using errcode = '42501';
  end if;
  -- a small signature comes inside the record; a bigger one is filed in the job's
  -- photo store first (as the app files every picture) and passed by its path
  if p_sig is null or length(p_sig) > 400000 or not (
       p_sig ~ '^data:image/(png|jpeg);base64,'
    or p_sig ~ ('^sbimg:' || private.my_company_id()::text || '/' || p_job::text || '/[0-9a-f]{16,64}\.(png|jpe?g)$')) then
    raise exception 'That signature couldn''t be read — try again';
  end if;

  select * into v_row from public.job_items
   where job_id = p_job and kind = 'rams' and item_id = p_item and not deleted
   for update;
  if not found then raise exception 'That RAMS isn''t on this job any more'; end if;
  v_data := v_row.data;
  if coalesce(v_data->>'status', '') <> 'current' then
    raise exception 'That RAMS has been superseded — open the current one';
  end if;

  select coalesce(nullif(trim(full_name), ''), email) into v_name from public.profiles where id = v_me;

  -- who they are on this job's labour list: linked to their login, or the same name
  select item_id into v_person from public.job_items
   where job_id = p_job and kind = 'labour' and not deleted
     and (data->>'staffId' = v_me::text or lower(trim(data->>'name')) = lower(trim(v_name)))
   order by (data->>'staffId' = v_me::text) desc nulls last
   limit 1;
  v_person := coalesce(v_person, 'user:' || v_me::text);

  v_entry := jsonb_build_object('personId', v_person, 'name', v_name, 'sigSrc', p_sig,
    'signedAt', (extract(epoch from clock_timestamp()) * 1000)::bigint, 'selfSigned', true, 'userId', v_me);

  if p_add is null or p_add = '' then
    v_target := v_data;
  else
    select i - 1 into v_i from jsonb_array_elements(coalesce(v_data->'addendums', '[]'::jsonb)) with ordinality e(a, i)
     where a->>'id' = p_add;
    if v_i is null then raise exception 'That additional information isn''t on this RAMS any more'; end if;
    v_target := v_data->'addendums'->v_i;
    if coalesce((v_target->>'noSign')::boolean, false) then raise exception 'That one doesn''t need signing'; end if;
  end if;

  -- replace any earlier signature of theirs on it, then add this one
  v_target := jsonb_set(v_target, '{sigs}',
    coalesce((select jsonb_agg(s) from jsonb_array_elements(coalesce(v_target->'sigs', '[]'::jsonb)) s
              where s->>'personId' <> v_person), '[]'::jsonb) || jsonb_build_array(v_entry));

  if p_add is null or p_add = '' then
    v_data := v_target;
  else
    v_data := jsonb_set(v_data, array['addendums', v_i::text], v_target);
  end if;
  v_data := jsonb_set(v_data, '{updatedAt}', to_jsonb((extract(epoch from clock_timestamp()) * 1000)::bigint));

  update public.job_items set data = v_data, client_stamp = (extract(epoch from clock_timestamp()) * 1000)::bigint
   where job_id = p_job and kind = 'rams' and item_id = p_item;
  return v_entry - 'sigSrc';
end $function$;
CREATE OR REPLACE FUNCTION public.sitehub_my_labour_ids(p_job uuid)
 RETURNS SETOF text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select l.item_id
    from job_items l
    left join profiles p on p.id = auth.uid()
   where l.job_id = p_job
     and l.kind = 'labour'
     and coalesce(l.deleted, false) = false
     and auth.uid() is not null
     and exists (select 1 from job_members m where m.job_id = p_job and m.user_id = auth.uid())
     and (coalesce(l.data->>'staffId', '') = auth.uid()::text
          or (coalesce(p.full_name, '') <> ''
              and lower(trim(coalesce(l.data->>'name', ''))) = lower(trim(p.full_name))));
$function$;
CREATE OR REPLACE FUNCTION public.add_progress_photo(p_job uuid, p_src text, p_taken bigint, p_caption text DEFAULT ''::text, p_bare boolean DEFAULT false)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_ms   bigint := (extract(epoch from now()) * 1000)::bigint;
  v_id   text;
  v_name text;
begin
  if auth.uid() is null then raise exception 'not signed in' using errcode = '42501'; end if;
  if not exists (select 1 from job_members m where m.job_id = p_job and m.user_id = auth.uid()) then
    raise exception 'you''re not on this job' using errcode = '42501';
  end if;
  if p_src is null or not (p_src like 'data:image/jpeg;base64,%' or p_src like 'sbimg:%') then
    raise exception 'that isn''t a photo';
  end if;
  if length(p_src) > 4000000 then raise exception 'that photo is too big'; end if;

  select full_name into v_name from profiles where id = auth.uid();
  v_id := 'pp_' || v_ms || '_' || substr(md5(random()::text), 1, 6);
  insert into job_items (job_id, kind, item_id, data, deleted, client_stamp)
  values (p_job, 'progress', v_id,
    jsonb_build_object('id', v_id, 'date', to_char(current_date, 'YYYY-MM-DD'),
      'src', p_src, 'takenAt', coalesce(p_taken, v_ms), 'caption', coalesce(p_caption, ''),
      'bare', coalesce(p_bare, false), 'by', coalesce(v_name, ''), 'userId', auth.uid(), 'createdAt', v_ms, 'updatedAt', v_ms),
    false, v_ms);
  return v_id;
end
$function$;
CREATE OR REPLACE FUNCTION public.my_havs(p_job uuid)
 RETURNS TABLE(rec_date text, entry jsonb)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  with mine as (select x as person from public.sitehub_my_labour_ids(p_job) x),
  names as (
    select lower(trim(l.data->>'name')) as nm
      from job_items l
     where l.job_id = p_job and l.kind = 'labour' and l.item_id in (select person from mine)
    union
    select lower(trim(p.full_name)) from profiles p
     where p.id = auth.uid() and coalesce(p.full_name, '') <> ''
       and exists (select 1 from job_members m where m.job_id = p_job and m.user_id = auth.uid())
  ),
  rec as (
    select r.data->>'date' as d, e
      from job_items r
      cross join lateral jsonb_array_elements(coalesce(r.data->'data'->'entries', '[]'::jsonb)) e
     where r.job_id = p_job and r.kind = 'records' and coalesce(r.deleted, false) = false
       and r.data->>'form' = 'havs'
       and coalesce(r.data->>'date', '') >= to_char(current_date - 6, 'YYYY-MM-DD')
  )
  select d, e from rec
   where lower(trim(coalesce(e->>'operative', ''))) in (select nm from names where nm <> '')
  union all
  select l.data->>'date',
         jsonb_build_object('operative', l.data->>'operative', 'tool', l.data->>'tool',
           'magnitude', l.data->'magnitude', 'logId', l.data->>'id',
           'triggerTime', jsonb_build_object('h', ((l.data->>'minutes')::int / 60), 'm', ((l.data->>'minutes')::int % 60)))
    from job_items l
   where l.job_id = p_job and l.kind = 'havslog' and coalesce(l.deleted, false) = false
     and l.data->>'userId' = auth.uid()::text
     and coalesce(l.data->>'date', '') >= to_char(current_date - 6, 'YYYY-MM-DD')
     and not exists (select 1 from rec where rec.e->>'logId' = l.data->>'id');
$function$;
CREATE OR REPLACE FUNCTION public.my_havs_tools(p_job uuid)
 RETURNS TABLE(name text, magnitude numeric)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select distinct on (lower(t.nm)) t.nm, t.mag
    from (
      select case when e->>'tool' = 'Other' then trim(coalesce(e->>'toolOther', '')) else trim(coalesce(e->>'tool', '')) end as nm,
             (e->>'magnitude')::numeric as mag, r.data->>'date' as d
        from job_items r
        cross join lateral jsonb_array_elements(coalesce(r.data->'data'->'entries', '[]'::jsonb)) e
       where r.job_id = p_job and r.kind = 'records' and coalesce(r.deleted, false) = false
         and r.data->>'form' = 'havs'
         and coalesce(e->>'magnitude', '') ~ '^[0-9]+(\.[0-9]+)?$'
    ) t
   where t.nm <> '' and t.nm <> 'Other' and t.mag > 0
     and exists (select 1 from job_members m where m.job_id = p_job and m.user_id = auth.uid())
   order by lower(t.nm), t.d desc;
$function$;
CREATE OR REPLACE FUNCTION public.push_diary_targets(p_job uuid)
 RETURNS TABLE(user_id uuid, name text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if auth.uid() is null or not exists (select 1 from public.job_members m where m.job_id = p_job and m.user_id = auth.uid()) then
    raise exception 'Not on this job' using errcode = '42501';
  end if;
  return query
    select p.id, p.full_name from public.profiles p
      left join public.roles r on r.id = p.role_id
     where p.active and p.company_id = private.my_company_id()
       and r.key in ('contracts_manager', 'qs') and p.id <> auth.uid();
end $function$;
CREATE OR REPLACE FUNCTION public.push_job_managers(p_job uuid)
 RETURNS TABLE(user_id uuid, name text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if auth.uid() is null or not exists (select 1 from public.job_members m where m.job_id = p_job and m.user_id = auth.uid()) then
    raise exception 'Not on this job' using errcode = '42501';
  end if;
  return query
    select p.id, p.full_name from public.job_members m
      join public.profiles p on p.id = m.user_id and p.active
      left join public.roles r on r.id = p.role_id
     where m.job_id = p_job and r.key in ('project_manager', 'site_manager') and p.id <> auth.uid();
end $function$;
CREATE OR REPLACE FUNCTION public.push_briefing_targets(p_job uuid, p_record text, p_people text[] DEFAULT NULL::text[])
 RETURNS TABLE(user_id uuid, person text, name text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_rec jsonb;
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  if not exists (
       select 1 from public.job_members m join public.profiles p on p.id = m.user_id
         left join public.roles r on r.id = p.role_id
        where m.job_id = p_job and m.user_id = auth.uid() and coalesce(r.rank, 0) >= 40)
     and not exists (
       select 1 from public.profiles p left join public.roles r on r.id = p.role_id
        where p.id = auth.uid() and coalesce(r.rank, 0) >= 70) then
    raise exception 'Only a site manager or above on this job can send this' using errcode = '42501';
  end if;
  select i.data into v_rec from public.job_items i
   where i.job_id = p_job and i.kind = 'records' and i.item_id = p_record and not coalesce(i.deleted, false);
  if v_rec is null then return; end if;
  return query
    select distinct pr.id, a->>'id', pr.full_name
      from jsonb_array_elements(coalesce(v_rec->'data'->'attendees', '[]'::jsonb)) a
      join public.job_items l on l.job_id = p_job and l.kind = 'labour' and l.item_id = a->>'id' and not coalesce(l.deleted, false)
      join public.profiles pr on pr.active
       and (coalesce(l.data->>'staffId', '') = pr.id::text
            or (coalesce(pr.full_name, '') <> '' and lower(trim(coalesce(l.data->>'name', ''))) = lower(trim(pr.full_name)))
            or (coalesce(pr.email, '') <> '' and lower(trim(coalesce(l.data->>'email', ''))) = lower(pr.email)))
      join public.job_members m on m.job_id = p_job and m.user_id = pr.id
     where coalesce(a->'sig'->>'src', '') = ''
       and not exists (select 1 from public.job_items s where s.job_id = p_job and s.kind = 'signs'
                        and not coalesce(s.deleted, false) and s.item_id = p_record || ':attendees:' || (a->>'id'))
       and (p_people is null or (a->>'id') = any (p_people))
       and pr.id <> auth.uid();
end $function$;
CREATE OR REPLACE FUNCTION public.push_people_with_phones()
 RETURNS TABLE(user_id uuid, name text, role_name text, phones integer)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if not exists (select 1 from public.profiles p left join public.roles r on r.id = p.role_id
                  where p.id = auth.uid() and coalesce(r.rank, 0) >= 70) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  return query
    select p.id, p.full_name, r.name, count(s.endpoint)::int
      from public.profiles p
      join public.push_subscriptions s on s.user_id = p.id
      left join public.roles r on r.id = p.role_id
     where p.company_id = private.my_company_id() and p.active
     group by p.id, p.full_name, r.name
     order by p.full_name;
end $function$;
CREATE OR REPLACE FUNCTION public.sign_record(p_job uuid, p_record text, p_sig text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_rec    jsonb;
  v_person text;
  v_key    text;
  v_ms     bigint := (extract(epoch from now()) * 1000)::bigint;
begin
  if auth.uid() is null then
    raise exception 'not signed in' using errcode = '42501';
  end if;
  if p_sig is null or length(p_sig) < 20 then
    raise exception 'no signature';
  end if;

  select i.data into v_rec
    from job_items i
   where i.job_id = p_job and i.kind = 'records' and i.item_id = p_record
     and coalesce(i.deleted, false) = false;
  if v_rec is null then
    raise exception 'that sheet has not reached the cloud yet';
  end if;
  if coalesce(v_rec->>'form', '') not in ('briefing', 'toolboxtalk') then
    raise exception 'that form cannot be signed here';
  end if;

  select a->>'id' into v_person
    from jsonb_array_elements(coalesce(v_rec->'data'->'attendees', '[]'::jsonb)) a
   where a->>'id' in (select public.sitehub_my_labour_ids(p_job))
   limit 1;
  if v_person is null then
    raise exception 'you are not on the attendance list' using errcode = '42501';
  end if;

  v_key := p_record || ':attendees:' || v_person;

  insert into job_items (job_id, kind, item_id, data, deleted, client_stamp)
  values (
    p_job, 'signs', v_key,
    jsonb_build_object(
      'id', v_key, 'record', p_record, 'field', 'attendees', 'personId', v_person,
      'userId', auth.uid(), 'createdAt', v_ms,
      'sig', jsonb_build_object('src', p_sig, 'signedAt', v_ms)),
    false, v_ms)
  on conflict (job_id, kind, item_id) do update
     set data = excluded.data,
         deleted = false,
         client_stamp = excluded.client_stamp,
         updated_at = now();
end
$function$;
CREATE OR REPLACE FUNCTION private.job_items_signs_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if new.kind is distinct from 'signs' or auth.uid() is null then
    return new;
  end if;
  -- being removed: allowed for those with Signatures → delete (checked again
  -- by job_items_stamp against their jobs); what was signed is kept
  if new.deleted is true and coalesce(old.deleted, false) is false then
    if not private.can('signatures', 'delete') then
      raise exception 'Only a Site Manager or above can remove a signature' using errcode = '42501';
    end if;
    new.data := old.data;
    return new;
  end if;
  -- put back after removal: Admin only
  if coalesce(old.deleted, false) is true and new.deleted is false then
    if not private.is_admin() then
      raise exception 'A removed signature can''t be put back; sign again instead' using errcode = '42501';
    end if;
    return new;
  end if;
  -- anything else would change a signature that has been given
  if new.data is distinct from old.data or new.deleted is distinct from old.deleted then
    raise exception 'A signature can''t be changed once it''s saved' using errcode = '42501';
  end if;
  return new;
end $function$;
CREATE OR REPLACE FUNCTION public.edit_my_havs(p_job uuid, p_log text, p_tool text DEFAULT NULL::text, p_magnitude numeric DEFAULT NULL::numeric, p_minutes integer DEFAULT NULL::integer, p_delete boolean DEFAULT false)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_ms  bigint := (extract(epoch from now()) * 1000)::bigint;
  v_log job_items;
  r     record;
  v_new jsonb;
begin
  if auth.uid() is null then raise exception 'not signed in' using errcode = '42501'; end if;
  select * into v_log from job_items
   where job_id = p_job and kind = 'havslog' and item_id = p_log and coalesce(deleted, false) = false;
  if v_log.item_id is null then raise exception 'that entry can''t be found — it may have been removed'; end if;
  if v_log.data->>'userId' is distinct from auth.uid()::text then
    raise exception 'you can only change your own entries' using errcode = '42501';
  end if;
  if coalesce(v_log.data->>'date', '') < to_char(current_date - 7, 'YYYY-MM-DD') then
    raise exception 'entries older than a week can''t be changed — ask your site manager';
  end if;

  if p_delete then
    perform set_config('sitehub.rpc_delete', 'on', true);
    update job_items set deleted = true, client_stamp = v_ms, updated_at = now()
     where job_id = p_job and kind = 'havslog' and item_id = p_log;
    for r in select item_id, data from job_items
              where job_id = p_job and kind = 'records' and coalesce(deleted, false) = false
                and data->>'form' = 'havs'
                and exists (select 1 from jsonb_array_elements(coalesce(data->'data'->'entries', '[]'::jsonb)) e where e->>'logId' = p_log)
    loop
      v_new := jsonb_set(r.data, '{data,entries}',
        coalesce((select jsonb_agg(e) from jsonb_array_elements(r.data->'data'->'entries') e where coalesce(e->>'logId', '') <> p_log), '[]'::jsonb));
      v_new := jsonb_set(v_new, '{updatedAt}', to_jsonb(v_ms));
      update job_items set data = v_new, client_stamp = v_ms, updated_at = now()
       where job_id = p_job and kind = 'records' and item_id = r.item_id;
    end loop;
    return 'deleted';
  end if;

  if coalesce(trim(p_tool), '') = '' then raise exception 'pick a tool'; end if;
  if p_magnitude is null or p_magnitude <= 0 or p_magnitude > 60 then raise exception 'that magnitude doesn''t look right'; end if;
  if p_minutes is null or p_minutes < 1 or p_minutes > 720 then raise exception 'enter between 1 minute and 12 hours'; end if;

  update job_items
     set data = data || jsonb_build_object('tool', trim(p_tool), 'magnitude', p_magnitude, 'minutes', p_minutes, 'editedAt', v_ms),
         client_stamp = v_ms, updated_at = now()
   where job_id = p_job and kind = 'havslog' and item_id = p_log;

  for r in select item_id, data from job_items
            where job_id = p_job and kind = 'records' and coalesce(deleted, false) = false
              and data->>'form' = 'havs'
              and exists (select 1 from jsonb_array_elements(coalesce(data->'data'->'entries', '[]'::jsonb)) e where e->>'logId' = p_log)
  loop
    v_new := jsonb_set(r.data, '{data,entries}',
      (select jsonb_agg(case when e->>'logId' = p_log then
          e || jsonb_build_object(
            'tool', case when e->>'tool' = trim(p_tool) then trim(p_tool) else 'Other' end,
            'toolOther', case when e->>'tool' = trim(p_tool) then '' else trim(p_tool) end,
            'magnitude', p_magnitude,
            'triggerTime', jsonb_build_object('h', p_minutes / 60, 'm', p_minutes % 60),
            'editedByOperative', v_ms)
        else e end)
       from jsonb_array_elements(r.data->'data'->'entries') e));
    v_new := jsonb_set(v_new, '{updatedAt}', to_jsonb(v_ms));
    update job_items set data = v_new, client_stamp = v_ms, updated_at = now()
     where job_id = p_job and kind = 'records' and item_id = r.item_id;
  end loop;
  return 'updated';
end
$function$;
CREATE OR REPLACE FUNCTION private.job_items_guard_delete()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  -- SQL Editor, service key, scheduled jobs: no signed-in user, not blocked
  if auth.uid() is null then
    return coalesce(new, old);
  end if;

  -- a row actually removed from the table
  if tg_op = 'DELETE' then
    if not private.is_admin() then
      raise exception 'Only an Admin can delete records' using errcode = '42501';
    end if;
    return old;
  end if;

  -- the app's delete: the row is marked deleted
  if new.deleted is true and coalesce(old.deleted, false) is false then
    if not private.delete_allowed(old.kind, old.data)
       and coalesce(current_setting('sitehub.rpc_delete', true), '') <> 'on' then
      raise exception 'Only an Admin can delete records' using errcode = '42501';
    end if;
    -- keep what was there, so it can be put back
    if new.data is null or new.data = '{}'::jsonb then
      new.data := old.data;
    end if;
  end if;
  return new;
end $function$;
alter function public.log_my_havs(uuid,text,text,numeric,integer) reset timezone;
alter function public.my_havs(uuid) reset timezone;
alter function public.my_sheets_to_sign(uuid) reset timezone;
alter function public.fleet_where(uuid) reset timezone;
alter function public.fleet_take_off_elsewhere(uuid,text) reset timezone;
alter function public.edit_my_havs(uuid,text,text,numeric,integer,boolean) reset timezone;
drop trigger if exists profiles_name_guard on public.profiles;
drop trigger if exists job_items_lock on public.job_items;
drop trigger if exists job_items_defect_close on public.job_items;
drop trigger if exists job_items_ref on public.job_items;
drop policy if exists profiles_select on public.profiles;
create policy profiles_select on public.profiles for select to authenticated using (((id = auth.uid()) OR (company_id = private.my_company_id()) OR private.is_platform_admin()));
drop policy if exists job_items_insert on public.job_items;
create policy job_items_insert on public.job_items for insert to authenticated with check (
CASE
    WHEN (kind = '_counters'::text) THEN private.can('projects'::text, 'view'::text, job_id)
    WHEN (kind = '_meta'::text) THEN private.can('jobs'::text, 'edit'::text, job_id)
    ELSE private.can_item(module, 'create'::text, job_id, created_by)
END);
drop index if exists public.job_items_ref_idx; drop index if exists public.job_items_recent_deletes;
drop function if exists private.job_items_lock(); drop function if exists private.defect_close_guard(); drop function if exists private.job_items_ref();
drop function if exists private.profiles_name_guard(); drop function if exists private.shares_job(uuid); drop function if exists private.on_job(uuid); drop function if exists private.name_key(text);
-- the table rights taken away (truncate, references, trigger) are left off: nothing in SiteHUB uses them
commit;