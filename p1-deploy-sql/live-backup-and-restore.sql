-- RallyCoach P1 — LIVE backup capture + restore templates
-- Prepared Dec 18, 2026 (independent review B5). Run CAPTURE section
-- in LIVE project (ref svwixvsafqhcvaoeplkm, verify URL first) at D1,
-- BEFORE roles SQL. Save every result set to a dated file in
-- ~/workspace/rallycoach-work/. Restore sections are TEMPLATES —
-- fill from capture, review, only run if rollback is decided.

-- ============ CAPTURE (read-only) ============
-- 1. Row counts, all 9 RLS tables + memberships/orgs
select 'organizations' t, count(*) from public.organizations
union all select 'coach_memberships', count(*) from public.coach_memberships
union all select 'players', count(*) from public.players
union all select 'lessons', count(*) from public.lessons
union all select 'lesson_packages', count(*) from public.lesson_packages
union all select 'package_transactions', count(*) from public.package_transactions
union all select 'evaluations', count(*) from public.evaluations
union all select 'coaching_notes', count(*) from public.coaching_notes
union all select 'lesson_attendance', count(*) from public.lesson_attendance;

-- 2. Full evaluations export (verify count = Part 1 total at D4)
select id, organization_id, player_id, coach_user_id, evaluation_date,
       skill_name, score, comments, created_at
from public.evaluations order by created_at, id;

-- 3. Memberships + orgs inventory (Joel must be owner/admin)
select o.name as org, u.email, m.role
from public.coach_memberships m
join public.organizations o on o.id = m.organization_id
join auth.users u on u.id = m.user_id
order by o.name, u.email;

-- 4. NULL / odd-value counts (any surprise = STOP before G1)
select
  (select count(*) from public.players where organization_id is null) as players_null_org,
  (select count(*) from public.players where status is null) as players_null_status,
  (select count(*) from public.evaluations where organization_id is null) as evals_null_org,
  (select count(*) from public.evaluations where coach_user_id is null) as evals_null_coach,
  (select count(*) from public.lessons where organization_id is null) as lessons_null_org,
  (select count(*) from public.lessons where coach_user_id is null) as lessons_null_coach;
select distinct status from public.players order by 1;
select distinct role from public.coach_memberships order by 1;

-- 5. Policy definitions in recreatable form
select schemaname, tablename, policyname, permissive, roles, cmd,
       qual, with_check
from pg_policies where schemaname = 'public'
order by tablename, policyname;

-- 6. RLS flags + grant matrix
select relname, relrowsecurity, relforcerowsecurity
from pg_class where relnamespace = 'public'::regnamespace
  and relkind = 'r' order by relname;
select table_name, grantee, privilege_type
from information_schema.role_table_grants
where table_schema = 'public'
order by table_name, grantee, privilege_type;

-- 7. Function + trigger definitions
select p.proname, pg_get_functiondef(p.oid) as definition
from pg_proc p where p.pronamespace = 'public'::regnamespace
order by p.proname;
select pg_get_triggerdef(oid) as definition, tgenabled
from pg_trigger where not tgisinternal
order by tgname;

-- 8. Full table exports: run per table and save (9 tables +
--    organizations + coach_memberships):
-- select * from public.<table> order by 1;

-- ============ RESTORE TEMPLATES (do not run blindly) ============
-- Score restore by id from capture #2 (safe even after new 1-10
-- evaluations exist, unlike halving — only restores captured ids):
-- begin;
-- set local lock_timeout = '10s';
-- lock table public.evaluations in share row exclusive mode;
-- update public.evaluations e set score = v.score
-- from (values ('<id>'::uuid, <old_score>), ...) as v(id, score)
-- where e.id = v.id;
-- -- verify count changed = capture count, then:
-- commit;
-- Then drop evaluations_score_1_to_10_check and delete the
-- schema_migrations marker per file 03 rollback section.
--
-- Policy restore: recreate from capture #5/#6/#7 definitions.
-- WARNING (roles SQL header): never drop new policies while widened
-- grants remain; restore grants and policies together in one txn.
