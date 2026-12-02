-- 30_progress_photos.sql
-- Anyone on a job, operatives included, can add progress photos.
--
-- Managers' photos sync like everything else. Operatives can't write to the
-- job directly, so their phone hands each photo to this function, which checks
-- they're on the job and files it as a progress photo (kind 'progress'). They
-- all show together on the job's Project photos page.
--
-- Run once: Supabase > SQL Editor > New query > paste all of this > Run.
-- Safe to run again. (Updated 2 Dec: if you ran an earlier copy, run this one too.)

drop function if exists public.add_progress_photo(uuid, text, bigint, text);

create or replace function public.add_progress_photo(p_job uuid, p_src text, p_taken bigint, p_caption text default '', p_bare boolean default false)
returns text
language plpgsql
security definer
set search_path = public
as $$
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
$$;
revoke all on function public.add_progress_photo(uuid, text, bigint, text, boolean) from public;
grant execute on function public.add_progress_photo(uuid, text, bigint, text, boolean) to authenticated;

-- Managers' own progress photos sync as kind 'progress'. File them under the
-- site diary permission so anyone who can write the diary can add them.
do $$
begin
  if not exists (select 1 from item_kind_modules where kind = 'progress') then
    insert into item_kind_modules (kind, form, module) values ('progress', '*', 'site_diary');
  end if;
exception when others then
  raise notice 'item_kind_modules not updated (%): progress photos fall back to the default', sqlerrm;
end
$$;
