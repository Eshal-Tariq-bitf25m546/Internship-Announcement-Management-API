-- =====================================================================
-- Migration 2: access control (grants + Row-Level Security)
--   intern (authenticated) -> read PUBLISHED announcements only
--   admin                  -> full read/write/delete
--   anon                   -> no access
-- =====================================================================

-- ---------- Role helper ----------
-- SECURITY DEFINER so it can read profiles without recursing into profiles RLS.
create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.profiles
    where id = (select auth.uid()) and role = 'admin'
  );
$$;

revoke all     on function public.is_admin() from public;
grant  execute on function public.is_admin() to authenticated;

-- ---------- Table privileges (defence in depth, on top of RLS) ----------
revoke all on public.profiles      from anon, authenticated;
revoke all on public.announcements from anon, authenticated;

-- Users can read profiles but can NEVER update them (no self-promotion to admin).
grant select on public.profiles to authenticated;
grant select, insert, update, delete on public.announcements to authenticated;

-- ---------- RLS: profiles ----------
alter table public.profiles enable row level security;

create policy profiles_select_own_or_admin
  on public.profiles for select to authenticated
  using (id = (select auth.uid()) or public.is_admin());

-- ---------- RLS: announcements ----------
alter table public.announcements enable row level security;

create policy announcements_select_published
  on public.announcements for select to authenticated
  using (status = 'published');

create policy announcements_select_admin
  on public.announcements for select to authenticated
  using (public.is_admin());

create policy announcements_insert_admin
  on public.announcements for insert to authenticated
  with check (public.is_admin());

create policy announcements_update_admin
  on public.announcements for update to authenticated
  using (public.is_admin())
  with check (public.is_admin());

create policy announcements_delete_admin
  on public.announcements for delete to authenticated
  using (public.is_admin());
