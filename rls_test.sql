-- pgTAP tests for RLS. Run with:  supabase test db
begin;
create extension if not exists pgtap with schema extensions;
select plan(11);

-- fixtures (as postgres; the signup trigger creates profiles)
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000000a1', 'admin@test.dev'),
  ('00000000-0000-0000-0000-0000000000b1', 'intern@test.dev');

update public.profiles set role = 'admin' where id = '00000000-0000-0000-0000-0000000000a1';

insert into public.announcements (id, title, body, status) values
  ('11111111-1111-1111-1111-111111111111', 'Published one', 'body', 'published'),
  ('22222222-2222-2222-2222-222222222222', 'Draft one',     'body', 'draft');

-- 1. anon: no access at all
set local role anon;
select throws_ok($$select * from public.announcements$$, '42501', null, 'anon cannot read announcements');

-- ---- INTERN ----
set local role authenticated;
select set_config('request.jwt.claims',
  json_build_object('sub', '00000000-0000-0000-0000-0000000000b1', 'role', 'authenticated')::text, true);

select is((select count(*)::int from public.announcements), 1, 'intern sees only published announcements');
select is((select count(*)::int from public.announcements where status = 'draft'), 0, 'intern cannot see drafts');
select throws_ok($$insert into public.announcements (title, body) values ('Hacked title', 'x')$$,
  '42501', null, 'intern cannot insert');
select throws_ok($$update public.profiles set role = 'admin' where id = '00000000-0000-0000-0000-0000000000b1'$$,
  '42501', null, 'intern cannot promote themselves');
select is(public.is_admin(), false, 'is_admin() is false for intern');

-- silent no-ops under RLS (verified below as postgres)
update public.announcements set title = 'Hacked title' where id = '11111111-1111-1111-1111-111111111111';
delete from public.announcements where id = '11111111-1111-1111-1111-111111111111';

-- ---- ADMIN ----
select set_config('request.jwt.claims',
  json_build_object('sub', '00000000-0000-0000-0000-0000000000a1', 'role', 'authenticated')::text, true);

select is((select count(*)::int from public.announcements), 2, 'admin sees published + draft');
select lives_ok($$insert into public.announcements (title, body) values ('Admin created', 'ok')$$, 'admin can insert');
select lives_ok($$update public.announcements set priority = 'urgent' where id = '22222222-2222-2222-2222-222222222222'$$,
  'admin can update');

-- ---- verify intern writes had no effect ----
reset role;
select is((select title from public.announcements where id = '11111111-1111-1111-1111-111111111111'),
  'Published one', 'intern update had no effect');
select ok(exists (select 1 from public.announcements where id = '11111111-1111-1111-1111-111111111111'),
  'intern delete had no effect');

select * from finish();
rollback;
