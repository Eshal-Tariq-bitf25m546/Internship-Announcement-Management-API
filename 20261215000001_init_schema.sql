-- =====================================================================
-- Migration 1: schema (enums, profiles, announcements, triggers, indexes)
-- =====================================================================

-- ---------- Enums ----------
create type public.app_role              as enum ('intern', 'admin');
create type public.announcement_status   as enum ('draft', 'published', 'archived');
-- Declared low -> urgent so ORDER BY priority DESC returns urgent first.
create type public.announcement_priority as enum ('low', 'normal', 'high', 'urgent');

-- ---------- Profiles (role storage) ----------
create table public.profiles (
  id         uuid primary key references auth.users (id) on delete cascade,
  role       public.app_role not null default 'intern',
  created_at timestamptz     not null default now()
);

comment on table public.profiles is
  'One row per auth user. Holds the app role used by RLS (intern | admin).';

-- Auto-create a profile (role = intern) for every new signup.
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id) values (new.id) on conflict do nothing;
  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- Backfill users that already exist.
insert into public.profiles (id)
select id from auth.users
on conflict do nothing;

-- ---------- Announcements ----------
create table public.announcements (
  id           uuid primary key default gen_random_uuid(),
  title        text not null,
  summary      text,
  body         text not null,
  track        text,   -- NULL = visible to ALL tracks
  batch        text,   -- NULL = visible to ALL batches
  priority     public.announcement_priority not null default 'normal',
  status       public.announcement_status   not null default 'draft',
  published_at timestamptz,
  archived_at  timestamptz,
  created_by   uuid references auth.users (id) on delete set null default auth.uid(),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),

  constraint announcements_title_len   check (char_length(btrim(title)) between 3 and 150),
  constraint announcements_summary_len check (summary is null or char_length(summary) <= 300),
  constraint announcements_body_len    check (char_length(btrim(body)) between 1 and 10000),
  constraint announcements_track_len   check (track is null or char_length(btrim(track)) between 1 and 50),
  constraint announcements_batch_len   check (batch is null or char_length(btrim(batch)) between 1 and 50),
  constraint announcements_published_has_ts check (status <> 'published' or published_at is not null),
  constraint announcements_archived_has_ts  check (status <> 'archived'  or archived_at  is not null)
);

comment on table  public.announcements is 'Internship announcements scoped by track/batch.';
comment on column public.announcements.track is 'NULL means the announcement applies to every track.';
comment on column public.announcements.batch is 'NULL means the announcement applies to every batch.';

-- ---------- Timestamp / lifecycle trigger ----------
create or replace function public.announcements_before_write()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at := now();

  if new.status = 'published'
     and (tg_op = 'INSERT' or old.status is distinct from 'published')
     and new.published_at is null then
    new.published_at := now();
  end if;

  if new.status = 'archived'
     and (tg_op = 'INSERT' or old.status is distinct from 'archived') then
    new.archived_at := now();
  elsif new.status <> 'archived' then
    new.archived_at := null;
  end if;

  return new;
end;
$$;

create trigger announcements_before_write
  before insert or update on public.announcements
  for each row execute function public.announcements_before_write();

-- ---------- Indexes ----------
create index announcements_status_published_idx on public.announcements (status, published_at desc);
create index announcements_track_idx            on public.announcements (track);
create index announcements_batch_idx            on public.announcements (batch);
create index announcements_priority_idx         on public.announcements (priority);
create index announcements_created_at_idx       on public.announcements (created_at desc);
