-- =====================================================================
-- Task Queue — Supabase schema
-- Paste this into the Supabase SQL editor and run it.
-- =====================================================================
--
-- Tables:
--   queue_entries           main queue
--
-- Security model (NO AUTH):
--   * anyone can SELECT entries (status <> 'hidden') and INSERT new ones
--   * UPDATE / DELETE are blocked by RLS — only the SECURITY DEFINER
--     functions below can mutate rows (after they verify the password /
--     the caller-supplied edit_token)
--   * edit_token is the only secret protecting a user's own booking
--   * admin_* functions require p_pwd to match APP_ADMIN_PASSWORD below
--
-- IMPORTANT: change the password constant in the function body before
-- using in any environment that is reachable by other people. Keep it
-- in sync with the VITE_ADMIN_PASSWORD env var in the front-end.
-- =====================================================================

-- 1. Extensions ---------------------------------------------------------
create extension if not exists "pgcrypto";

-- 2. Table --------------------------------------------------------------
create table if not exists public.queue_entries (
  id                  uuid primary key default gen_random_uuid(),
  created_at          timestamptz not null default now(),
  name                text not null check (char_length(name) between 1 and 60),
  task_description    text not null check (char_length(task_description) between 1 and 280),
  dedication          text,
  looking_for_duet    boolean not null default false,
  available_for_duet  boolean not null default false,
  status              text not null default 'waiting'
                      check (status in ('waiting','current','done','hidden')),
  edit_token          text not null unique
                      check (char_length(edit_token) between 4 and 32),
  position            integer
);

-- 3. Indexes ------------------------------------------------------------
create index if not exists queue_entries_status_idx
  on public.queue_entries (status);
create index if not exists queue_entries_position_idx
  on public.queue_entries (position);
create index if not exists queue_entries_created_idx
  on public.queue_entries (created_at);

-- 4. Position auto-assign on insert -------------------------------------
create or replace function public.queue_entries_set_position()
returns trigger
language plpgsql
as $$
begin
  if new.position is null then
    select coalesce(max(position), 0) + 1
      into new.position
      from public.queue_entries;
  end if;
  return new;
end;
$$;

drop trigger if exists queue_entries_set_position_trg on public.queue_entries;
create trigger queue_entries_set_position_trg
before insert on public.queue_entries
for each row execute function public.queue_entries_set_position();

-- 5. Realtime -----------------------------------------------------------
-- Add the table to the supabase_realtime publication so the JS client
-- receives INSERT/UPDATE/DELETE events.
alter publication supabase_realtime add table public.queue_entries;

-- 6. Row Level Security -------------------------------------------------
alter table public.queue_entries enable row level security;

-- public read of everything except 'hidden'
drop policy if exists "queue_select_public" on public.queue_entries;
create policy "queue_select_public"
  on public.queue_entries
  for select
  to anon, authenticated
  using (status <> 'hidden');

-- anyone can insert (the trigger validates the row shape)
drop policy if exists "queue_insert_public" on public.queue_entries;
create policy "queue_insert_public"
  on public.queue_entries
  for insert
  to anon, authenticated
  with check (true);

-- NO update / delete policies — direct mutations are blocked.
-- Use the RPC functions below (user_update / user_delete / admin_*).

-- 7. User-facing RPCs (edit_token = bearer credential) ------------------
create or replace function public.user_update_entry(
  p_token text,
  p_name  text,
  p_desc  text,
  p_looking boolean,
  p_available boolean
)
returns public.queue_entries
language plpgsql
security definer
set search_path = public
as $$
declare
  v_row public.queue_entries;
begin
  update public.queue_entries
     set name = p_name,
         task_description = p_desc,
         looking_for_duet = coalesce(p_looking, false),
         available_for_duet = coalesce(p_available, false)
   where edit_token = p_token
  returning * into v_row;

  if v_row.id is null then
    raise exception 'invalid_token';
  end if;
  return v_row;
end;
$$;

create or replace function public.user_delete_entry(p_token text)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_count int;
begin
  delete from public.queue_entries where edit_token = p_token;
  get diagnostics v_count = row_count;
  if v_count = 0 then raise exception 'invalid_token'; end if;
end;
$$;

revoke all on function public.user_update_entry(text, text, text, boolean, boolean) from public;
revoke all on function public.user_delete_entry(text) from public;
grant execute on function public.user_update_entry(text, text, text, boolean, boolean) to anon, authenticated;
grant execute on function public.user_delete_entry(text) to anon, authenticated;

-- 8. Admin RPCs ---------------------------------------------------------
--
-- The single source of truth for the admin password is the constant
-- inside check_admin(). Change it here AND in VITE_ADMIN_PASSWORD.
--
create or replace function public.check_admin(p_pwd text)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  -- CHANGE ME before going live.
  if p_pwd is null or p_pwd <> 'changeme' then
    raise exception 'forbidden';
  end if;
end;
$$;

create or replace function public.admin_set_status(
  p_pwd text, p_id uuid, p_status text
)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  perform public.check_admin(p_pwd);
  if p_status not in ('waiting','current','done','hidden') then
    raise exception 'invalid_status';
  end if;
  update public.queue_entries set status = p_status where id = p_id;
end;
$$;

create or replace function public.admin_delete_entry(p_pwd text, p_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  perform public.check_admin(p_pwd);
  delete from public.queue_entries where id = p_id;
end;
$$;

create or replace function public.admin_update_entry(
  p_pwd text, p_id uuid,
  p_name text, p_desc text,
  p_looking boolean, p_available boolean
)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  perform public.check_admin(p_pwd);
  update public.queue_entries
     set name = p_name,
         task_description = p_desc,
         looking_for_duet = coalesce(p_looking, looking_for_duet),
         available_for_duet = coalesce(p_available, available_for_duet)
   where id = p_id;
end;
$$;

-- Swap the position of p_id with the adjacent row (in the same order
-- used by the public list). p_direction must be 'up' or 'down'.
create or replace function public.admin_move_entry(
  p_pwd text, p_id uuid, p_direction text
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_pos  int;
  v_other_id  uuid;
  v_other_pos int;
begin
  perform public.check_admin(p_pwd);
  select position into v_pos from public.queue_entries where id = p_id;
  if v_pos is null then return; end if;

  if p_direction = 'up' then
    select id, position
      into v_other_id, v_other_pos
      from public.queue_entries
     where position < v_pos
     order by position desc
     limit 1;
  elsif p_direction = 'down' then
    select id, position
      into v_other_id, v_other_pos
      from public.queue_entries
     where position > v_pos
     order by position asc
     limit 1;
  else
    raise exception 'invalid_direction';
  end if;

  if v_other_id is null then return; end if;

  -- Two-step swap to respect any future unique constraint on position.
  update public.queue_entries set position = -1 where id = p_id;
  update public.queue_entries set position = v_pos where id = v_other_id;
  update public.queue_entries set position = v_other_pos where id = p_id;
end;
$$;

-- Mark the current 'current' entry as 'done' and promote the next
-- 'waiting' entry to 'current'.
create or replace function public.admin_call_next(p_pwd text)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_next uuid;
begin
  perform public.check_admin(p_pwd);

  update public.queue_entries
     set status = 'done'
   where status = 'current';

  select id into v_next
    from public.queue_entries
   where status = 'waiting'
   order by position asc nulls last, created_at asc
   limit 1;

  if v_next is not null then
    update public.queue_entries set status = 'current' where id = v_next;
  end if;
end;
$$;

revoke all on function public.admin_set_status(text, uuid, text)       from public;
revoke all on function public.admin_delete_entry(text, uuid)           from public;
revoke all on function public.admin_update_entry(text, uuid, text, text, boolean, boolean) from public;
revoke all on function public.admin_move_entry(text, uuid, text)       from public;
revoke all on function public.admin_call_next(text)                    from public;

grant execute on function public.admin_set_status(text, uuid, text)       to anon, authenticated;
grant execute on function public.admin_delete_entry(text, uuid)           to anon, authenticated;
grant execute on function public.admin_update_entry(text, uuid, text, text, boolean, boolean) to anon, authenticated;
grant execute on function public.admin_move_entry(text, uuid, text)       to anon, authenticated;
grant execute on function public.admin_call_next(text)                    to anon, authenticated;
