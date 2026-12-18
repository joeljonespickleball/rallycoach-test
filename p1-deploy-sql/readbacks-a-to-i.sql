-- RallyCoach P1 read-back checks (a)-(n)
-- (Filename retained from the original (a)-(i) set; checks now run to (n).)
-- ============================================================================
-- CHANGE NOTE — Dec 18, 2026 (independent-review fixes B1, B2, B3, B9 +
-- archive-guard / h2-normalization / stale-header notes):
--   * (a) tightened: exact is_org_admin definition, prosecdef, proconfig,
--     trim/lower role match, EXECUTE privileges — not substring likes.
--   * (i) tightened: expected-trigger assertion (table, name, function,
--     BEFORE timing, tgenabled='O'), not names only.
--   * (h2) rebuilt: canonical pg_get_expr definitions listed for eyeball
--     + a conservative mismatch query asserting roles/permissive/cmd/
--     expression-nullness and the exact lowercase 'archived' literal.
--     No lowercasing of literals, no parenthesis stripping (both masked
--     real differences). Full string equality is NOT asserted yet: the
--     canonical deparse (schema qualification, parentheses, casts)
--     depends on session search_path / Postgres version and is unknown
--     until the test re-run. PLAN GATE: capture the (h2) eyeball output
--     from the TEST re-run, pin those exact canonical strings as the
--     expected values, and only then treat (h2) as exact for live.
--   * New (j) exact definitions/prosecdef/proconfig of is_org_member,
--     is_org_admin, record_lesson, apply_lesson_status; (j2) the 7 new
--     trigger functions. (k) full trigger inventory. (l) exact grant
--     matrix, 9 tables x anon/authenticated/PUBLIC, unexpected+missing
--     must be 0. (m) all other public tables/views + SECURITY DEFINER
--     functions. (n) distinct player statuses + membership roles (the
--     status-CHECK gate: no CHECK was added blindly in the roles file).
--   * Counts updated for the new objects: 29 policies (players 6, incl.
--     restrictive INSERT archive guard), 13 triggers created by the
--     roles file, 30 authenticated table grants, anon/PUBLIC zero.
--
-- STATUS: earlier version test-proven Dec 18, 2026; this revision is
-- PENDING RE-RUN in TEST (ref tjyywjuooljbixqomhjx) after running
-- rallycoach-p1-roles.sql TWICE there. LIVE (ref svwixvsafqhcvaoeplkm)
-- only via p1-live-deploy-plan.md gates. Check the dashboard ref first.
-- Run after rallycoach-p1-roles.sql. Paste ALL results back. Any row
-- differing from its stated expectation is a STOP, not a warning.
--
-- EXPECTED SUMMARY:
--   (a) 1 row, all booleans true. (b) 14 rows (4+4+6), roles all
--   {authenticated}. (c) 0 rows. (d) 12 rows, CRUD on each of 3 tables.
--   (e) 2 rows, both RESTRICTIVE. (f) 9 rows rls_enabled=true.
--   (f2) 0 rows. (g) 29 rows. (h1) 0 rows. (h2) eyeball 29 rows +
--   mismatch 0 rows. (h3) 0 rows. (i) list 13 rows + mismatch 0 rows.
--   (j) 4 functions (eyeball exact defs; is_org_* SECURITY DEFINER,
--   record_lesson/apply_lesson_status SECURITY INVOKER). (j2) 7 rows.
--   (k) exactly 13 non-internal triggers on the 9 tables, all enabled
--   ('O'); disabled count 0. (l) matrix 30 rows, all authenticated;
--   unexpected/missing 0 rows. (m) eyeball — any unrecognized table,
--   view or SECURITY DEFINER function is a STOP. (n) statuses subset
--   of active/inactive/archived, no NULLs; roles eyeball.
-- ============================================================================

-- (a) is_org_admin(): exact definition + security properties (expect
-- 1 row; is_security_definer, search_path_pinned, trims_and_lowers_role,
-- checks_owner_admin, checks_caller, authenticated_can_execute all
-- true; public_can_execute and anon_can_execute both false).
select p.proname,
       pg_get_functiondef(p.oid) as definition,
       p.prosecdef as is_security_definer,
       p.proconfig,
       exists (select 1 from unnest(coalesce(p.proconfig, '{}')) cfg
               where cfg like 'search_path=%') as search_path_pinned,
       pg_get_functiondef(p.oid) ilike '%lower(btrim(role))%'
         as trims_and_lowers_role,
       pg_get_functiondef(p.oid) like '%''owner''%'
         and pg_get_functiondef(p.oid) like '%''admin''%'
         as checks_owner_admin,
       pg_get_functiondef(p.oid) like '%auth.uid()%' as checks_caller,
       has_function_privilege('authenticated', p.oid, 'execute')
         as authenticated_can_execute,
       has_function_privilege('public', p.oid, 'execute')
         as public_can_execute,
       has_function_privilege('anon', p.oid, 'execute')
         as anon_can_execute
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname = 'is_org_admin';

-- (b) Policies on lesson_packages / package_transactions / players
-- (expect 14 rows: 4 + 4 + 6; roles = {authenticated} on every row;
-- DELETE/UPDATE-admin rows show admin_only = true).
select tablename, policyname, cmd, permissive, roles,
       (coalesce(qual, '') like '%is_org_admin%'
        or coalesce(with_check, '') like '%is_org_admin%') as admin_only,
       (qual is null and with_check is null) as no_rule
from pg_policies
where schemaname = 'public'
  and tablename in ('lesson_packages', 'package_transactions', 'players')
order by tablename, cmd, policyname;

-- (c) No ALL policy left on the four split tables (expect 0 rows).
-- lesson_attendance deliberately keeps its ALL policy (via-parent).
select tablename, policyname, cmd
from pg_policies
where schemaname = 'public'
  and tablename in ('lesson_packages', 'package_transactions',
                    'evaluations', 'coaching_notes')
  and cmd = 'ALL';

-- (d) Authenticated grants on the three original P1 tables (expect
-- 12 rows: SELECT/INSERT/UPDATE/DELETE on each). The exact full
-- matrix incl. anon/PUBLIC absence is (l).
select c.relname as table_name, a.privilege_type, a.is_grantable
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
cross join lateral aclexplode(c.relacl) a
join pg_roles r on r.oid = a.grantee and r.rolname = 'authenticated'
where n.nspname = 'public'
  and c.relname in ('lesson_packages', 'package_transactions', 'players')
order by c.relname, a.privilege_type;

-- (e) Restrictive archive policies exist and are restrictive
-- (expect 2 rows: UPDATE guard + INSERT pre-archived guard, both
-- RESTRICTIVE, roles = {authenticated}).
select tablename, policyname, cmd, permissive, roles, qual, with_check
from pg_policies
where schemaname = 'public'
  and tablename = 'players'
  and policyname in ('Only owners/admins may archive or restore players',
                     'Only owners/admins may add archived players')
order by cmd;

-- (f) RLS enabled on every RallyCoach table (expect 9 rows,
-- rls_enabled = true on all; rls_forced shown, normally false,
-- not asserted).
select c.relname as table_name,
       c.relrowsecurity as rls_enabled,
       c.relforcerowsecurity as rls_forced
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public'
  and c.relname in ('organizations', 'coach_memberships', 'players',
                    'lessons', 'lesson_attendance', 'lesson_packages',
                    'package_transactions', 'evaluations',
                    'coaching_notes')
order by c.relname;

-- (f2) Assertion form of (f): tables with RLS off (expect 0 rows).
-- A row here means NOTHING in the roles file protects that table — STOP.
select c.relname as table_name
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public'
  and c.relname in ('organizations', 'coach_memberships', 'players',
                    'lessons', 'lesson_attendance', 'lesson_packages',
                    'package_transactions', 'evaluations',
                    'coaching_notes')
  and not c.relrowsecurity;

-- (g) Full policy inventory, 9 tables — read every row (expect 29:
-- organizations 1, coach_memberships 1, players 6, lessons 4,
-- lesson_attendance 1, lesson_packages 4, package_transactions 4,
-- evaluations 4, coaching_notes 4; roles = {authenticated} everywhere;
-- no cmd = 'ALL' except lesson_attendance). Any unrecognized row: STOP.
select tablename, policyname, cmd, permissive, roles, qual, with_check
from pg_policies
where schemaname = 'public'
  and tablename in ('organizations', 'coach_memberships', 'players',
                    'lessons', 'lesson_attendance', 'lesson_packages',
                    'package_transactions', 'evaluations',
                    'coaching_notes')
order by tablename, cmd, policyname;

-- (h1) No unexpected policy: every policy on the 9 tables must be one
-- of the 29 intended (tablename, policyname, cmd) triples (expect
-- 0 rows). A row = an extra policy this file did not create — STOP.
select tablename, policyname, cmd
from pg_policies
where schemaname = 'public'
  and tablename in ('organizations', 'coach_memberships', 'players',
                    'lessons', 'lesson_attendance', 'lesson_packages',
                    'package_transactions', 'evaluations',
                    'coaching_notes')
  and (tablename, policyname, cmd) not in (
    ('organizations', 'Members can view their organizations', 'SELECT'),
    ('coach_memberships', 'Members can view organization memberships', 'SELECT'),
    ('players', 'Members can view players', 'SELECT'),
    ('players', 'Members can add players', 'INSERT'),
    ('players', 'Members can update players', 'UPDATE'),
    ('players', 'Owners/admins can delete players', 'DELETE'),
    ('players', 'Only owners/admins may archive or restore players', 'UPDATE'),
    ('players', 'Only owners/admins may add archived players', 'INSERT'),
    ('lessons', 'Members can view lessons', 'SELECT'),
    ('lessons', 'Members can add lessons', 'INSERT'),
    ('lessons', 'Members can update lessons', 'UPDATE'),
    ('lessons', 'Members can delete lessons', 'DELETE'),
    ('lesson_attendance', 'Members can manage attendance', 'ALL'),
    ('lesson_packages', 'Members can view packages', 'SELECT'),
    ('lesson_packages', 'Members can add packages', 'INSERT'),
    ('lesson_packages', 'Members can update packages', 'UPDATE'),
    ('lesson_packages', 'Owners/admins can delete packages', 'DELETE'),
    ('package_transactions', 'Members can view package transactions', 'SELECT'),
    ('package_transactions', 'Members can add package transactions', 'INSERT'),
    ('package_transactions', 'Owners/admins can update package transactions', 'UPDATE'),
    ('package_transactions', 'Owners/admins can delete package transactions', 'DELETE'),
    ('evaluations', 'Members can view evaluations', 'SELECT'),
    ('evaluations', 'Coaches can add their own evaluations', 'INSERT'),
    ('evaluations', 'Members can update evaluations', 'UPDATE'),
    ('evaluations', 'Authors/admins can delete evaluations', 'DELETE'),
    ('coaching_notes', 'Members can view coaching notes', 'SELECT'),
    ('coaching_notes', 'Coaches can add their own coaching notes', 'INSERT'),
    ('coaching_notes', 'Authors/admins can update coaching notes', 'UPDATE'),
    ('coaching_notes', 'Authors/admins can delete coaching notes', 'DELETE')
  );

-- (h2-eyeball) Canonical policy definitions via pg_get_expr (expect
-- 29 rows). Eyeball each expression against rallycoach-p1-roles.sql §3.
-- Capture this output from the TEST re-run to pin exact expected
-- strings before live (see header plan gate).
select c.relname as tablename,
       p.polname as policyname,
       case p.polcmd when 'r' then 'SELECT' when 'a' then 'INSERT'
                     when 'w' then 'UPDATE' when 'd' then 'DELETE'
                     when '*' then 'ALL' else p.polcmd::text end as cmd,
       case when p.polpermissive then 'PERMISSIVE'
            else 'RESTRICTIVE' end as permissive,
       pg_get_expr(p.polqual, p.polrelid) as using_expr,
       pg_get_expr(p.polwithcheck, p.polrelid) as with_check_expr
from pg_policy p
join pg_class c on c.oid = p.polrelid
join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public'
  and c.relname in ('organizations', 'coach_memberships', 'players',
                    'lessons', 'lesson_attendance', 'lesson_packages',
                    'package_transactions', 'evaluations',
                    'coaching_notes')
order by c.relname, cmd, p.polname;

-- (h2-assert) Conservative mismatch count (expect 0 rows; row count =
-- mismatch count). Asserts per intended policy: present, cmd,
-- permissive/restrictive, roles exactly {authenticated}, USING /
-- WITH CHECK nullness for its cmd, and for the two archive guards the
-- exact lowercase 'archived' literal (case-sensitive LIKE — a policy
-- checking 'ARCHIVED' would fail here, as it must) with coalesce
-- null-handling. It does NOT lowercase literals or strip parentheses.
-- Full canonical-string equality is pinned after the test re-run
-- (header plan gate); until then (h2-eyeball) is read by a human/AI.
with expected(tablename, policyname, cmd, permissive) as (
  values
    ('organizations', 'Members can view their organizations', 'SELECT', 'PERMISSIVE'),
    ('coach_memberships', 'Members can view organization memberships', 'SELECT', 'PERMISSIVE'),
    ('players', 'Members can view players', 'SELECT', 'PERMISSIVE'),
    ('players', 'Members can add players', 'INSERT', 'PERMISSIVE'),
    ('players', 'Members can update players', 'UPDATE', 'PERMISSIVE'),
    ('players', 'Owners/admins can delete players', 'DELETE', 'PERMISSIVE'),
    ('players', 'Only owners/admins may archive or restore players', 'UPDATE', 'RESTRICTIVE'),
    ('players', 'Only owners/admins may add archived players', 'INSERT', 'RESTRICTIVE'),
    ('lessons', 'Members can view lessons', 'SELECT', 'PERMISSIVE'),
    ('lessons', 'Members can add lessons', 'INSERT', 'PERMISSIVE'),
    ('lessons', 'Members can update lessons', 'UPDATE', 'PERMISSIVE'),
    ('lessons', 'Members can delete lessons', 'DELETE', 'PERMISSIVE'),
    ('lesson_attendance', 'Members can manage attendance', 'ALL', 'PERMISSIVE'),
    ('lesson_packages', 'Members can view packages', 'SELECT', 'PERMISSIVE'),
    ('lesson_packages', 'Members can add packages', 'INSERT', 'PERMISSIVE'),
    ('lesson_packages', 'Members can update packages', 'UPDATE', 'PERMISSIVE'),
    ('lesson_packages', 'Owners/admins can delete packages', 'DELETE', 'PERMISSIVE'),
    ('package_transactions', 'Members can view package transactions', 'SELECT', 'PERMISSIVE'),
    ('package_transactions', 'Members can add package transactions', 'INSERT', 'PERMISSIVE'),
    ('package_transactions', 'Owners/admins can update package transactions', 'UPDATE', 'PERMISSIVE'),
    ('package_transactions', 'Owners/admins can delete package transactions', 'DELETE', 'PERMISSIVE'),
    ('evaluations', 'Members can view evaluations', 'SELECT', 'PERMISSIVE'),
    ('evaluations', 'Coaches can add their own evaluations', 'INSERT', 'PERMISSIVE'),
    ('evaluations', 'Members can update evaluations', 'UPDATE', 'PERMISSIVE'),
    ('evaluations', 'Authors/admins can delete evaluations', 'DELETE', 'PERMISSIVE'),
    ('coaching_notes', 'Members can view coaching notes', 'SELECT', 'PERMISSIVE'),
    ('coaching_notes', 'Coaches can add their own coaching notes', 'INSERT', 'PERMISSIVE'),
    ('coaching_notes', 'Authors/admins can update coaching notes', 'UPDATE', 'PERMISSIVE'),
    ('coaching_notes', 'Authors/admins can delete coaching notes', 'DELETE', 'PERMISSIVE')
)
select e.tablename, e.policyname, e.cmd,
       a.permissive as actual_permissive, a.roles as actual_roles,
       a.qual as actual_qual, a.with_check as actual_with_check
from expected e
left join pg_policies a
  on a.schemaname = 'public'
 and a.tablename = e.tablename
 and a.policyname = e.policyname
 and a.cmd = e.cmd
where a.policyname is null
   or a.permissive <> e.permissive
   or a.roles <> array['authenticated']::name[]
   or (e.cmd = 'SELECT' and (a.qual is null or a.with_check is not null))
   or (e.cmd = 'INSERT' and (a.qual is not null or a.with_check is null))
   or (e.cmd = 'UPDATE' and (a.qual is null or a.with_check is null))
   or (e.cmd = 'DELETE' and (a.qual is null or a.with_check is not null))
   or (e.cmd = 'ALL' and (a.qual is null or a.with_check is null))
   or (e.policyname = 'Only owners/admins may archive or restore players'
       and not (a.qual like '%''archived''%'
                and a.with_check like '%''archived''%'
                and a.qual ilike '%coalesce%'
                and a.with_check ilike '%coalesce%'))
   or (e.policyname = 'Only owners/admins may add archived players'
       and not (a.with_check like '%''archived''%'
                and a.with_check ilike '%coalesce%'))
order by e.tablename, e.cmd, e.policyname;

-- (h3) Policy counts per table (expect 0 rows; total across tables
-- is 29, checked by (g)).
with expected_counts(tablename, expected_count) as (
  values ('organizations', 1), ('coach_memberships', 1), ('players', 6),
         ('lessons', 4), ('lesson_attendance', 1),
         ('lesson_packages', 4), ('package_transactions', 4),
         ('evaluations', 4), ('coaching_notes', 4)
)
select e.tablename, e.expected_count, count(p.policyname) as actual_count
from expected_counts e
left join pg_policies p
  on p.schemaname = 'public' and p.tablename = e.tablename
group by e.tablename, e.expected_count
having count(p.policyname) <> e.expected_count
order by e.tablename;

-- (i-list) The 13 triggers the roles file creates, with full
-- definitions (expect 13 rows, tgenabled = 'O' on all; every
-- definition BEFORE ... FOR EACH ROW).
select c.relname as table_name, t.tgname as trigger_name,
       t.tgenabled, pg_get_triggerdef(t.oid) as definition
from pg_trigger t
join pg_class c on c.oid = t.tgrelid
join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public'
  and not t.tgisinternal
  and (c.relname, t.tgname) in (
    ('evaluations', 'prevent_coach_reattribution'),
    ('coaching_notes', 'prevent_coach_reattribution'),
    ('lessons', 'prevent_coach_reattribution'),
    ('players', 'prevent_org_change'),
    ('lessons', 'prevent_org_change'),
    ('evaluations', 'prevent_org_change'),
    ('coaching_notes', 'prevent_org_change'),
    ('lesson_packages', 'prevent_org_change'),
    ('evaluations', 'validate_parent_org'),
    ('coaching_notes', 'validate_parent_org'),
    ('lesson_packages', 'validate_parent_org'),
    ('package_transactions', 'validate_parent_org'),
    ('lesson_attendance', 'validate_parent_org')
  )
order by c.relname, t.tgname;

-- (i-assert) Expected triggers present, enabled, BEFORE, bound to the
-- intended function (expect 0 rows). A row = missing, disabled,
-- wrong-timing or wrong-function trigger — STOP. This catches a
-- legacy/renamed trigger silently replacing a guard.
with expected(table_name, trigger_name, function_name) as (
  values
    ('evaluations', 'prevent_coach_reattribution', 'prevent_coach_reattribution'),
    ('coaching_notes', 'prevent_coach_reattribution', 'prevent_coach_reattribution'),
    ('lessons', 'prevent_coach_reattribution', 'prevent_coach_reattribution'),
    ('players', 'prevent_org_change', 'prevent_org_change'),
    ('lessons', 'prevent_org_change', 'prevent_org_change'),
    ('evaluations', 'prevent_org_change', 'prevent_org_change'),
    ('coaching_notes', 'prevent_org_change', 'prevent_org_change'),
    ('lesson_packages', 'prevent_org_change', 'prevent_org_change'),
    ('evaluations', 'validate_parent_org', 'validate_parent_org_evaluations'),
    ('coaching_notes', 'validate_parent_org', 'validate_parent_org_coaching_notes'),
    ('lesson_packages', 'validate_parent_org', 'validate_parent_org_lesson_packages'),
    ('package_transactions', 'validate_parent_org', 'validate_parent_org_package_transactions'),
    ('lesson_attendance', 'validate_parent_org', 'validate_parent_org_lesson_attendance')
)
select e.table_name, e.trigger_name, e.function_name,
       t.tgenabled, pg_get_triggerdef(t.oid) as actual_definition
from expected e
left join pg_namespace n on n.nspname = 'public'
left join pg_class c
  on c.relname = e.table_name
 and c.relnamespace = n.oid
left join pg_trigger t
  on t.tgrelid = c.oid
 and t.tgname = e.trigger_name
 and not t.tgisinternal
left join pg_proc f on f.oid = t.tgfoid
where t.oid is null
   or t.tgenabled <> 'O'
   or f.proname <> e.function_name
   or pg_get_triggerdef(t.oid) not ilike '%before%'
   or pg_get_triggerdef(t.oid) not ilike '%for each row%'
order by e.table_name, e.trigger_name;

-- (j) Exact definitions of the functions security rests on (expect
-- 4 rows — a missing or duplicated name is a STOP; eyeball every
-- definition in full). Expected: is_org_member + is_org_admin
-- is_security_definer = true with search_path pinned in proconfig;
-- record_lesson + apply_lesson_status is_security_definer = false
-- (SECURITY INVOKER, so RLS + the new triggers bind them). If either
-- RPC is SECURITY DEFINER, STOP — the roles file's reasoning assumes
-- invoker. authenticated_can_execute should be true for all 4;
-- public/anon EXECUTE on is_org_admin must be false (see (a)); on the
-- others, eyeball and flag any true.
select p.proname,
       pg_get_function_identity_arguments(p.oid) as arguments,
       p.prosecdef as is_security_definer,
       p.proconfig,
       has_function_privilege('authenticated', p.oid, 'execute')
         as authenticated_can_execute,
       has_function_privilege('public', p.oid, 'execute')
         as public_can_execute,
       has_function_privilege('anon', p.oid, 'execute')
         as anon_can_execute,
       pg_get_functiondef(p.oid) as definition
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname in ('is_org_member', 'is_org_admin',
                    'record_lesson', 'apply_lesson_status')
order by p.proname, arguments;

-- (j2) The 7 new trigger functions (expect 7 rows: prevent_* are
-- SECURITY INVOKER, validate_parent_org_* SECURITY DEFINER, all with
-- search_path pinned, and EXECUTE false for public/anon/authenticated
-- — triggers fire without an EXECUTE grant).
select p.proname,
       p.prosecdef as is_security_definer,
       p.proconfig,
       has_function_privilege('public', p.oid, 'execute')
         as public_can_execute,
       has_function_privilege('anon', p.oid, 'execute')
         as anon_can_execute,
       has_function_privilege('authenticated', p.oid, 'execute')
         as authenticated_can_execute,
       pg_get_functiondef(p.oid) as definition
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname in ('prevent_coach_reattribution', 'prevent_org_change',
                    'validate_parent_org_evaluations',
                    'validate_parent_org_coaching_notes',
                    'validate_parent_org_lesson_packages',
                    'validate_parent_org_package_transactions',
                    'validate_parent_org_lesson_attendance')
order by p.proname;

-- (k) FULL trigger inventory on the 9 tables, non-internal (expect
-- exactly the 13 from (i-list), tgenabled = 'O' on all). Any extra
-- trigger — e.g. a legacy trigger rewriting coach_user_id or
-- organization_id after the guards — is a STOP until identified.
select c.relname as table_name, t.tgname as trigger_name, t.tgenabled,
       f.proname as function_name, f.prosecdef as function_is_definer,
       pg_get_triggerdef(t.oid) as definition
from pg_trigger t
join pg_class c on c.oid = t.tgrelid
join pg_namespace n on n.oid = c.relnamespace
join pg_proc f on f.oid = t.tgfoid
where n.nspname = 'public'
  and not t.tgisinternal
  and c.relname in ('organizations', 'coach_memberships', 'players',
                    'lessons', 'lesson_attendance', 'lesson_packages',
                    'package_transactions', 'evaluations',
                    'coaching_notes')
order by c.relname, t.tgname;

-- (k2) Disabled triggers on the 9 tables (expect 0 rows; internal
-- FK triggers included here — a disabled FK trigger is also a STOP).
select c.relname as table_name, t.tgname as trigger_name, t.tgenabled
from pg_trigger t
join pg_class c on c.oid = t.tgrelid
join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public'
  and c.relname in ('organizations', 'coach_memberships', 'players',
                    'lessons', 'lesson_attendance', 'lesson_packages',
                    'package_transactions', 'evaluations',
                    'coaching_notes')
  and t.tgenabled <> 'O'
order by c.relname, t.tgname;

-- (l) Exact grant matrix: 9 tables x anon/authenticated/PUBLIC
-- (expect 30 rows, every grantee = authenticated: SELECT on
-- organizations + coach_memberships, SELECT/INSERT/UPDATE/DELETE on
-- the other 7; no TRUNCATE/REFERENCES/TRIGGER anywhere).
select c.relname as table_name,
       coalesce(r.rolname, 'PUBLIC') as grantee,
       a.privilege_type, a.is_grantable
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
cross join lateral aclexplode(c.relacl) a
left join pg_roles r on r.oid = a.grantee
where n.nspname = 'public'
  and c.relname in ('organizations', 'coach_memberships', 'players',
                    'lessons', 'lesson_attendance', 'lesson_packages',
                    'package_transactions', 'evaluations',
                    'coaching_notes')
  and (a.grantee = 0 or r.rolname in ('anon', 'authenticated'))
order by c.relname, grantee, a.privilege_type;

-- (l-assert) Unexpected + missing grants vs the exact matrix (expect
-- 0 rows — i.e. unexpected = 0 and missing = 0). Any row: STOP.
with expected(table_name, grantee, privilege_type) as (
  values
    ('organizations', 'authenticated', 'SELECT'),
    ('coach_memberships', 'authenticated', 'SELECT'),
    ('players', 'authenticated', 'SELECT'),
    ('players', 'authenticated', 'INSERT'),
    ('players', 'authenticated', 'UPDATE'),
    ('players', 'authenticated', 'DELETE'),
    ('lessons', 'authenticated', 'SELECT'),
    ('lessons', 'authenticated', 'INSERT'),
    ('lessons', 'authenticated', 'UPDATE'),
    ('lessons', 'authenticated', 'DELETE'),
    ('lesson_attendance', 'authenticated', 'SELECT'),
    ('lesson_attendance', 'authenticated', 'INSERT'),
    ('lesson_attendance', 'authenticated', 'UPDATE'),
    ('lesson_attendance', 'authenticated', 'DELETE'),
    ('lesson_packages', 'authenticated', 'SELECT'),
    ('lesson_packages', 'authenticated', 'INSERT'),
    ('lesson_packages', 'authenticated', 'UPDATE'),
    ('lesson_packages', 'authenticated', 'DELETE'),
    ('package_transactions', 'authenticated', 'SELECT'),
    ('package_transactions', 'authenticated', 'INSERT'),
    ('package_transactions', 'authenticated', 'UPDATE'),
    ('package_transactions', 'authenticated', 'DELETE'),
    ('evaluations', 'authenticated', 'SELECT'),
    ('evaluations', 'authenticated', 'INSERT'),
    ('evaluations', 'authenticated', 'UPDATE'),
    ('evaluations', 'authenticated', 'DELETE'),
    ('coaching_notes', 'authenticated', 'SELECT'),
    ('coaching_notes', 'authenticated', 'INSERT'),
    ('coaching_notes', 'authenticated', 'UPDATE'),
    ('coaching_notes', 'authenticated', 'DELETE')
),
actual as (
  select c.relname as table_name,
         coalesce(r.rolname, 'PUBLIC') as grantee,
         a.privilege_type
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  cross join lateral aclexplode(c.relacl) a
  left join pg_roles r on r.oid = a.grantee
  where n.nspname = 'public'
    and c.relname in ('organizations', 'coach_memberships', 'players',
                      'lessons', 'lesson_attendance', 'lesson_packages',
                      'package_transactions', 'evaluations',
                      'coaching_notes')
    and (a.grantee = 0 or r.rolname in ('anon', 'authenticated'))
)
select 'unexpected' as problem, table_name, grantee, privilege_type
from (select * from actual except select * from expected) u
union all
select 'missing' as problem, table_name, grantee, privilege_type
from (select * from expected except select * from actual) m
order by problem, table_name, grantee, privilege_type;

-- (l-other) Grants to any OTHER role on the 9 tables (eyeball:
-- postgres / service_role are expected in Supabase; anything else,
-- especially a custom role with write/TRUNCATE, is a STOP).
select c.relname as table_name, r.rolname as grantee,
       a.privilege_type, a.is_grantable
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
cross join lateral aclexplode(c.relacl) a
join pg_roles r on r.oid = a.grantee
where n.nspname = 'public'
  and c.relname in ('organizations', 'coach_memberships', 'players',
                    'lessons', 'lesson_attendance', 'lesson_packages',
                    'package_transactions', 'evaluations',
                    'coaching_notes')
  and r.rolname not in ('anon', 'authenticated')
order by c.relname, r.rolname, a.privilege_type;

-- (m1) All OTHER tables/views in public (eyeball every row: an
-- unrecognized table/view, or rls_enabled = false on a table holding
-- club data, is a STOP). relkind: r table, p partitioned, v view,
-- m materialized view, f foreign table.
select c.relname as name, c.relkind, c.relrowsecurity as rls_enabled,
       pg_get_userbyid(c.relowner) as owner
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public'
  and c.relkind in ('r', 'p', 'v', 'm', 'f')
  and c.relname not in ('organizations', 'coach_memberships', 'players',
                        'lessons', 'lesson_attendance', 'lesson_packages',
                        'package_transactions', 'evaluations',
                        'coaching_notes')
order by c.relkind, c.relname;

-- (m2) ALL SECURITY DEFINER functions in public (eyeball: expected
-- known set is is_org_member, is_org_admin and the 5
-- validate_parent_org_* functions, marked known = true. Any other
-- row — especially one writing RallyCoach tables or callable by
-- anon/PUBLIC — is a STOP until identified).
select p.proname,
       pg_get_function_identity_arguments(p.oid) as arguments,
       p.proconfig,
       p.proname in ('is_org_member', 'is_org_admin',
                     'validate_parent_org_evaluations',
                     'validate_parent_org_coaching_notes',
                     'validate_parent_org_lesson_packages',
                     'validate_parent_org_package_transactions',
                     'validate_parent_org_lesson_attendance') as known,
       has_function_privilege('public', p.oid, 'execute')
         as public_can_execute,
       has_function_privilege('anon', p.oid, 'execute')
         as anon_can_execute,
       has_function_privilege('authenticated', p.oid, 'execute')
         as authenticated_can_execute
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.prosecdef
order by known, p.proname, arguments;

-- (n) Distinct player statuses + membership roles — the gate for any
-- future status CHECK and for role hygiene. Expect statuses subset
-- of {active, inactive, archived} with no NULL row; any other value
-- (incl. 'Archived', garbage, NULL) = STOP: decide cleanup/CHECK in
-- the deploy plan, do not add a CHECK blindly. Roles: eyeball —
-- values other than owner/admin/coach (after trim/lower), or
-- whitespace/case variants, get cleaned up deliberately, not assumed.
select status, count(*) as player_count
from public.players
group by status
order by status nulls first;

select role, lower(btrim(role)) as normalized_role, count(*) as memberships
from public.coach_memberships
group by role
order by role;
