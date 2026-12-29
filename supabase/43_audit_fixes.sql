-- 43_audit_fixes.sql — SiteHUB audit, 29 Dec 2026
-- Tested on a copy of the database with made-up accounts for every role before going live.
-- Changes rules only. No record, photo or person is altered or removed.
-- To undo: 43_audit_fixes_undo.sql puts every function, trigger and policy back as it was.

begin;

-- 1. Switched-off accounts ------------------------------------------------------
-- Several functions only checked "is this person on the job", so someone whose access
-- had been switched off could still sign, read briefings, log HAVs and add photos.
create or replace function private.on_job(p_job uuid)
 returns boolean language sql stable security definer set search_path to ''
as $function$
  select exists (select 1 from public.job_members m
    join public.profiles p on p.id = m.user_id and p.active
    join public.jobs j on j.id = m.job_id and j.company_id = p.company_id and j.status <> 'deleted'
   where m.job_id = p_job and m.user_id = auth.uid())
$function$;
grant execute on function private.on_job(uuid) to authenticated;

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
     and private.on_job(p_job)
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
  if not private.on_job(p_job) then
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
    jsonb_build_object('id', v_id, 'date', to_char(now() at time zone 'Europe/London', 'YYYY-MM-DD'),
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
       and private.on_job(p_job)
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
     and private.on_job(p_job)
   order by lower(t.nm), t.d desc;
$function$;

CREATE OR REPLACE FUNCTION public.push_diary_targets(p_job uuid)
 RETURNS TABLE(user_id uuid, name text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if auth.uid() is null or not private.on_job(p_job) then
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
  if auth.uid() is null or not private.on_job(p_job) then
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
       select 1 from public.job_members m join public.profiles p on p.id = m.user_id and p.active
         left join public.roles r on r.id = p.role_id
        where m.job_id = p_job and m.user_id = auth.uid() and coalesce(r.rank, 0) >= 40)
     and not exists (
       select 1 from public.profiles p left join public.roles r on r.id = p.role_id
        where p.id = auth.uid() and p.active and p.company_id = private.job_company(p_job) and coalesce(r.rank, 0) >= 70) then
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
                  where p.id = auth.uid() and p.active and coalesce(r.rank, 0) >= 70) then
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

-- 2. Signatures ----------------------------------------------------------------
-- a) must be a picture (as RAMS signing already required), b) a person can sign again
-- after a manager takes their signature off (this always failed before)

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
  if p_sig is null or length(p_sig) > 400000 or not (
       p_sig ~ '^data:image/(png|jpeg);base64,[A-Za-z0-9+/=]+$'
    or p_sig ~ ('^sbimg:' || private.my_company_id()::text || '/' || p_job::text || '/[0-9a-f]{16,64}\.(png|jpe?g)$')) then
    raise exception 'That signature couldn''t be read — try again';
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

  perform set_config('sitehub.rpc_sign', 'on', true);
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
       p_sig ~ '^data:image/(png|jpeg);base64,[A-Za-z0-9+/=]+$'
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
    if not private.is_admin() and coalesce(current_setting('sitehub.rpc_sign', true), '') <> 'on' then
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

-- c) nobody can put a signature or a HAVs log in directly, only through the signing and
-- logging functions, which check who they are (an operative could add one for a colleague)
drop policy if exists job_items_insert on public.job_items;
create policy job_items_insert on public.job_items for insert to authenticated with check (
  case
    when kind in ('signs', 'havslog') then false
    when kind = '_counters' then private.can('projects', 'view', job_id)
    when kind = '_meta' then private.can('jobs', 'edit', job_id)
    else private.can_item(module, 'create', job_id, created_by)
  end);

-- 3. Names ---------------------------------------------------------------------
-- Signing matches people to the labour list by name when they aren't linked, so nobody
-- may take a colleague's name (that let one operative sign, and see HAVs, as another).
create or replace function private.name_key(p text) returns text language sql immutable set search_path to ''
as $function$ select lower(btrim(regexp_replace(coalesce(p, ''), '\s+', ' ', 'g'))) $function$;
create or replace function private.profiles_name_guard()
 returns trigger language plpgsql security definer set search_path to ''
as $function$
declare v_new text := private.name_key(new.full_name); v_rank int;
begin
  if auth.uid() is null or v_new = private.name_key(old.full_name) then return new; end if;
  if v_new = '' then raise exception 'Add your name' using errcode = '22023'; end if;
  select coalesce(r.rank, 0) into v_rank from public.roles r where r.id = old.role_id;
  if old.joined_at is not null and coalesce(v_rank, 0) < 50 then
    raise exception 'Ask your project manager to change your name' using errcode = '42501';
  end if;
  -- the name they were invited under is always theirs to use
  if v_new = (select private.name_key(i.full_name) from public.invitations i where lower(i.email) = lower(old.email)) then return new; end if;
  if exists (select 1 from public.profiles p where p.company_id = old.company_id and p.id <> old.id and private.name_key(p.full_name) = v_new)
     or exists (select 1 from public.job_items l where l.company_id = old.company_id and l.kind = 'labour' and not l.deleted
                 and private.name_key(l.data->>'name') = v_new and coalesce(l.data->>'staffId', '') <> old.id::text) then
    raise exception 'Someone else here already has that name' using errcode = '42501';
  end if;
  return new;
end $function$;
drop trigger if exists profiles_name_guard on public.profiles;
create trigger profiles_name_guard before update of full_name on public.profiles for each row execute function private.profiles_name_guard();

-- 4. Signed-off records can't be changed ---------------------------------------
-- The app stopped offering it, but the database still allowed it. The one exception is an
-- operative's HAVs entry arriving after sign-off: it is added at the end, marked late, and
-- what was signed stays exactly as it was.
create or replace function private.job_items_lock()
 returns trigger language plpgsql security definer set search_path to ''
as $function$
declare k text; n int; v_old jsonb; v_new jsonb;
begin
  if auth.uid() is null or coalesce(current_setting('sitehub.rpc_delete', true), '') = 'on' then return new; end if;
  if coalesce(old.deleted, false) or coalesce(new.deleted, false) then return new; end if;
  if old.kind = 'records' and coalesce(old.data->>'status', '') = 'submitted' then
    -- the reference stays as the office has it
    if new.data->>'ref' is distinct from old.data->>'ref' then new.data := jsonb_set(new.data, '{ref}', coalesce(old.data->'ref', 'null'::jsonb)); end if;
    foreach k in array array['form', 'date', 'status', 'plantId', 'excRef', 'by', 'byEmail', 'submittedAt'] loop
      if new.data->>k is distinct from old.data->>k then
        raise exception 'This has been signed off, so it can''t be changed' using errcode = '42501';
      end if;
    end loop;
    if new.data->'data' is distinct from old.data->'data' then
      v_old := coalesce(old.data->'data'->'entries', '[]'::jsonb); v_new := coalesce(new.data->'data'->'entries', '[]'::jsonb);
      n := jsonb_array_length(v_old);
      if coalesce(old.data->>'form', '') = 'havs' and jsonb_typeof(v_new) = 'array'
         and (new.data->'data') - 'entries' = (old.data->'data') - 'entries'
         and coalesce((select jsonb_agg(e order by i) from jsonb_array_elements(v_new) with ordinality x(e, i) where i <= n), '[]'::jsonb) = v_old
         and not exists (select 1 from jsonb_array_elements(v_new) with ordinality x(e, i)
                          where i > n and (coalesce(e->>'logId', '') = '' or coalesce(e->>'late', '') <> 'true')) then
        return new;
      end if;
      raise exception 'This has been signed off, so it can''t be changed' using errcode = '42501';
    end if;
  elsif old.kind = 'vos' and coalesce(old.data->>'status', '') = 'signed' then
    if (new.data - array['updatedAt', 'synced', 'filed', 'filedAt', 'job']) is distinct from (old.data - array['updatedAt', 'synced', 'filed', 'filedAt', 'job']) then
      raise exception 'This sheet has been signed by the client, so it can''t be changed' using errcode = '42501';
    end if;
  end if;
  return new;
end $function$;
drop trigger if exists job_items_lock on public.job_items;
create trigger job_items_lock before update on public.job_items for each row execute function private.job_items_lock();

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
  if coalesce(v_log.data->>'date', '') < to_char((now() at time zone 'Europe/London')::date - 7, 'YYYY-MM-DD') then
    raise exception 'entries older than a week can''t be changed — ask your site manager';
  end if;

  if exists (select 1 from job_items r2 where r2.job_id = p_job and r2.kind = 'records' and coalesce(r2.deleted, false) = false
              and r2.data->>'form' = 'havs' and r2.data->>'status' = 'submitted'
              and exists (select 1 from jsonb_array_elements(coalesce(r2.data->'data'->'entries', '[]'::jsonb)) e where e->>'logId' = p_log)) then
    raise exception 'that day''s HAVs sheet has been signed off — ask your site manager';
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

-- 5. Defects: an operative reports one fixed, a site manager or above signs it off -----
create or replace function private.defect_close_guard()
 returns trigger language plpgsql security definer set search_path to ''
as $function$
declare v_ref text;
begin
  if new.kind <> 'defects' then return new; end if;
  if auth.uid() is not null and new.data->>'status' = 'closed' and private.my_rank() < 40
     and (tg_op = 'INSERT' or old.data->>'status' is distinct from 'closed') then
    raise exception 'A site manager or project manager signs a defect off' using errcode = '42501';
  end if;
  -- keep pointing at the check it came from, if that check was given a new number
  if coalesce(new.data->>'checkId', '') <> '' then
    select data->>'ref' into v_ref from public.job_items where job_id = new.job_id and kind = 'records' and item_id = new.data->>'checkId';
    if v_ref is not null and v_ref is distinct from new.data->>'checkRef' then new.data := jsonb_set(new.data, '{checkRef}', to_jsonb(v_ref)); end if;
  end if;
  return new;
end $function$;
drop trigger if exists job_items_defect_close on public.job_items;
create trigger job_items_defect_close before insert or update on public.job_items for each row when (new.kind = 'defects') execute function private.defect_close_guard();

-- 6. One reference, one record -------------------------------------------------
-- Phones number their own forms, so two working at once gave out the same number.
-- The office now gives the second one the next free number.
create or replace function private.job_items_ref()
 returns trigger language plpgsql security definer set search_path to ''
as $function$
declare v_ref text := new.data->>'ref'; v_co uuid; v_pre text; v_n int; v_w int;
begin
  if coalesce(new.deleted, false) or coalesce(new.data->>'status', '') <> 'submitted' or v_ref is null or v_ref !~ '^[A-Z]{1,6}-\d{1,8}$' then return new; end if;
  if tg_op = 'UPDATE' and old.data->>'ref' is not distinct from v_ref then return new; end if;
  if tg_op = 'INSERT' and exists (select 1 from public.job_items where job_id = new.job_id and kind = 'records' and item_id = new.item_id) then return new; end if;
  select company_id into v_co from public.jobs where id = new.job_id;
  v_pre := split_part(v_ref, '-', 1); v_w := length(split_part(v_ref, '-', 2));
  perform pg_advisory_xact_lock(hashtext(v_co::text || ':' || v_pre));
  if exists (select 1 from public.job_items where company_id = v_co and kind = 'records' and data->>'ref' = v_ref
               and (job_id, item_id) <> (new.job_id, new.item_id)) then
    select max(split_part(data->>'ref', '-', 2)::int) + 1 into v_n from public.job_items
     where company_id = v_co and kind = 'records' and data->>'ref' ~ ('^' || v_pre || '-\d{1,8}$');
    new.data := jsonb_set(new.data, '{ref}', to_jsonb(v_pre || '-' || lpad(v_n::text, greatest(v_w, length(v_n::text)), '0')));
  end if;
  return new;
end $function$;
drop trigger if exists job_items_ref on public.job_items;
create trigger job_items_ref before insert or update on public.job_items for each row when (new.kind = 'records') execute function private.job_items_ref();
create index if not exists job_items_ref_idx on public.job_items (company_id, (data->>'ref')) where kind = 'records';

-- 7. A brake on mass deletes ----------------------------------------------------
-- Renaming a job made phones mark its records deleted in bulk. The app is fixed too, but
-- no phone, old or new, can now take off more than 20 items in 10 minutes. Deleting a
-- whole job in the console isn't affected.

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
    if left(old.kind, 1) <> '_' and coalesce(current_setting('sitehub.rpc_delete', true), '') <> 'on'
       and (select count(*) from public.job_items x where x.updated_by = auth.uid() and x.deleted
             and x.updated_at > clock_timestamp() - interval '10 minutes') >= 20 then
      raise exception 'Too many things deleted at once, so SiteHUB has stopped to be safe. Wait 10 minutes or ask the office.' using errcode = '42501';
    end if;
    -- keep what was there, so it can be put back
    if new.data is null or new.data = '{}'::jsonb then
      new.data := old.data;
    end if;
  end if;
  return new;
end $function$;

create index if not exists job_items_recent_deletes on public.job_items (updated_by, updated_at) where deleted;

-- 8. Who can see colleagues' email and phone -------------------------------------
-- Everyone could read every profile. Now it follows the Team permission: operatives and
-- others see themselves; managers see who they could already see on the Team screen.
create or replace function private.shares_job(p_user uuid)
 returns boolean language sql stable security definer set search_path to ''
as $function$
  select exists (select 1 from public.job_members a join public.job_members b on a.job_id = b.job_id where a.user_id = auth.uid() and b.user_id = p_user)
$function$;
grant execute on function private.shares_job(uuid) to authenticated;
drop policy if exists profiles_select on public.profiles;
create policy profiles_select on public.profiles for select to authenticated using (
  id = (select auth.uid())
  or (select private.is_platform_admin())
  or (company_id = (select private.my_company_id()) and (select private.perm_scope('team', 'view')) = 'all')
  or (company_id = (select private.my_company_id()) and (select private.perm_scope('team', 'view')) = 'allocated'
      and private.shares_job(id)));

-- 9. UK dates --------------------------------------------------------------------
-- The database runs on UTC, so between midnight and 1am in summer "today" was yesterday.

alter function public.log_my_havs(uuid,text,text,numeric,integer) set timezone to 'Europe/London';
alter function public.my_havs(uuid) set timezone to 'Europe/London';
alter function public.my_sheets_to_sign(uuid) set timezone to 'Europe/London';
alter function public.fleet_where(uuid) set timezone to 'Europe/London';
alter function public.fleet_take_off_elsewhere(uuid,text) set timezone to 'Europe/London';
alter function public.edit_my_havs(uuid,text,text,numeric,integer,boolean) set timezone to 'Europe/London';

-- 10. Rights nobody needs ---------------------------------------------------------

revoke truncate, references, trigger on public.platform_admins from anon, authenticated;
revoke truncate, references, trigger on public.profiles from anon, authenticated;
revoke truncate, references, trigger on public.companies from anon, authenticated;
revoke truncate, references, trigger on public.roles from anon, authenticated;
revoke truncate, references, trigger on public.invitations from anon, authenticated;
revoke truncate, references, trigger on public.jobs from anon, authenticated;
revoke truncate, references, trigger on public.job_members from anon, authenticated;
revoke truncate, references, trigger on public.job_items from anon, authenticated;
revoke truncate, references, trigger on public.tbt_library from anon, authenticated;
revoke truncate, references, trigger on public.permission_modules from anon, authenticated;
revoke truncate, references, trigger on public.item_kind_modules from anon, authenticated;
revoke truncate, references, trigger on public.role_permissions from anon, authenticated;
revoke truncate, references, trigger on public.user_permission_overrides from anon, authenticated;
revoke truncate, references, trigger on public.audit_log from anon, authenticated;
revoke truncate, references, trigger on public.fleet_items from anon, authenticated;
revoke truncate, references, trigger on public.havs_tools from anon, authenticated;
revoke truncate, references, trigger on public.workers from anon, authenticated;
revoke truncate, references, trigger on public.record_versions from anon, authenticated;
revoke truncate, references, trigger on public.push_subscriptions from anon, authenticated;
revoke truncate, references, trigger on public.invite_links from anon, authenticated;
revoke truncate, references, trigger on public.user_activity from anon, authenticated;
revoke truncate, references, trigger on public.push_rules from anon, authenticated;
revoke truncate, references, trigger on public.push_sent from anon, authenticated;

commit;