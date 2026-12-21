-- ============================================================================
-- RallyCoach v81 DISCOVERY — LIVE PROJECT, READ-ONLY. Run BEFORE CORRECTIVE.sql.
-- Run ONLY in the live RallyCoach project, ref svwixvsafqhcvaoeplkm.
-- *** STOP AND CHECK THE REF IN THE DASHBOARD URL BEFORE RUNNING. ***
--
-- Purpose: enumerate the ACTUAL live state left by the improvised Dec 21,
-- 2026 migration, and compare every result against the EXPECTED value in
-- the comment above it. This file changes nothing (wrapped in a read-only
-- transaction that rolls back). If any result differs from EXPECTED —
-- especially extra triggers, extra functions, coach_invites rows, or wrong
-- column types — STOP: do not run CORRECTIVE.sql until the difference is
-- understood. Capture every result set verbatim. (D9/D10 assume
-- coach_invites and the four organizations columns exist, as reported;
-- an error there means they do not — also a STOP.)
-- ============================================================================
begin transaction read only;

-- ---------------------------------------------------------------------------
-- D1. ALL public functions: name, identity arguments, return type,
-- security-definer, execute privileges.
-- EXPECTED (reported improvised state): the five v81 RPCs
--   create_organization(text,text,uuid), create_coach_invite(uuid,text,text),
--   list_coach_invites(uuid), revoke_coach_invite(uuid),
--   accept_coach_invite(text)
-- PLUS the wrong overload create_organization(text,uuid), all
-- security_definer=true, authenticated execute=true, anon/public=false.
-- rc_require_confirmed_user() may or may not exist (unknown).
-- Plus the pre-existing P1/v78/v80 functions (is_org_member, is_org_admin,
-- record_lesson, apply_lesson_status, trigger helpers, etc.).
-- STOP if: any OTHER unexpected function exists, any v81 RPC has a
-- different argument-type signature, or anon/public can execute any of
-- them. (Return type / parameter names may differ harmlessly:
-- CORRECTIVE.sql drops the five RPCs + helper by exact signature and the
-- intended body recreates them. But a different argument-type signature
-- would survive as an extra overload — that is the STOP case.)
-- CORRECTIVE.sql does not drop any other function, so an unknown extra
-- function would survive correction and must be reviewed first.
-- ---------------------------------------------------------------------------
select p.proname,
       pg_get_function_identity_arguments(p.oid) as identity_arguments,
       pg_get_function_result(p.oid) as returns,
       p.prosecdef as security_definer,
       has_function_privilege('authenticated', p.oid, 'execute') as auth_execute,
       has_function_privilege('anon', p.oid, 'execute') as anon_execute,
       exists (select 1 from aclexplode(p.proacl) a
                where a.grantee = 0 and a.privilege_type = 'EXECUTE') as public_execute
from pg_proc p
where p.pronamespace = 'public'::regnamespace
order by p.proname, identity_arguments;

-- ---------------------------------------------------------------------------
-- D2. Triggers on organizations / coach_memberships / coach_invites.
-- EXPECTED: ZERO rows. P1 created 13 triggers but none on organizations or
-- coach_memberships (verified in p1-roles/rallycoach-p1-roles.sql: they are
-- on players/lessons/evaluations/coaching_notes/lesson_packages/
-- lesson_attendance/package_transactions), v78/v80 added triggers only on
-- scheduled_lessons/drills/lesson_plans, and intended v81 adds none.
-- STOP if any row appears: CORRECTIVE.sql deliberately does not touch
-- triggers on organizations/coach_memberships (a trigger there is unknown
-- improvised behaviour needing review). A trigger on coach_invites alone
-- is acceptable ONLY if noted here — it dies when CORRECTIVE.sql drops
-- the empty table.
-- ---------------------------------------------------------------------------
select c.relname as table_name, t.tgname as trigger_name,
       pg_get_triggerdef(t.oid) as definition, t.tgenabled
from pg_trigger t
join pg_class c on c.oid = t.tgrelid
where c.relnamespace = 'public'::regnamespace
  and c.relname in ('organizations','coach_memberships','coach_invites')
  and not t.tgisinternal
order by c.relname, t.tgname;

-- ---------------------------------------------------------------------------
-- D3. Constraints on organizations / coach_memberships / coach_invites.
-- EXPECTED: on organizations, a check constraint involving plan that
-- allows 'comp' (name unknown — CORRECTIVE.sql drops every organizations
-- check referencing plan and re-adds the intended
-- organizations_plan_check CHECK ((plan IS NULL) OR (plan = ANY
-- (ARRAY['individual'::text,'club'::text,'large'::text])))).
-- Any OTHER organizations check not referencing plan is preserved by the
-- correction — note it here so it can be confirmed pre-existing.
-- coach_invites constraints: unknown shape; they die with the table drop.
-- STOP if: organizations has an unexpected constraint type/name that
-- cannot be explained as pre-existing P1/v80 or the improvised run.
-- ---------------------------------------------------------------------------
select c.relname as table_name, con.conname, con.contype,
       pg_get_constraintdef(con.oid) as definition
from pg_constraint con
join pg_class c on c.oid = con.conrelid
where c.relnamespace = 'public'::regnamespace
  and c.relname in ('organizations','coach_memberships','coach_invites')
order by c.relname, con.conname;

-- ---------------------------------------------------------------------------
-- D4. organizations columns in full.
-- EXPECTED (improvised): plan text NOT NULL DEFAULT 'beta'::text;
-- created_by uuid; creation_request_id uuid; trial_ends_at timestamptz.
-- INTENDED after correction: plan text NULLABLE, NO default; the other
-- three unchanged types, nullable, no default.
-- STOP if: any of the four has a different type (CORRECTIVE.sql asserts
-- types and aborts), or an unexpected extra column exists that is neither
-- pre-existing nor one of the four.
-- ---------------------------------------------------------------------------
select ordinal_position, column_name, data_type, is_nullable, column_default
from information_schema.columns
where table_schema = 'public' and table_name = 'organizations'
order by ordinal_position;

-- ---------------------------------------------------------------------------
-- D5. coach_invites columns in full (shape unknown — this is the record).
-- INTENDED after correction, exactly these 11 in order:
--   id uuid NOT NULL default gen_random_uuid()
--   organization_id uuid NOT NULL
--   email text NOT NULL
--   role text NOT NULL
--   token_hash text NOT NULL
--   invited_by uuid NOT NULL
--   expires_at timestamptz NOT NULL
--   accepted_at timestamptz NULL
--   accepted_by uuid NULL
--   revoked_at timestamptz NULL
--   created_at timestamptz NOT NULL default now()
-- Any current shape is acceptable to CORRECTIVE.sql PROVIDED the table is
-- empty (D9); it is dropped and recreated. Record the shape anyway.
-- ---------------------------------------------------------------------------
select ordinal_position, column_name, data_type, is_nullable, column_default
from information_schema.columns
where table_schema = 'public' and table_name = 'coach_invites'
order by ordinal_position;

-- ---------------------------------------------------------------------------
-- D6. Indexes on organizations / coach_memberships / coach_invites.
-- EXPECTED (improvised): organizations_one_per_creator,
-- organizations_creation_request, coach_memberships_org_user_unique,
-- coach_invites_org_idx, coach_invites_email_idx (definitions unknown),
-- plus pre-existing PK/unique indexes.
-- INTENDED after correction: organizations_creation_request_uidx,
-- coach_memberships_org_user_uidx, coach_invites_org_idx,
-- coach_invites_email_idx, coach_invites_pending_uidx with the exact
-- definitions in signup-invites-live.sql; the three wrong names gone.
-- STOP if: an index exists that is neither pre-existing, improvised-named
-- above, nor intended — CORRECTIVE.sql drops only the named ones.
-- ---------------------------------------------------------------------------
select tablename, indexname, indexdef
from pg_indexes
where schemaname = 'public'
  and tablename in ('organizations','coach_memberships','coach_invites')
order by tablename, indexname;

-- ---------------------------------------------------------------------------
-- D7. RLS flags + policies on the three tables.
-- EXPECTED: RLS true on all three; coach_invites 0 policies;
-- organizations/coach_memberships policies are the pre-existing P1 ones
-- (authenticated SELECT via is_org_member / own membership).
-- STOP if coach_invites has any policy, or organizations/coach_memberships
-- has a policy that is not recognizably P1.
-- ---------------------------------------------------------------------------
select relname as table_name, relrowsecurity as rls_enabled
from pg_class
where relnamespace = 'public'::regnamespace
  and relname in ('organizations','coach_memberships','coach_invites')
order by relname;
select tablename, policyname, cmd, roles, qual, with_check
from pg_policies
where schemaname = 'public'
  and tablename in ('organizations','coach_memberships','coach_invites')
order by tablename, policyname;

-- ---------------------------------------------------------------------------
-- D8. Table grants to anon / authenticated / PUBLIC on the three tables.
-- EXPECTED: coach_invites ZERO rows; organizations and coach_memberships
-- SELECT for authenticated only, nothing for anon/PUBLIC.
-- ---------------------------------------------------------------------------
select table_name, grantee, privilege_type
from information_schema.role_table_grants
where table_schema = 'public'
  and table_name in ('organizations','coach_memberships','coach_invites')
  and grantee in ('anon','authenticated','PUBLIC')
order by table_name, grantee, privilege_type;

-- ---------------------------------------------------------------------------
-- D9. Row counts.
-- EXPECTED: organizations 1, coach_memberships 1, coach_invites 0,
-- players 79. STOP if coach_invites > 0 (CORRECTIVE.sql will abort by
-- design) or any other count differs from the Dec 21 report.
-- ---------------------------------------------------------------------------
select (select count(*) from public.organizations) as organizations,
       (select count(*) from public.coach_memberships) as coach_memberships,
       (select count(*) from public.coach_invites) as coach_invites,
       (select count(*) from public.players) as players;

-- ---------------------------------------------------------------------------
-- D10. The existing organization row's v81 columns.
-- EXPECTED (improvised): exactly 1 row, plan='comp',
-- created_by='bff6bda6-f401-4088-a716-1e09d9409123' (Joel),
-- creation_request_id NULL, trial_ends_at NULL.
-- INTENDED after correction: plan/created_by/creation_request_id/
-- trial_ends_at ALL NULL (legacy organization).
-- STOP if plan is anything other than 'comp' (the correction's reset keys
-- on plan='comp'; a different value would not be reset), or more than
-- 1 row exists.
-- ---------------------------------------------------------------------------
select id, name, plan, created_by, creation_request_id, trial_ends_at
from public.organizations
order by created_at;

rollback;
