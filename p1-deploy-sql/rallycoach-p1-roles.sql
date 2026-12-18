-- RallyCoach P1 — roles: owner/admin-only destructive actions
-- + coach attribution on evaluations / coaching notes / lessons
-- ============================================================================
-- CHANGE NOTE — Dec 18, 2026 (independent-review fixes B1, B2, B3, B9 +
-- archive-guard / stale-header notes; p1-independent-review.md):
--   B1  Whole file is now one transaction (BEGIN; ... COMMIT;) and every
--       CREATE POLICY / CREATE TRIGGER is immediately preceded by
--       DROP ... IF EXISTS for that same name; functions are
--       CREATE OR REPLACE. Re-running the file is therefore a no-op in
--       effect. No statement in this file is barred from a transaction
--       block (no CREATE INDEX CONCURRENTLY, VACUUM, ALTER TYPE ... ADD
--       VALUE, etc.). Embedded read-backs were removed so this file is
--       purely the atomic DDL; read-backs live only in
--       readbacks-a-to-i.sql (now checks (a)-(n), filename retained).
--   B2  RLS is explicitly ENABLEd on all 9 tables inside the transaction,
--       before any grant. is_org_admin() now matches
--       lower(btrim(role)) in ('owner','admin').
--   B3  organization_id is immutable on players, lessons, evaluations,
--       coaching_notes and lesson_packages (prevent_org_change trigger,
--       any IS DISTINCT FROM change raises, including NULL -> value and
--       value -> NULL). Parent-org validation triggers (SECURITY
--       DEFINER, pinned search_path, qualified names) check on INSERT
--       and UPDATE that referenced parents belong to the row's org:
--       evaluations.player_id, coaching_notes.player_id (+ lesson_id
--       when not null), lesson_packages.player_id; and for the two
--       tables with NO organization_id column (package_transactions,
--       lesson_attendance — confirmed in this file's original header
--       and the test-setup schema) that package/lesson/player parents
--       all share one org, so repointing a parent across orgs raises.
--       Schema check Dec 18, 2026: lessons has NO player_id and NO
--       package_id column, so there is no lessons parent to validate;
--       its org immutability trigger is the guard there.
--   B9  Every policy is TO authenticated (the previously untouched
--       policies are dropped and recreated with identical expressions
--       plus TO authenticated, inside the same transaction). Excess
--       grants are revoked: ALL from anon and PUBLIC on the 9 tables,
--       TRUNCATE/REFERENCES/TRIGGER from authenticated, write grants
--       from authenticated on organizations/coach_memberships, and
--       EXECUTE from PUBLIC/anon on every new function (authenticated
--       keeps EXECUTE only on is_org_admin, which policies call;
--       trigger functions need no EXECUTE grant to fire).
--   Notes  Archive guard uses lower(btrim(coalesce(status,''))) so NULL
--       status no longer blocks coach edits and 'Archived' no longer
--       slips past; a new RESTRICTIVE INSERT policy stops a coach
--       inserting a pre-archived player (owner/admin may). No status
--       CHECK constraint is added here: existing live status values
--       are unverified, so read-back (n) lists distinct statuses and
--       the deploy plan gates on it before any CHECK is considered.
--
-- STATUS: the earlier version of this file was test-proven Dec 18, 2026.
-- This Dec 18 revision is PENDING RE-RUN: run it TWICE in the TEST
-- project (RallyCoach-test, ref tjyywjuooljbixqomhjx — second run must
-- also succeed, proving B1), then run readbacks-a-to-i.sql and check
-- every expected value in its header. LIVE (ref svwixvsafqhcvaoeplkm)
-- only via the gates in p1-live-deploy-plan.md — never ad hoc, and
-- check the dashboard ref before every run.
--
-- DEPLOYMENT CHECKLIST:
--   1. GRANTS AND POLICIES GO TOGETHER. This file GRANTs DELETE on
--      lesson_packages and UPDATE+DELETE on package_transactions to
--      `authenticated`. Those grants are role-wide: they cannot tell an
--      owner from a coach. The RLS policies in this file are what tell
--      them apart. NEVER run the GRANTs without the policies, and NEVER
--      drop or weaken these policies while the grants are in place.
--      The transaction makes a half-applied file impossible from a
--      single run; the read-backs verify policies AND grants together.
--   2. TEST re-run (twice) + read-backs first; live only through the
--      deploy plan's gates. Check the dashboard ref before every run.
--   3. Any read-back row that differs from its stated expectation is a
--      STOP, not a warning.
--   4. This file does NOT include the evaluation-score migration.
--      That is the separate file 03, run once in the deploy window
--      AFTER this file, never re-run (see file 03's header).
--   5. This file creates no users and no memberships. An admin test
--      user must exist in TEST before the admin-path tests.
--
-- WHAT IT FIXES (P1 gaps):
--   1. lesson_packages: SELECT/INSERT/UPDATE any member, DELETE
--      owner/admin only (was ALL).
--   2. package_transactions: SELECT/INSERT any member, UPDATE/DELETE
--      owner/admin only (was ALL). INSERT stays member-wide:
--      record_lesson / apply_lesson_status (SECURITY INVOKER, run as
--      the signed-in coach) INSERT the -1 / +1 ledger rows.
--   3. players: DELETE owner/admin only; RESTRICTIVE policies block a
--      coach archiving, restoring, or inserting a pre-archived player.
--      Ordinary player edits stay open to every coach.
--   4. Coach attribution: INSERT into evaluations, coaching_notes and
--      lessons requires coach_user_id = auth.uid(); a trigger forbids
--      changing coach_user_id on UPDATE. Editing another coach's
--      evaluation scores stays allowed within a club (shared roster).
--   5. Cross-org movement (B3, Dec 18): org immutability + parent-org
--      validation triggers, described in the change note above. Note
--      these triggers also bind owner/admin and service-role writes
--      through the API: a genuine org move is a deliberate migration
--      (drop trigger, move, recreate), never an app action.
--
-- WHY lesson_packages UPDATE STAYS MEMBER-WIDE (deliberate):
--   record_lesson / apply_lesson_status UPDATE
--   lesson_packages.lessons_used as the signed-in coach (SECURITY
--   INVOKER). Restricting UPDATE to owner/admin would break every
--   coach recording a Package lesson. Only DELETE is admin-only.
--
-- ACCEPTED DECISIONS (documented, not changed in P1):
--   * Lesson deletion stays open to coaches (apply_lesson_status
--     status -> 'deleted' UPDATE, plus member-wide direct DELETE).
--   * A coach cannot edit an already-archived player's details: the
--     RESTRICTIVE archive policy's USING rejects the archived row for
--     a non-admin. Owner/admin can. Understood cost, not a bug.
--   * Only the author (or owner/admin) can DELETE an evaluation or
--     coaching note; any member coach can EDIT another coach's
--     evaluation scores (shared roster). Coaching-note UPDATE is
--     author-or-admin (the app never writes notes today).
--   * Column-unrestricted member writes within an org (e.g. a coach
--     zeroing lessons_used or forging a ledger row via the API) remain
--     possible for a shared-roster club; B3 closes the cross-org
--     dimension only. Constraining columns is a P2 decision.
--
-- WHAT IT DOES NOT DO:
--   * No table changes, no new columns, no status CHECK (see Notes).
--     lesson_attendance and package_transactions still have no
--     organization_id — 02-organization-id-optional.sql is NOT part
--     of P1 and must NOT be run with this file.
--   * No change to record_lesson / apply_lesson_status or
--     is_org_member() — read-back (j) verifies their exact live
--     definitions instead of assuming them.
--   * No signup/billing. Lesson deletion is NOT restricted.
--
-- HOW TO RUN (Supabase SQL Editor):
--   1. TEST project first; dashboard ref tjyywjuooljbixqomhjx.
--   2. Paste this whole file, Run. Expect no errors. Run it a SECOND
--      time; expect no errors again (B1 idempotency proof).
--   3. Run readbacks-a-to-i.sql; expect every value in its header:
--      29 policies (organizations 1, coach_memberships 1, players 6,
--      lessons 4, lesson_attendance 1, lesson_packages 4,
--      package_transactions 4, evaluations 4, coaching_notes 4), all
--      TO authenticated, no ALL except lesson_attendance; RLS on all
--      9 tables; 13 triggers created by this file, all enabled;
--      authenticated grant matrix exactly 30 grants (SELECT on
--      organizations + coach_memberships, SELECT/INSERT/UPDATE/DELETE
--      on the other 7), anon and PUBLIC zero.
--   4. LIVE only through p1-live-deploy-plan.md gates.
-- ============================================================================

begin;

-- ============================================================================
-- 0. Enable RLS on all 9 tables FIRST, inside the transaction, before
--    any policy or grant change (B2). If RLS were off on a live table,
--    policies would be inert while widened grants took effect.
-- ============================================================================

alter table public.organizations enable row level security;
alter table public.coach_memberships enable row level security;
alter table public.players enable row level security;
alter table public.lessons enable row level security;
alter table public.lesson_attendance enable row level security;
alter table public.lesson_packages enable row level security;
alter table public.package_transactions enable row level security;
alter table public.evaluations enable row level security;
alter table public.coaching_notes enable row level security;

-- ============================================================================
-- 1. is_org_admin() — owner or admin of an org (SECURITY DEFINER, like
--    is_org_member(), so it can read coach_memberships without recursing
--    through that table's own SELECT policy). Role matched after
--    trim+lower (B2: 'Owner ' must not silently demote); anything else,
--    including NULL, is not an admin.
-- ============================================================================

create or replace function public.is_org_admin(org_id uuid)
returns boolean
language sql
stable security definer
set search_path to 'public'
as $function$
    select exists (
        select 1
        from public.coach_memberships
        where organization_id = org_id
          and user_id = auth.uid()
          and lower(btrim(role)) in ('owner', 'admin')
    );
$function$;

-- EXECUTE hygiene for this function is in §7 (revoke PUBLIC/anon, grant
-- authenticated), after all functions exist.

-- ============================================================================
-- 2. Guard trigger functions (B3 + coach attribution).
--    prevent_coach_reattribution / prevent_org_change read only NEW/OLD,
--    so no SECURITY DEFINER; search_path pinned anyway.
--    validate_parent_org_* read parent rows, so SECURITY DEFINER with
--    pinned search_path and qualified names, bypassing RLS on the
--    parent tables (a coach must not be able to hide a cross-org
--    parent behind RLS invisibility).
-- ============================================================================

create or replace function public.prevent_coach_reattribution()
returns trigger
language plpgsql
set search_path to 'public'
as $function$
begin
  if new.coach_user_id is distinct from old.coach_user_id then
    raise exception 'coach_user_id cannot be changed (was %, new %)',
      old.coach_user_id, new.coach_user_id;
  end if;
  return new;
end;
$function$;

-- organization_id is immutable: ANY change raises, including
-- NULL -> value and value -> NULL (B3 decision). Fires for every
-- updater, owner/admin included.
create or replace function public.prevent_org_change()
returns trigger
language plpgsql
set search_path to 'public'
as $function$
begin
  if new.organization_id is distinct from old.organization_id then
    raise exception 'organization_id cannot be changed on % (was %, new %)',
      tg_table_name, old.organization_id, new.organization_id;
  end if;
  return new;
end;
$function$;

create or replace function public.validate_parent_org_evaluations()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if new.player_id is not null and not exists (
    select 1 from public.players p
    where p.id = new.player_id
      and p.organization_id = new.organization_id
  ) then
    raise exception 'evaluations.player_id % does not belong to organization_id %',
      new.player_id, new.organization_id;
  end if;
  return new;
end;
$function$;

create or replace function public.validate_parent_org_coaching_notes()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if new.player_id is not null and not exists (
    select 1 from public.players p
    where p.id = new.player_id
      and p.organization_id = new.organization_id
  ) then
    raise exception 'coaching_notes.player_id % does not belong to organization_id %',
      new.player_id, new.organization_id;
  end if;
  if new.lesson_id is not null and not exists (
    select 1 from public.lessons l
    where l.id = new.lesson_id
      and l.organization_id = new.organization_id
  ) then
    raise exception 'coaching_notes.lesson_id % does not belong to organization_id %',
      new.lesson_id, new.organization_id;
  end if;
  return new;
end;
$function$;

create or replace function public.validate_parent_org_lesson_packages()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if new.player_id is not null and not exists (
    select 1 from public.players p
    where p.id = new.player_id
      and p.organization_id = new.organization_id
  ) then
    raise exception 'lesson_packages.player_id % does not belong to organization_id %',
      new.player_id, new.organization_id;
  end if;
  return new;
end;
$function$;

-- package_transactions has no organization_id: the package defines the
-- org, and lesson/player parents must share it. Covers INSERT and
-- parent-repointing UPDATEs of package_id / lesson_id / player_id.
create or replace function public.validate_parent_org_package_transactions()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_org uuid;
begin
  if new.package_id is null then
    raise exception 'package_transactions.package_id must not be null';
  end if;
  select p.organization_id into v_org
  from public.lesson_packages p
  where p.id = new.package_id;
  if not found then
    raise exception 'package_transactions.package_id % not found', new.package_id;
  end if;
  if new.lesson_id is not null and not exists (
    select 1 from public.lessons l
    where l.id = new.lesson_id
      and l.organization_id = v_org
  ) then
    raise exception 'package_transactions.lesson_id % does not belong to the package organization %',
      new.lesson_id, v_org;
  end if;
  if new.player_id is not null and not exists (
    select 1 from public.players pl
    where pl.id = new.player_id
      and pl.organization_id = v_org
  ) then
    raise exception 'package_transactions.player_id % does not belong to the package organization %',
      new.player_id, v_org;
  end if;
  return new;
end;
$function$;

-- lesson_attendance has no organization_id: the lesson defines the org,
-- and the player must share it. Covers INSERT and repointing UPDATEs.
create or replace function public.validate_parent_org_lesson_attendance()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_org uuid;
begin
  if new.lesson_id is null then
    raise exception 'lesson_attendance.lesson_id must not be null';
  end if;
  select l.organization_id into v_org
  from public.lessons l
  where l.id = new.lesson_id;
  if not found then
    raise exception 'lesson_attendance.lesson_id % not found', new.lesson_id;
  end if;
  if new.player_id is not null and not exists (
    select 1 from public.players pl
    where pl.id = new.player_id
      and pl.organization_id = v_org
  ) then
    raise exception 'lesson_attendance.player_id % does not belong to the lesson organization %',
      new.player_id, v_org;
  end if;
  return new;
end;
$function$;

-- ============================================================================
-- 3. Policies. Every policy TO authenticated (B9); every CREATE POLICY
--    immediately preceded by DROP POLICY IF EXISTS for the same name
--    (B1). Previously untouched policies are recreated with identical
--    expressions so their role is no longer PUBLIC by default.
--    Old ALL / member-delete policy names are dropped first.
-- ============================================================================

-- --- organizations (1) ---
drop policy if exists "Members can view their organizations" on public.organizations;
create policy "Members can view their organizations"
  on public.organizations for select
  to authenticated
  using (public.is_org_member(id));

-- --- coach_memberships (1) ---
drop policy if exists "Members can view organization memberships" on public.coach_memberships;
create policy "Members can view organization memberships"
  on public.coach_memberships for select
  to authenticated
  using (public.is_org_member(organization_id));

-- --- players (6): view/add/update member-wide, delete owner/admin,
-- --- restrictive archive guard on UPDATE and on INSERT (pre-archived).
drop policy if exists "Members can delete players" on public.players;

drop policy if exists "Members can view players" on public.players;
create policy "Members can view players"
  on public.players for select
  to authenticated
  using (public.is_org_member(organization_id));

drop policy if exists "Members can add players" on public.players;
create policy "Members can add players"
  on public.players for insert
  to authenticated
  with check (public.is_org_member(organization_id));

drop policy if exists "Members can update players" on public.players;
create policy "Members can update players"
  on public.players for update
  to authenticated
  using (public.is_org_member(organization_id))
  with check (public.is_org_member(organization_id));

drop policy if exists "Owners/admins can delete players" on public.players;
create policy "Owners/admins can delete players"
  on public.players for delete
  to authenticated
  using (public.is_org_admin(organization_id));

-- Archive/restore guard. lower(btrim(coalesce(status,''))): NULL status
-- is treated as not-archived (coach edits pass), and 'Archived' /
-- ' archived ' cannot slip past a coach. No status CHECK is added in
-- this file (live values unverified — read-back (n) + deploy-plan gate).
drop policy if exists "Only owners/admins may archive or restore players" on public.players;
create policy "Only owners/admins may archive or restore players"
  on public.players as restrictive for update
  to authenticated
  using (lower(btrim(coalesce(status, ''))) <> 'archived'
         or public.is_org_admin(organization_id))
  with check (lower(btrim(coalesce(status, ''))) <> 'archived'
              or public.is_org_admin(organization_id));

drop policy if exists "Only owners/admins may add archived players" on public.players;
create policy "Only owners/admins may add archived players"
  on public.players as restrictive for insert
  to authenticated
  with check (lower(btrim(coalesce(status, ''))) <> 'archived'
              or public.is_org_admin(organization_id));

-- --- lessons (4): INSERT requires coach = caller; rest member-wide. ---
drop policy if exists "Members can view lessons" on public.lessons;
create policy "Members can view lessons"
  on public.lessons for select
  to authenticated
  using (public.is_org_member(organization_id));

drop policy if exists "Members can add lessons" on public.lessons;
create policy "Members can add lessons"
  on public.lessons for insert
  to authenticated
  with check (public.is_org_member(organization_id)
              and coach_user_id = auth.uid());

drop policy if exists "Members can update lessons" on public.lessons;
create policy "Members can update lessons"
  on public.lessons for update
  to authenticated
  using (public.is_org_member(organization_id))
  with check (public.is_org_member(organization_id));

drop policy if exists "Members can delete lessons" on public.lessons;
create policy "Members can delete lessons"
  on public.lessons for delete
  to authenticated
  using (public.is_org_member(organization_id));

-- --- lesson_attendance (1): via-parent ALL, kept by design. ---
drop policy if exists "Members can manage attendance" on public.lesson_attendance;
create policy "Members can manage attendance"
  on public.lesson_attendance for all
  to authenticated
  using (exists (select 1 from public.lessons l
                 where l.id = lesson_attendance.lesson_id
                   and public.is_org_member(l.organization_id)))
  with check (exists (select 1 from public.lessons l
                      where l.id = lesson_attendance.lesson_id
                        and public.is_org_member(l.organization_id)));

-- --- lesson_packages (4): DELETE owner/admin only. ---
drop policy if exists "Members can manage packages" on public.lesson_packages;

drop policy if exists "Members can view packages" on public.lesson_packages;
create policy "Members can view packages"
  on public.lesson_packages for select
  to authenticated
  using (public.is_org_member(organization_id));

drop policy if exists "Members can add packages" on public.lesson_packages;
create policy "Members can add packages"
  on public.lesson_packages for insert
  to authenticated
  with check (public.is_org_member(organization_id));

drop policy if exists "Members can update packages" on public.lesson_packages;
create policy "Members can update packages"
  on public.lesson_packages for update
  to authenticated
  using (public.is_org_member(organization_id))
  with check (public.is_org_member(organization_id));

drop policy if exists "Owners/admins can delete packages" on public.lesson_packages;
create policy "Owners/admins can delete packages"
  on public.lesson_packages for delete
  to authenticated
  using (public.is_org_admin(organization_id));

-- --- package_transactions (4): UPDATE/DELETE owner/admin only. ---
drop policy if exists "Members can manage package transactions" on public.package_transactions;

drop policy if exists "Members can view package transactions" on public.package_transactions;
create policy "Members can view package transactions"
  on public.package_transactions for select
  to authenticated
  using (exists (select 1 from public.lesson_packages p
                 where p.id = package_transactions.package_id
                   and public.is_org_member(p.organization_id)));

drop policy if exists "Members can add package transactions" on public.package_transactions;
create policy "Members can add package transactions"
  on public.package_transactions for insert
  to authenticated
  with check (exists (select 1 from public.lesson_packages p
                      where p.id = package_transactions.package_id
                        and public.is_org_member(p.organization_id)));

drop policy if exists "Owners/admins can update package transactions" on public.package_transactions;
create policy "Owners/admins can update package transactions"
  on public.package_transactions for update
  to authenticated
  using (exists (select 1 from public.lesson_packages p
                 where p.id = package_transactions.package_id
                   and public.is_org_admin(p.organization_id)))
  with check (exists (select 1 from public.lesson_packages p
                      where p.id = package_transactions.package_id
                        and public.is_org_admin(p.organization_id)));

drop policy if exists "Owners/admins can delete package transactions" on public.package_transactions;
create policy "Owners/admins can delete package transactions"
  on public.package_transactions for delete
  to authenticated
  using (exists (select 1 from public.lesson_packages p
                 where p.id = package_transactions.package_id
                   and public.is_org_admin(p.organization_id)));

-- --- evaluations (4): INSERT coach = caller, DELETE author-or-admin. ---
drop policy if exists "Members can manage evaluations" on public.evaluations;

drop policy if exists "Members can view evaluations" on public.evaluations;
create policy "Members can view evaluations"
  on public.evaluations for select
  to authenticated
  using (public.is_org_member(organization_id));

drop policy if exists "Coaches can add their own evaluations" on public.evaluations;
create policy "Coaches can add their own evaluations"
  on public.evaluations for insert
  to authenticated
  with check (public.is_org_member(organization_id)
              and coach_user_id = auth.uid());

drop policy if exists "Members can update evaluations" on public.evaluations;
create policy "Members can update evaluations"
  on public.evaluations for update
  to authenticated
  using (public.is_org_member(organization_id))
  with check (public.is_org_member(organization_id));

drop policy if exists "Authors/admins can delete evaluations" on public.evaluations;
create policy "Authors/admins can delete evaluations"
  on public.evaluations for delete
  to authenticated
  using (public.is_org_member(organization_id)
         and (coach_user_id = auth.uid()
              or public.is_org_admin(organization_id)));

-- --- coaching_notes (4): INSERT coach = caller,
-- --- UPDATE/DELETE author-or-admin. ---
drop policy if exists "Members can manage coaching notes" on public.coaching_notes;

drop policy if exists "Members can view coaching notes" on public.coaching_notes;
create policy "Members can view coaching notes"
  on public.coaching_notes for select
  to authenticated
  using (public.is_org_member(organization_id));

drop policy if exists "Coaches can add their own coaching notes" on public.coaching_notes;
create policy "Coaches can add their own coaching notes"
  on public.coaching_notes for insert
  to authenticated
  with check (public.is_org_member(organization_id)
              and coach_user_id = auth.uid());

drop policy if exists "Authors/admins can update coaching notes" on public.coaching_notes;
create policy "Authors/admins can update coaching notes"
  on public.coaching_notes for update
  to authenticated
  using (public.is_org_member(organization_id)
         and (coach_user_id = auth.uid()
              or public.is_org_admin(organization_id)))
  with check (public.is_org_member(organization_id)
              and (coach_user_id = auth.uid()
                   or public.is_org_admin(organization_id)));

drop policy if exists "Authors/admins can delete coaching notes" on public.coaching_notes;
create policy "Authors/admins can delete coaching notes"
  on public.coaching_notes for delete
  to authenticated
  using (public.is_org_member(organization_id)
         and (coach_user_id = auth.uid()
              or public.is_org_admin(organization_id)));

-- ============================================================================
-- 4. Triggers (13 created by this file). Every CREATE TRIGGER is
--    immediately preceded by DROP TRIGGER IF EXISTS for the same
--    name/table (B1).
-- ============================================================================

-- Coach re-attribution: evaluations, coaching_notes, lessons.
drop trigger if exists prevent_coach_reattribution on public.evaluations;
create trigger prevent_coach_reattribution
  before update on public.evaluations
  for each row execute function public.prevent_coach_reattribution();

drop trigger if exists prevent_coach_reattribution on public.coaching_notes;
create trigger prevent_coach_reattribution
  before update on public.coaching_notes
  for each row execute function public.prevent_coach_reattribution();

drop trigger if exists prevent_coach_reattribution on public.lessons;
create trigger prevent_coach_reattribution
  before update on public.lessons
  for each row execute function public.prevent_coach_reattribution();

-- Org immutability (B3): the 5 tables carrying organization_id that a
-- dual-org member could otherwise move rows between.
-- (organizations.id and coach_memberships are not row-movable in this
-- sense; membership writes have no authenticated grant/policy at all.)
drop trigger if exists prevent_org_change on public.players;
create trigger prevent_org_change
  before update on public.players
  for each row execute function public.prevent_org_change();

drop trigger if exists prevent_org_change on public.lessons;
create trigger prevent_org_change
  before update on public.lessons
  for each row execute function public.prevent_org_change();

drop trigger if exists prevent_org_change on public.evaluations;
create trigger prevent_org_change
  before update on public.evaluations
  for each row execute function public.prevent_org_change();

drop trigger if exists prevent_org_change on public.coaching_notes;
create trigger prevent_org_change
  before update on public.coaching_notes
  for each row execute function public.prevent_org_change();

drop trigger if exists prevent_org_change on public.lesson_packages;
create trigger prevent_org_change
  before update on public.lesson_packages
  for each row execute function public.prevent_org_change();

-- Parent-org validation (B3): INSERT and UPDATE, so parent repointing
-- is covered by the same check as initial insert.
drop trigger if exists validate_parent_org on public.evaluations;
create trigger validate_parent_org
  before insert or update on public.evaluations
  for each row execute function public.validate_parent_org_evaluations();

drop trigger if exists validate_parent_org on public.coaching_notes;
create trigger validate_parent_org
  before insert or update on public.coaching_notes
  for each row execute function public.validate_parent_org_coaching_notes();

drop trigger if exists validate_parent_org on public.lesson_packages;
create trigger validate_parent_org
  before insert or update on public.lesson_packages
  for each row execute function public.validate_parent_org_lesson_packages();

drop trigger if exists validate_parent_org on public.package_transactions;
create trigger validate_parent_org
  before insert or update on public.package_transactions
  for each row execute function public.validate_parent_org_package_transactions();

drop trigger if exists validate_parent_org on public.lesson_attendance;
create trigger validate_parent_org
  before insert or update on public.lesson_attendance
  for each row execute function public.validate_parent_org_lesson_attendance();

-- ============================================================================
-- 5. Table grants — exact intended matrix (B9), applied AFTER RLS
--    enable + policies, inside the same transaction.
--    authenticated: SELECT on organizations + coach_memberships;
--    SELECT/INSERT/UPDATE/DELETE on the other 7 tables (30 grants).
--    anon and PUBLIC: nothing. TRUNCATE/REFERENCES/TRIGGER: nobody
--    via these roles (TRUNCATE is not RLS-bound).
-- ============================================================================

revoke all on public.organizations, public.coach_memberships, public.players,
  public.lessons, public.lesson_attendance, public.lesson_packages,
  public.package_transactions, public.evaluations, public.coaching_notes
  from public, anon;

revoke truncate, references, trigger
  on public.organizations, public.coach_memberships, public.players,
  public.lessons, public.lesson_attendance, public.lesson_packages,
  public.package_transactions, public.evaluations, public.coaching_notes
  from authenticated;

revoke insert, update, delete
  on public.organizations, public.coach_memberships
  from authenticated;

grant select on public.organizations, public.coach_memberships
  to authenticated;

grant select, insert, update, delete
  on public.players, public.lessons, public.lesson_attendance,
  public.lesson_packages, public.package_transactions,
  public.evaluations, public.coaching_notes
  to authenticated;

-- ============================================================================
-- 6. Function EXECUTE hygiene (B9): no PUBLIC/anon EXECUTE on any new
--    function. authenticated keeps EXECUTE only where policies call it
--    (is_org_admin). Trigger functions fire without an EXECUTE grant,
--    so authenticated gets none on them either.
-- ============================================================================

revoke execute on function public.is_org_admin(uuid)
  from public, anon;
grant execute on function public.is_org_admin(uuid)
  to authenticated;

revoke execute on function public.prevent_coach_reattribution()
  from public, anon, authenticated;
revoke execute on function public.prevent_org_change()
  from public, anon, authenticated;
revoke execute on function public.validate_parent_org_evaluations()
  from public, anon, authenticated;
revoke execute on function public.validate_parent_org_coaching_notes()
  from public, anon, authenticated;
revoke execute on function public.validate_parent_org_lesson_packages()
  from public, anon, authenticated;
revoke execute on function public.validate_parent_org_package_transactions()
  from public, anon, authenticated;
revoke execute on function public.validate_parent_org_lesson_attendance()
  from public, anon, authenticated;

commit;

-- End of atomic DDL. Next step: readbacks-a-to-i.sql, checks (a)-(n).
-- In TEST, run this file a second time first (must succeed), then the
-- read-backs. In LIVE, only through p1-live-deploy-plan.md gates.
