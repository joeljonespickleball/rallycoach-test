-- ============================================================================
-- RallyCoach v78 scheduling MVP -- LIVE PROJECT
-- ============================================================================
-- Run ONLY in the live RallyCoach Supabase project, ref
-- svwixvsafqhcvaoeplkm (https://svwixvsafqhcvaoeplkm.supabase.co),
-- and ONLY after gates G1+G2 in DEPLOY-PLAN.md (G1: Joel go for
-- backup capture + read-only checks, reported; G2: Joel go for this SQL).
--
-- *** STOP AND CHECK THE REF IN THE DASHBOARD URL BEFORE RUNNING. ***
-- If the project ref in the URL is not svwixvsafqhcvaoeplkm, do not
-- run this file. In particular, never run it in the test project:
-- this is the live copy of the file that already ran twice there.
--
-- Gate warnings:
--   * G1 first: backup capture (counts + exports, DEPLOY-PLAN.md)
--     saved, verified and reported to Joel. Free Plan = NO project
--     backups; the exports are a partial safety copy, NOT a tested
--     full restore (auth logins/passwords are not exported).
--   * G2: Joel has tapped go for this SQL. Run the whole file, then
--     run it a SECOND time (idempotent), then re-run the read-backs
--     separately and quote them in full to Joel before gate G3 (app
--     upload). No G2 tap = do not run this file.
--   * Deploy order: this SQL FIRST, app second. The v78 app
--     verifyCols-checks the new tables at sign-in and will block
--     access if they do not exist yet.
--   * Single transaction (begin/commit below): a mid-file error rolls
--     everything back; fix the cause, re-run the whole file.
--
-- What this does:
--   1. scheduled_lessons + scheduled_lesson_players (design Option B:
--      pending lessons physically separate from public.lessons, so no
--      existing count/list/sync can see them before Complete).
--   2. RLS enabled on both tables BEFORE any grant, policies copied from
--      the P1 lessons / lesson_attendance pattern (authenticated only,
--      anon/PUBLIC zero), org + coach immutability triggers, and a
--      parent-org validation trigger for scheduled_lesson_players.
--      prevent_org_change / prevent_coach_reattribution are recreated
--      with the exact P1 bodies already live (create or replace,
--      identical definitions -- verified under G1, see UNVERIFIED-LIVE.md).
--   3. schedule_lesson(...) RPC: atomic create (lesson + players),
--      idempotent on the client-generated UUID, membership + coach +
--      player-org checks. With p_replace = true it atomically edits an
--      existing scheduled lesson and replaces its player set (the app's
--      offline queue has no delete job type, so player-set edits need
--      this; a verified lesson whose court slot / lesson start /
--      location changes is reset server-side to
--      confirmed_waiting_email with a fresh confirmed_at).
--
-- Late cancel / no-show (Joel, Dec 19, 2026: deduct/charge like a
-- cancelled logged lesson) needs NO new RPC: the existing
-- record_lesson signature already supports it. The app calls
-- record_lesson with p_lesson_id = scheduled_lessons.id (same UUID),
-- p_status = 'cancelled', p_cancellation_timing = 'within_24h' and
-- per-player p_player_payments (Package deducts 1 credit, non-Package
-- records the charge amount). record_lesson returns early when the
-- lesson id already exists in the org, so a retry / offline replay
-- cannot double-deduct. Cancelling more than 24h ahead does not call
-- record_lesson at all: no logged lesson, no deduction.
-- Complete uses the same same-UUID record_lesson path with
-- p_status = 'completed', then the existing step-2 payment screen and
-- apply_lesson_status (ledger-net, at most 1 credit per player).
--
-- Fix round (independent review B1/B2/S1-S10, Dec 19, 2026): the app
-- side carries most fixes (reconcile ignores 'deleted', re-conversion
-- after Restore syncs payment fields + apply_lesson_status, charge
-- validation, no-show gate, queue ordering + expected-state guards).
-- SQL-side: p_replace=true on a non-existent id now errors instead of
-- creating; a confirmed lesson whose lesson_start moves gets a fresh
-- confirmed_at (new court, fresh chasing clock); converted_lesson_id
-- FK is ON DELETE NO ACTION (see table comment); EXECUTE revoked on
-- the two guard trigger functions, matching P1.
--
-- Proven before live: exact test file run twice on the test project
-- Dec 19, 2026 (read-backs: 2 tables RLS on, 5 authenticated policies,
-- 8 authenticated grants, anon/PUBLIC zero) and Joel's test phone
-- check passed (checks 1-9, 12). This live file differs from the test
-- file only in this header and one comment (see DIFF.md); the exact
-- live file is re-proven on local Postgres in proof/.
-- ============================================================================

begin;

-- ============================================================================
-- 1. Tables
-- ============================================================================

create table if not exists public.scheduled_lessons (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  coach_user_id uuid not null,
  state text not null
    check (state in ('waiting_court', 'waiting_confirm',
                     'confirmed_waiting_email', 'verified_upcoming',
                     'done_logged', 'cancelled')),
  entry_type text not null
    check (entry_type in ('inquiry', 'court_booked', 'calendly')),
  is_clinic boolean not null default false,
  lesson_type text not null
    check (lesson_type in ('Private', 'Semi-Private', '3 & Me',
                           '4 & a Referee', 'Group/Clinic')),
  title text,
  group_name text,
  court_slot_start timestamptz not null,
  court_slot_end timestamptz not null,
  lesson_start timestamptz not null,
  duration_minutes integer not null check (duration_minutes > 0 and duration_minutes <= 480),
  location text,
  price_per_player numeric check (price_per_player is null or price_per_player >= 0),
  expected_total numeric check (expected_total is null or expected_total >= 0),
  calendar_status text not null default 'not_added'
    check (calendar_status in ('not_added', 'added_by_joel', 'added_by_calendly')),
  calendar_event_id text,
  court_booked_at timestamptz,
  confirmed_at timestamptz,
  verified_at timestamptz,
  verified_source text
    check (verified_source is null or verified_source in ('manual', 'email_auto')),
  last_contacted_at timestamptz,
  completed_at timestamptz,
  -- ON DELETE NO ACTION, deliberately not SET NULL: done_logged
  -- requires converted_lesson_id non-null (consistency check below),
  -- so SET NULL would make hard-deleting a converted logged lesson
  -- fail on the check constraint with a confusing error. NO ACTION
  -- fails cleanly on the FK instead, and because the check runs at
  -- statement end, deleting the whole organization still cascades
  -- both tables away together. The app deletes logged lessons by
  -- status, never by row, so this only bites API/cleanup paths,
  -- which must delete the scheduled row first.
  converted_lesson_id uuid
    constraint scheduled_lessons_converted_lesson_fk
    references public.lessons (id) on delete no action,
  cancelled_at timestamptz,
  cancellation_timing text
    check (cancellation_timing is null
           or cancellation_timing in ('within_24h', 'more_than_24h')),
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint scheduled_lessons_slot_order
    check (court_slot_end > court_slot_start),
  -- Same-UUID conversion: a converted lesson is always this row's id.
  constraint scheduled_lessons_converted_is_self
    check (converted_lesson_id is null or converted_lesson_id = id),
  -- confirmed_at is required from confirmed_waiting_email onward and
  -- must be null while still waiting (the 24h flag can never fire
  -- before Joel confirms, by construction).
  constraint scheduled_lessons_confirmed_consistency
    check (
      (state in ('waiting_court', 'waiting_confirm') and confirmed_at is null)
      or (state in ('confirmed_waiting_email', 'verified_upcoming', 'done_logged')
          and confirmed_at is not null)
      or state = 'cancelled'
    ),
  -- verified_at/source: required for verified_upcoming, forbidden
  -- before verification; done_logged may or may not have been verified
  -- (Complete from confirmed_waiting_email is allowed with a warning).
  constraint scheduled_lessons_verified_consistency
    check (
      (state = 'verified_upcoming' and verified_at is not null and verified_source is not null)
      or (state in ('waiting_court', 'waiting_confirm', 'confirmed_waiting_email')
          and verified_at is null and verified_source is null)
      or state in ('done_logged', 'cancelled')
    ),
  -- converted_lesson_id: required iff done_logged; a late-cancelled row
  -- also carries it (the cancelled logged lesson); pre-done rows never.
  constraint scheduled_lessons_converted_consistency
    check (
      (state = 'done_logged' and converted_lesson_id is not null)
      or (state in ('waiting_court', 'waiting_confirm',
                    'confirmed_waiting_email', 'verified_upcoming')
          and converted_lesson_id is null)
      or state = 'cancelled'
    ),
  constraint scheduled_lessons_cancelled_consistency
    check (
      (state = 'cancelled' and cancelled_at is not null and cancellation_timing is not null)
      or (state <> 'cancelled' and cancelled_at is null and cancellation_timing is null)
    ),
  constraint scheduled_lessons_completed_consistency
    check (state <> 'done_logged' or completed_at is not null)
);

-- If this file's pre-fix version already created the table with
-- ON DELETE SET NULL, normalise the FK on re-run (create table if not
-- exists above would otherwise keep the old delete behaviour).
do $$
begin
  if exists (select 1 from pg_constraint
             where conrelid = 'public.scheduled_lessons'::regclass
               and conname in ('scheduled_lessons_converted_lesson_id_fkey',
                               'scheduled_lessons_converted_lesson_fk')
               and confdeltype <> 'a') then
    alter table public.scheduled_lessons
      drop constraint if exists scheduled_lessons_converted_lesson_id_fkey;
    alter table public.scheduled_lessons
      drop constraint if exists scheduled_lessons_converted_lesson_fk;
    alter table public.scheduled_lessons
      add constraint scheduled_lessons_converted_lesson_fk
      foreign key (converted_lesson_id)
      references public.lessons (id) on delete no action;
  end if;
end $$;

create table if not exists public.scheduled_lesson_players (
  id uuid primary key default gen_random_uuid(),
  scheduled_lesson_id uuid not null
    references public.scheduled_lessons (id) on delete cascade,
  player_id uuid not null references public.players (id) on delete cascade,
  is_organizer boolean not null default false,
  expected_payment_method text
    check (expected_payment_method is null
           or expected_payment_method in
              ('Cash', 'E-transfer', 'Card', 'Package', 'Other', 'Unpaid')),
  expected_amount numeric check (expected_amount is null or expected_amount >= 0),
  created_at timestamptz not null default now(),
  unique (scheduled_lesson_id, player_id)
);

-- Exactly one organizer per scheduled lesson (at most one enforced here;
-- at least one is enforced by schedule_lesson, the only creation path
-- the app uses).
create unique index if not exists scheduled_lesson_one_organizer_idx
  on public.scheduled_lesson_players (scheduled_lesson_id)
  where is_organizer;

create index if not exists scheduled_lessons_org_state_idx
  on public.scheduled_lessons (organization_id, state, lesson_start);
create index if not exists scheduled_lesson_players_lesson_idx
  on public.scheduled_lesson_players (scheduled_lesson_id);
create index if not exists scheduled_lesson_players_player_idx
  on public.scheduled_lesson_players (player_id);

-- ============================================================================
-- 2. RLS FIRST, before any policy or grant change (P1 B2 lesson).
-- ============================================================================

alter table public.scheduled_lessons enable row level security;
alter table public.scheduled_lesson_players enable row level security;

-- ============================================================================
-- 3. Guard trigger functions. prevent_org_change /
--    prevent_coach_reattribution are recreated with the exact P1 bodies
--    so this file is self-contained (identical to the P1 bodies
--    already live; create or replace changes nothing if they match).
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

-- scheduled_lesson_players has no organization_id: the scheduled lesson
-- defines the org, and the player must share it (same shape as P1's
-- validate_parent_org_lesson_attendance).
create or replace function public.validate_parent_org_scheduled_lesson_players()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_org uuid;
begin
  if new.scheduled_lesson_id is null then
    raise exception 'scheduled_lesson_players.scheduled_lesson_id must not be null';
  end if;
  select s.organization_id into v_org
  from public.scheduled_lessons s
  where s.id = new.scheduled_lesson_id;
  if not found then
    raise exception 'scheduled_lesson_players.scheduled_lesson_id % not found',
      new.scheduled_lesson_id;
  end if;
  if new.player_id is not null and not exists (
    select 1 from public.players pl
    where pl.id = new.player_id
      and pl.organization_id = v_org
  ) then
    raise exception 'scheduled_lesson_players.player_id % does not belong to the scheduled lesson organization %',
      new.player_id, v_org;
  end if;
  return new;
end;
$function$;

create or replace function public.scheduled_lessons_set_updated_at()
returns trigger
language plpgsql
set search_path to 'public'
as $function$
begin
  new.updated_at = now();
  return new;
end;
$function$;

-- ============================================================================
-- 4. Policies — P1 lessons pattern: 4 on scheduled_lessons (INSERT
--    requires coach = caller; SELECT/UPDATE/DELETE member-wide), 1
--    via-parent ALL on scheduled_lesson_players (like lesson_attendance).
--    Every policy TO authenticated.
-- ============================================================================

drop policy if exists "Members can view scheduled lessons" on public.scheduled_lessons;
create policy "Members can view scheduled lessons"
  on public.scheduled_lessons for select
  to authenticated
  using (public.is_org_member(organization_id));

drop policy if exists "Members can add scheduled lessons" on public.scheduled_lessons;
create policy "Members can add scheduled lessons"
  on public.scheduled_lessons for insert
  to authenticated
  with check (public.is_org_member(organization_id)
              and coach_user_id = auth.uid());

drop policy if exists "Members can update scheduled lessons" on public.scheduled_lessons;
create policy "Members can update scheduled lessons"
  on public.scheduled_lessons for update
  to authenticated
  using (public.is_org_member(organization_id))
  with check (public.is_org_member(organization_id));

drop policy if exists "Members can delete scheduled lessons" on public.scheduled_lessons;
create policy "Members can delete scheduled lessons"
  on public.scheduled_lessons for delete
  to authenticated
  using (public.is_org_member(organization_id));

drop policy if exists "Members can manage scheduled lesson players" on public.scheduled_lesson_players;
create policy "Members can manage scheduled lesson players"
  on public.scheduled_lesson_players for all
  to authenticated
  using (exists (select 1 from public.scheduled_lessons s
                 where s.id = scheduled_lesson_players.scheduled_lesson_id
                   and public.is_org_member(s.organization_id)))
  with check (exists (select 1 from public.scheduled_lessons s
                      where s.id = scheduled_lesson_players.scheduled_lesson_id
                        and public.is_org_member(s.organization_id)));

-- ============================================================================
-- 5. Triggers (org/coach immutability, parent-org, updated_at).
-- ============================================================================

drop trigger if exists prevent_coach_reattribution on public.scheduled_lessons;
create trigger prevent_coach_reattribution
  before update on public.scheduled_lessons
  for each row execute function public.prevent_coach_reattribution();

drop trigger if exists prevent_org_change on public.scheduled_lessons;
create trigger prevent_org_change
  before update on public.scheduled_lessons
  for each row execute function public.prevent_org_change();

drop trigger if exists validate_parent_org on public.scheduled_lesson_players;
create trigger validate_parent_org
  before insert or update on public.scheduled_lesson_players
  for each row execute function public.validate_parent_org_scheduled_lesson_players();

drop trigger if exists scheduled_lessons_set_updated_at on public.scheduled_lessons;
create trigger scheduled_lessons_set_updated_at
  before update on public.scheduled_lessons
  for each row execute function public.scheduled_lessons_set_updated_at();

-- ============================================================================
-- 6. schedule_lesson RPC — atomic create / edit, idempotent on client UUID.
--    Modelled on record_lesson: SECURITY INVOKER (RLS is the boundary),
--    membership + coach + player-org checks inside.
--    p_players: jsonb array of
--      {"player_id": uuid, "is_organizer": bool,
--       "expected_payment_method": text|null, "expected_amount": numeric|null}
--    Create (p_replace = false): if p_id already exists in the org,
--      return it unchanged (retry / offline replay safe).
--    Edit (p_replace = true): update the row and replace the player set
--      atomically. p_replace on a non-existent id ERRORS (it never
--      creates — a queued edit must not resurrect a deleted row).
--      State/timestamps are preserved server-side, except: a verified
--      lesson whose court slot / lesson start / location changes is
--      reset to confirmed_waiting_email with a fresh confirmed_at, and
--      a confirmed_waiting_email lesson whose lesson_start changes
--      gets a fresh confirmed_at (new court, fresh chasing clock).
--      Verified fields are cleared on a verified reset (the court
--      booking changed, so the old email no longer verifies it).
-- ============================================================================

create or replace function public.schedule_lesson(
  p_id uuid,
  p_organization_id uuid,
  p_coach_user_id uuid,
  p_state text,
  p_entry_type text,
  p_is_clinic boolean,
  p_lesson_type text,
  p_title text,
  p_group_name text,
  p_court_slot_start timestamptz,
  p_court_slot_end timestamptz,
  p_lesson_start timestamptz,
  p_duration_minutes integer,
  p_location text,
  p_price_per_player numeric,
  p_expected_total numeric,
  p_calendar_status text,
  p_court_booked_at timestamptz,
  p_confirmed_at timestamptz,
  p_notes text,
  p_players jsonb,
  p_replace boolean default false
) returns uuid
language plpgsql
security invoker
set search_path to 'public'
as $function$
declare
  v_existing public.scheduled_lessons%rowtype;
  v_player_count int;
  v_organizer_count int;
  v_distinct_count int;
  v_bad_player uuid;
  v_exists boolean;
begin
  if not public.is_org_member(p_organization_id) then
    raise exception 'Not a member of this organization';
  end if;
  if p_coach_user_id is distinct from auth.uid() then
    raise exception 'Coach must be the signed-in user';
  end if;
  if p_id is null then
    raise exception 'Scheduled lesson id is required';
  end if;

  select * into v_existing
  from public.scheduled_lessons
  where id = p_id and organization_id = p_organization_id
  for update;
  v_exists := found;

  if v_exists and not coalesce(p_replace, false) then
    return p_id;
  end if;

  if coalesce(p_replace, false) and not v_exists then
    raise exception 'Cannot edit scheduled lesson %: it does not exist in this organization', p_id;
  end if;

  -- Player set validation (create and edit alike).
  if p_players is null or jsonb_typeof(p_players) <> 'array'
     or jsonb_array_length(p_players) = 0 then
    raise exception 'At least one player is required';
  end if;
  select count(*),
         count(*) filter (where coalesce((x ->> 'is_organizer')::boolean, false)),
         count(distinct (x ->> 'player_id')::uuid)
    into v_player_count, v_organizer_count, v_distinct_count
  from jsonb_array_elements(p_players) as x;
  if v_organizer_count <> 1 then
    raise exception 'Exactly one organizer is required (got %)', v_organizer_count;
  end if;
  if v_distinct_count <> v_player_count then
    raise exception 'Duplicate player in scheduled lesson';
  end if;
  select (x ->> 'player_id')::uuid into v_bad_player
  from jsonb_array_elements(p_players) as x
  where not exists (
    select 1 from public.players pl
    where pl.id = (x ->> 'player_id')::uuid
      and pl.organization_id = p_organization_id
  )
  limit 1;
  if v_bad_player is not null then
    raise exception 'Player % does not belong to this organization', v_bad_player;
  end if;

  if not v_exists then
    -- Create: only the three entry states, consistent with entry type.
    if p_state not in ('waiting_court', 'waiting_confirm', 'confirmed_waiting_email') then
      raise exception 'Invalid initial state %', p_state;
    end if;
    if p_state = 'waiting_confirm' and p_entry_type <> 'court_booked' then
      raise exception 'waiting_confirm requires entry_type court_booked';
    end if;
    if p_state = 'waiting_court' and p_entry_type = 'court_booked' then
      raise exception 'court_booked entry cannot start in waiting_court';
    end if;
    if p_state = 'confirmed_waiting_email' and p_confirmed_at is null then
      raise exception 'confirmed_waiting_email requires confirmed_at';
    end if;
    if p_state <> 'confirmed_waiting_email' and p_confirmed_at is not null then
      raise exception 'confirmed_at must be null before confirmation';
    end if;

    insert into public.scheduled_lessons (
      id, organization_id, coach_user_id, state, entry_type, is_clinic,
      lesson_type, title, group_name, court_slot_start, court_slot_end,
      lesson_start, duration_minutes, location, price_per_player,
      expected_total, calendar_status, court_booked_at, confirmed_at, notes
    ) values (
      p_id, p_organization_id, p_coach_user_id, p_state, p_entry_type,
      coalesce(p_is_clinic, false), p_lesson_type,
      nullif(trim(p_title), ''), nullif(trim(p_group_name), ''),
      p_court_slot_start, p_court_slot_end, p_lesson_start,
      p_duration_minutes, nullif(trim(p_location), ''),
      p_price_per_player, p_expected_total,
      coalesce(p_calendar_status, 'not_added'),
      p_court_booked_at, p_confirmed_at, p_notes
    );
  else
    -- Edit: done lessons are terminal here (corrections happen on the
    -- logged lesson). Cancelled rows are restored via a plain update,
    -- not edited through this RPC.
    if v_existing.state in ('done_logged', 'cancelled') then
      raise exception 'Cannot edit a % scheduled lesson', v_existing.state;
    end if;
    update public.scheduled_lessons set
      is_clinic = coalesce(p_is_clinic, false),
      lesson_type = p_lesson_type,
      title = nullif(trim(p_title), ''),
      group_name = nullif(trim(p_group_name), ''),
      court_slot_start = p_court_slot_start,
      court_slot_end = p_court_slot_end,
      lesson_start = p_lesson_start,
      duration_minutes = p_duration_minutes,
      location = nullif(trim(p_location), ''),
      price_per_player = p_price_per_player,
      expected_total = p_expected_total,
      calendar_status = coalesce(p_calendar_status, calendar_status),
      notes = p_notes,
      state = case
        when v_existing.state = 'verified_upcoming' and (
               p_court_slot_start is distinct from v_existing.court_slot_start
               or p_court_slot_end is distinct from v_existing.court_slot_end
               or p_lesson_start is distinct from v_existing.lesson_start
               or nullif(trim(p_location), '') is distinct from v_existing.location)
        then 'confirmed_waiting_email'
        else v_existing.state end,
      confirmed_at = case
        when v_existing.state = 'verified_upcoming' and (
               p_court_slot_start is distinct from v_existing.court_slot_start
               or p_court_slot_end is distinct from v_existing.court_slot_end
               or p_lesson_start is distinct from v_existing.lesson_start
               or nullif(trim(p_location), '') is distinct from v_existing.location)
        then now()
        -- S8: confirmed (unverified) lesson moved to a new lesson
        -- start = new court booking to chase, so the 24h flag clock
        -- restarts from the edit, not the original confirmation.
        when v_existing.state = 'confirmed_waiting_email'
             and p_lesson_start is distinct from v_existing.lesson_start
        then now()
        else v_existing.confirmed_at end,
      verified_at = case
        when v_existing.state = 'verified_upcoming' and (
               p_court_slot_start is distinct from v_existing.court_slot_start
               or p_court_slot_end is distinct from v_existing.court_slot_end
               or p_lesson_start is distinct from v_existing.lesson_start
               or nullif(trim(p_location), '') is distinct from v_existing.location)
        then null
        else v_existing.verified_at end,
      verified_source = case
        when v_existing.state = 'verified_upcoming' and (
               p_court_slot_start is distinct from v_existing.court_slot_start
               or p_court_slot_end is distinct from v_existing.court_slot_end
               or p_lesson_start is distinct from v_existing.lesson_start
               or nullif(trim(p_location), '') is distinct from v_existing.location)
        then null
        else v_existing.verified_source end
    where id = p_id and organization_id = p_organization_id;

    delete from public.scheduled_lesson_players
    where scheduled_lesson_id = p_id;
  end if;

  insert into public.scheduled_lesson_players (
    scheduled_lesson_id, player_id, is_organizer,
    expected_payment_method, expected_amount
  )
  select p_id,
         (x ->> 'player_id')::uuid,
         coalesce((x ->> 'is_organizer')::boolean, false),
         nullif(x ->> 'expected_payment_method', ''),
         (x ->> 'expected_amount')::numeric
  from jsonb_array_elements(p_players) as x;

  return p_id;
end;
$function$;

-- ============================================================================
-- 7. Grants — authenticated only, anon/PUBLIC zero (P1 pattern), applied
--    after RLS + policies inside the same transaction.
-- ============================================================================

revoke all on public.scheduled_lessons, public.scheduled_lesson_players
  from public, anon;
revoke truncate, references, trigger
  on public.scheduled_lessons, public.scheduled_lesson_players
  from authenticated;
grant select, insert, update, delete
  on public.scheduled_lessons, public.scheduled_lesson_players
  to authenticated;

revoke execute on function public.schedule_lesson(
  uuid, uuid, uuid, text, text, boolean, text, text, text,
  timestamptz, timestamptz, timestamptz, integer, text, numeric, numeric,
  text, timestamptz, timestamptz, text, jsonb, boolean)
  from public, anon;
grant execute on function public.schedule_lesson(
  uuid, uuid, uuid, text, text, boolean, text, text, text,
  timestamptz, timestamptz, timestamptz, integer, text, numeric, numeric,
  text, timestamptz, timestamptz, text, jsonb, boolean)
  to authenticated;

revoke execute on function public.validate_parent_org_scheduled_lesson_players()
  from public, anon, authenticated;
revoke execute on function public.scheduled_lessons_set_updated_at()
  from public, anon, authenticated;
-- S9: same revoke P1 applies to the guard trigger functions this file
-- recreates (harmless if P1 already revoked them; required if it
-- has not run on this project).
revoke execute on function public.prevent_org_change()
  from public, anon, authenticated;
revoke execute on function public.prevent_coach_reattribution()
  from public, anon, authenticated;

commit;

-- ============================================================================
-- Read-backs (run after the file above; also safe to re-run).
-- Expect: 2 tables RLS on; 5 policies all TO authenticated;
-- authenticated grants = 8 (4 per table), anon/PUBLIC = 0;
-- schedule_lesson present with membership + coach checks.
-- ============================================================================

select relname as table_name, relrowsecurity as rls_enabled
from pg_class
where relname in ('scheduled_lessons', 'scheduled_lesson_players')
order by relname;

select tablename, policyname, cmd, roles
from pg_policies
where schemaname = 'public'
  and tablename in ('scheduled_lessons', 'scheduled_lesson_players')
order by tablename, policyname;

select table_name, grantee, privilege_type
from information_schema.role_table_grants
where table_schema = 'public'
  and table_name in ('scheduled_lessons', 'scheduled_lesson_players')
  and grantee in ('anon', 'authenticated', 'PUBLIC')
order by table_name, grantee, privilege_type;

select proname,
       pg_get_functiondef(oid) like '%is_org_member%' as has_membership_check,
       pg_get_functiondef(oid) like '%auth.uid()%' as checks_caller
from pg_proc
where proname = 'schedule_lesson';
