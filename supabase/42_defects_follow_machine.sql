-- (Applied 15 Dec 2026.) An open defect belongs to the machine, not the job.
-- When a machine from the company plant list (same fleetId) is put on a job,
-- any defect still open on it from another job comes with it: a copy opens on
-- the new job against the new entry, and the old one is marked 'moved'.
create or replace function private.defects_follow_machine()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_fleet text := coalesce(new.data->>'fleetId', '');
  v_job_name text;
  v_ms bigint := (extract(epoch from clock_timestamp()) * 1000)::bigint;
  d record;
  v_new_id text;
begin
  if new.kind <> 'plant' or coalesce(new.deleted, false) or v_fleet = '' then return new; end if;
  if tg_op = 'UPDATE' and coalesce(old.data->>'fleetId', '') = v_fleet and coalesce(old.deleted, false) = false then return new; end if;
  select name into v_job_name from public.jobs where id = new.job_id;
  for d in
    select df.job_id, df.item_id, df.data, oj.name as old_job
      from public.job_items p
      join public.job_items df on df.job_id = p.job_id and df.kind = 'defects' and not coalesce(df.deleted, false)
           and df.data->>'plantId' = p.item_id and df.data->>'status' = 'open'
      join public.jobs oj on oj.id = p.job_id
     where p.kind = 'plant' and p.job_id <> new.job_id and p.company_id = new.company_id
       and coalesce(p.data->>'fleetId', '') = v_fleet
  loop
    v_new_id := 'df_mv_' || new.item_id || '_' || d.item_id;
    insert into public.job_items (job_id, kind, item_id, data, deleted, client_stamp)
    values (new.job_id, 'defects', v_new_id,
      d.data || jsonb_build_object('id', v_new_id, 'plantId', new.item_id, 'job', v_job_name,
        'carriedFrom', d.old_job, 'carriedFromId', d.item_id, 'updatedAt', v_ms), false, v_ms)
    on conflict (job_id, kind, item_id) do nothing;
    update public.job_items
       set data = data || jsonb_build_object('status', 'moved', 'movedTo', v_job_name, 'movedAt', v_ms, 'updatedAt', v_ms),
           client_stamp = v_ms
     where job_id = d.job_id and kind = 'defects' and item_id = d.item_id;
  end loop;
  return new;
end $$;
drop trigger if exists job_items_defects_follow on public.job_items;
create trigger job_items_defects_follow
  after insert or update of data, deleted on public.job_items
  for each row when (new.kind = 'plant')
  execute function private.defects_follow_machine();
