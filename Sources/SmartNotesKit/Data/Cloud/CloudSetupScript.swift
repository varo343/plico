// Generated from supabase/schema.sql (CloudSetupScriptTests keeps them the same):
// Settings ▸ Integrations ▸ Supabase copies it, so setting up a project needs no file from Plico's folder.

enum CloudSetupScript {
    static let sql = #"""
-- Plico Cloud: shared notes, the people they're shared with, presence.
-- Run once in the Supabase dashboard ▸ SQL Editor (it can be run again: every
-- statement replaces what it creates). See docs/SHARING.md.
--
-- Who can see what is decided here, by row-level security, never by the app:
-- the publishable key every copy of Plico carries opens nothing by itself.

-- People ------------------------------------------------------------------

create table if not exists public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  email text not null,
  display_name text not null default '',
  created_at timestamptz not null default now()
);
create unique index if not exists profiles_email on public.profiles (lower(email));
alter table public.profiles enable row level security;

-- Notes -------------------------------------------------------------------

create table if not exists public.shared_notes (
  id uuid primary key,
  owner_id uuid not null default auth.uid() references public.profiles (id) on delete cascade,
  title text not null default '',
  -- The note as Plico's NoteDocument JSON: pictures by ID (in Storage).
  document jsonb not null,
  version bigint not null default 1,
  updated_at timestamptz not null default now(),
  updated_by uuid default auth.uid() references public.profiles (id) on delete set null,
  created_at timestamptz not null default now()
);
alter table public.shared_notes enable row level security;

create table if not exists public.note_members (
  note_id uuid not null references public.shared_notes (id) on delete cascade,
  user_id uuid not null references public.profiles (id) on delete cascade,
  added_by uuid references public.profiles (id) on delete set null,
  added_at timestamptz not null default now(),
  primary key (note_id, user_id)
);
create index if not exists note_members_user on public.note_members (user_id);
alter table public.note_members enable row level security;

-- Invitations for people without an account yet: they become members when
-- they sign up with that email.
create table if not exists public.note_invites (
  note_id uuid not null references public.shared_notes (id) on delete cascade,
  email text not null,
  invited_by uuid references public.profiles (id) on delete set null,
  created_at timestamptz not null default now(),
  primary key (note_id, email)
);
create index if not exists note_invites_email on public.note_invites (email);
alter table public.note_invites enable row level security;

-- Access checks -----------------------------------------------------------
-- Security definer so the policies below can ask without recursing into
-- each other's row-level security.

create or replace function public.is_note_owner(p_note uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from shared_notes where id = p_note and owner_id = auth.uid())
$$;

create or replace function public.is_note_member(p_note uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from note_members where note_id = p_note and user_id = auth.uid())
$$;

create or replace function public.can_open_note(p_note uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_note_owner(p_note) or public.is_note_member(p_note)
$$;

-- Two people see each other's profile when they share a note.
create or replace function public.shares_a_note_with(p_user uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from shared_notes n
    where public.can_open_note(n.id)
      and (n.owner_id = p_user or exists (select 1 from note_members m where m.note_id = n.id and m.user_id = p_user))
  )
$$;

-- "<note id>/<picture id>" in Storage, or "note:<note id>" for Realtime.
create or replace function public.can_open_note_named(p_name text, p_prefix text default '') returns boolean
language plpgsql stable security definer set search_path = public as $$
declare
  v_id text := split_part(substr(p_name, length(p_prefix) + 1), '/', 1);
begin
  if left(p_name, length(p_prefix)) <> p_prefix
     or v_id !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
    return false;
  end if;
  return public.can_open_note(v_id::uuid);
end
$$;

-- Policies ----------------------------------------------------------------

drop policy if exists profiles_select on public.profiles;
create policy profiles_select on public.profiles for select to authenticated
  using (id = auth.uid() or public.shares_a_note_with(id));
drop policy if exists profiles_update on public.profiles;
create policy profiles_update on public.profiles for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());

-- owner_id is read from the row itself: a note just inserted isn't visible
-- yet to a function querying the table in the same statement.
drop policy if exists notes_select on public.shared_notes;
create policy notes_select on public.shared_notes for select to authenticated
  using (owner_id = auth.uid() or public.is_note_member(id));
drop policy if exists notes_insert on public.shared_notes;
create policy notes_insert on public.shared_notes for insert to authenticated
  with check (owner_id = auth.uid() and updated_by = auth.uid() and version = 1);
-- Changes go through save_note (it checks the version); only the owner deletes.
drop policy if exists notes_delete on public.shared_notes;
create policy notes_delete on public.shared_notes for delete to authenticated
  using (owner_id = auth.uid());

drop policy if exists members_select on public.note_members;
create policy members_select on public.note_members for select to authenticated
  using (public.can_open_note(note_id));

drop policy if exists invites_select on public.note_invites;
create policy invites_select on public.note_invites for select to authenticated
  using (public.can_open_note(note_id));

-- Functions the app calls -------------------------------------------------

-- Saves a new version made from p_base_version. Someone else saved first:
-- HTTP 409 ("version conflict"), and the app merges and tries again.
create or replace function public.save_note(p_note uuid, p_title text, p_document jsonb, p_base_version bigint)
returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_version bigint;
begin
  if not public.can_open_note(p_note) then
    raise exception 'not allowed' using errcode = 'PT403';
  end if;
  update shared_notes
     set title = p_title, document = p_document, version = shared_notes.version + 1,
         updated_at = now(), updated_by = auth.uid()
   where id = p_note and shared_notes.version = p_base_version
  returning shared_notes.version into v_version;
  if v_version is null then
    raise exception 'version conflict' using errcode = 'PT409';
  end if;
  return v_version;
end
$$;

-- Shares a note with someone: a member if they have an account, otherwise
-- an invitation. Anyone in the note can invite.
create or replace function public.share_note(p_note uuid, p_email text)
returns text
language plpgsql security definer set search_path = public as $$
declare
  v_email text := lower(trim(p_email));
  v_user uuid;
begin
  if not public.can_open_note(p_note) then
    raise exception 'not allowed' using errcode = 'PT403';
  end if;
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'That isn''t an email address.' using errcode = 'PT400';
  end if;
  select id into v_user from profiles where lower(email) = v_email;
  if v_user = auth.uid() or v_user = (select owner_id from shared_notes where id = p_note) then
    raise exception 'They already have this note.' using errcode = 'PT400';
  end if;
  if v_user is not null then
    insert into note_members (note_id, user_id, added_by) values (p_note, v_user, auth.uid())
    on conflict do nothing;
    return 'member';
  end if;
  insert into note_invites (note_id, email, invited_by) values (p_note, v_email, auth.uid())
  on conflict do nothing;
  return 'invited';
end
$$;

-- The owner takes someone (or an invitation) off a note; with neither given,
-- the person calling leaves it.
create or replace function public.unshare_note(p_note uuid, p_user uuid default null, p_email text default null)
returns void
language plpgsql security definer set search_path = public as $$
begin
  if p_user is null and p_email is null then
    delete from note_members where note_id = p_note and user_id = auth.uid();
    return;
  end if;
  if not public.is_note_owner(p_note) and p_user is distinct from auth.uid() then
    raise exception 'Only the owner can take people off a note.' using errcode = 'PT403';
  end if;
  if p_user is not null then
    delete from note_members where note_id = p_note and user_id = p_user;
  end if;
  if p_email is not null then
    delete from note_invites where note_id = p_note and email = lower(trim(p_email));
  end if;
end
$$;

-- Only the app's own calls: the functions above, not raw writes.
revoke insert, update, delete on public.note_members, public.note_invites from anon, authenticated;
-- A profile's email is the account's: changing it would catch invitations meant for someone else.
revoke insert, update, delete on public.profiles from anon, authenticated;
grant update (display_name) on public.profiles to authenticated;
revoke update on public.shared_notes from anon, authenticated;
revoke execute on function public.save_note(uuid, text, jsonb, bigint) from anon;
revoke execute on function public.share_note(uuid, text) from anon;
revoke execute on function public.unshare_note(uuid, uuid, text) from anon;

-- New accounts ------------------------------------------------------------

create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into profiles (id, email, display_name)
  values (new.id, lower(new.email),
          coalesce(nullif(trim(new.raw_user_meta_data ->> 'display_name'), ''), split_part(new.email, '@', 1)))
  on conflict (id) do nothing;
  -- Notes shared with this email before the account existed.
  insert into note_members (note_id, user_id, added_by)
  select note_id, new.id, invited_by from note_invites where email = lower(new.email)
  on conflict do nothing;
  delete from note_invites where email = lower(new.email);
  return new;
end
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- Pictures ----------------------------------------------------------------
-- Private bucket; a note's pictures are under "<note id>/".

insert into storage.buckets (id, name, public) values ('note-images', 'note-images', false)
on conflict (id) do nothing;

drop policy if exists "Plico note pictures read" on storage.objects;
create policy "Plico note pictures read" on storage.objects for select to authenticated
  using (bucket_id = 'note-images' and public.can_open_note_named(name));
drop policy if exists "Plico note pictures add" on storage.objects;
create policy "Plico note pictures add" on storage.objects for insert to authenticated
  with check (bucket_id = 'note-images' and public.can_open_note_named(name));
drop policy if exists "Plico note pictures replace" on storage.objects;
create policy "Plico note pictures replace" on storage.objects for update to authenticated
  using (bucket_id = 'note-images' and public.can_open_note_named(name));

-- Presence ----------------------------------------------------------------
-- Private Realtime channels "note:<id>": only the note's people join, see
-- who's there and hear that someone saved.

drop policy if exists "Plico note channels receive" on realtime.messages;
create policy "Plico note channels receive" on realtime.messages for select to authenticated
  using (public.can_open_note_named((select realtime.topic()), 'note:'));
drop policy if exists "Plico note channels send" on realtime.messages;
create policy "Plico note channels send" on realtime.messages for insert to authenticated
  with check (public.can_open_note_named((select realtime.topic()), 'note:'));
"""#
}
