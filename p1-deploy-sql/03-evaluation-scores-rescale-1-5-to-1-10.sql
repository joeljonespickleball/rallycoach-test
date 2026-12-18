-- RallyCoach P1 — rescale existing evaluation scores from 1-5 to 1-10
--
-- CHANGE NOTE Dec 18, 2026 (independent review B6 + S11e + S6, stale
-- header fix): Part 2 now (1) sets a local lock_timeout and locks
-- public.evaluations in SHARE ROW EXCLUSIVE mode before anything else,
-- closing the concurrent-write race; (2) records a run-once marker row
-- 'p1-evaluation-scores-1-5-to-1-10' in public.schema_migrations
-- (created if absent, RLS enabled, no policies, anon/authenticated/
-- PUBLIC revoked) in the same transaction and raises if it is already
-- present, so run-once no longer depends on the score range alone;
-- (3) fixes post-check NULL blindness; (4) adds CHECK constraint
-- evaluations_score_1_to_10_check (score between 1 and 10) after
-- doubling if it does not already exist; (5) header updated from the
-- stale app-version wording to the v70 live build, and rollback below now
-- also deletes the marker and drops that CHECK. Logic proof (SQLite
-- simulation, no real-Postgres execution):
-- p1-migration-proof-2026-12-18.md. Per S11e, do not let live be the
-- first real-Postgres execution of this exact DO block: run it first
-- in the test project / a throwaway Postgres with a stub evaluations
-- table, or get Joel's explicit sign-off to skip that.
-- ============================================================================
-- *** JOEL APPROVED DOUBLING Dec 6, 2026 ("yes, double it"). DO NOT RUN IN LIVE YET.
-- *** Run it FIRST in the TEST project (RallyCoach-test, ref
-- *** tjyywjuooljbixqomhjx) with the seed rows in the TEST-ONLY section
-- *** below, verify with the checks in this file, and only then run it in
-- *** the LIVE project (svwixvsafqhcvaoeplkm) in the SQL Editor.
-- ***
-- *** DEPLOYMENT CHECKLIST — run in this order, in one session:
-- ***   1. Run the PRE-CHECKS in Part 1 below (they are plain SELECTs,
-- ***      safe to run any time). Paste the results back to Cosmo and do
-- ***      not proceed until Cosmo confirms. Expect: every score is 1-5
-- ***      (distribution shows only 1,2,3,4,5), ZERO scores outside 1-5,
-- ***      ZERO NULL scores, NO constraint mentioning score, and the
-- ***      marker table public.schema_migrations absent (Part 1 (g); if
-- ***      it already exists, STOP for Cosmo to confirm the marker row
-- ***      is absent — e.g. a rollback/retest — before proceeding).
-- ***   2. Run the MIGRATION in Part 2 (one DO block: lock + marker +
-- ***      guards + doubling + post-checks + 1-10 CHECK). It re-runs the
-- ***      same guards itself and ABORTS — rolling everything back —
-- ***      if any of them fails, so running the whole file in one go is
-- ***      still safe. If the DO block raises an error, STOP and paste
-- ***      the error back. Do NOT work around it.
-- ***   3. Run the POST-CHECKS in Part 3 immediately after, before
-- ***      deploying. Expect: total rows UNCHANGED, no score above 10,
-- ***      distribution shows only 2,4,6,8,10, exactly one marker row,
-- ***      and the evaluations_score_1_to_10_check CHECK present.
-- ***   4. Deploy the v70 live build IMMEDIATELY, in the same session. Do not
-- ***      save any evaluation between running this file and deploying.
-- ***   5. NEVER RE-RUN THIS FILE after the v70 live build is live.
-- ***
-- *** RUN-ONCE PROTECTION (marker + range, Dec 18, 2026 — B6):
-- ***   Primary guard is now a marker row: Part 2 creates
-- ***   public.schema_migrations if absent (RLS enabled, no policies,
-- ***   all privileges revoked from anon/authenticated/PUBLIC, so the
-- ***   app roles cannot read or forge it), checks for marker
-- ***   'p1-evaluation-scores-1-5-to-1-10' BEFORE doubling, raises if it
-- ***   is already present, and inserts it in the same transaction as
-- ***   the doubling. If any later guard/post-check raises, the whole
-- ***   transaction — marker included — rolls back, so a failed run can
-- ***   be fixed and re-run; a committed run can never run again.
-- ***   This closes the old range-only hole: if every pre-migration
-- ***   score was 1-2 (or the table was empty), doubled scores 2/4 are
-- ***   still inside 1-5 and the range guard alone would have let a
-- ***   second run double again. The marker refuses regardless of the
-- ***   scores. The range guard remains as a second, independent check:
-- ***   before the migration every legitimate score is 1-5; after it,
-- ***   6/8/10 (and any new 1-10 score 6-10 or odd 7/9) are outside 1-5
-- ***   and trip it. Note 2 and 4 are legitimate PRE-migration scores,
-- ***   so "any even score" is NOT a guard. Never delete the marker row
-- ***   (or drop the CHECK below) as a workaround to re-run this file —
-- ***   that defeats the protection; the only sanctioned removal is the
-- ***   full rollback below, in the deploy window.
-- ***
-- *** CONCURRENCY (B6): Part 2 first sets a local lock_timeout (10s)
-- ***   and locks public.evaluations in SHARE ROW EXCLUSIVE mode for
-- ***   the whole transaction. That blocks concurrent INSERT/UPDATE/
-- ***   DELETE on evaluations (and a second run of this file) until
-- ***   commit/rollback, so no 1-5 evaluation can slip in after the
-- ***   post-checks and no concurrent UPDATE can revert a doubled
-- ***   score afterwards. Plain SELECTs can still read. If the lock
-- ***   cannot be obtained within 10s (or adding the CHECK cannot get
-- ***   its brief ACCESS EXCLUSIVE lock because readers linger), the
-- ***   transaction aborts with nothing changed — retry in a quiet
-- ***   moment, do not work around it.
-- ***
-- *** CHECK CONSTRAINT (S6): after doubling and the post-checks, Part 2
-- ***   adds evaluations_score_1_to_10_check CHECK (score between 1
-- ***   and 10) if it does not already exist, so no later save/replay
-- ***   can store a score outside 1-10. Note a Postgres CHECK passes on
-- ***   NULL, so this does not by itself forbid NULL scores; the guards
-- ***   here refuse NULLs at migration time, and forbidding future NULLs
-- ***   would be a separate NOT NULL decision. Part 1 (c) expectation is
-- ***   updated accordingly: before the first run there must be NO
-- ***   constraint mentioning score; if evaluations_score_1_to_10_check
-- ***   is already there at pre-check time, this migration (or a partial
-- ***   attempt) has already run — STOP and check the marker, do not
-- ***   re-run. Inside Part 2 the score-constraint guard deliberately
-- ***   excludes that one named constraint (and verifies its definition
-- ***   if present), so the CHECK this file adds cannot trip its own
-- ***   guard on a re-run — the marker raises first anyway.
-- ***
-- *** WHY THIS IS NEEDED: the v70 live build rates skills 1-10 and displays
-- *** every average as /10. Existing evaluation rows in the database
-- *** are 1-5. The P1 app does NOT rescale them in the client (that
-- *** would silently change old scores and make new saves ambiguous),
-- *** so without this migration an old 4/5 would read as 4/10 and its
-- *** badge would drop from Excellent to Developing. Doubling is the
-- *** fix: 4/5 = 80% becomes 8/10 = 80% — same relative position.
-- ***
-- *** WHY DOUBLING IS SAFE HERE (and the alternatives that were rejected):
-- ***   * evaluations.score is integer with NO pre-existing range CHECK
-- ***     constraint (verified from the test-setup reconstruction of the
-- ***     live schema; Part 1 (c) lists the table's constraints — if any
-- ***     constraint mentioning score exists before the first run, STOP
-- ***     and do not run this. Part 2 adds the 1-10 CHECK itself, after
-- ***     doubling, per S6 above).
-- ***   * Doubling is exact and reversible: 1->2, 2->4, 3->6, 4->8,
-- ***     5->10. No fractions, no rounding, no scores above 10.
-- ***   * It preserves ordering and percentages exactly.
-- ***   * Rejected alternative 1 — leave old scores and rescale in the
-- ***     client (e.g. display score*2 for rows created before the
-- ***     deploy): fragile — every display (profile, report, list,
-- ***     CSV) would need date-based logic, and a re-saved old
-- ***     evaluation would be ambiguous. Rejected.
-- ***   * Rejected alternative 2 — do not migrate, re-evaluate every
-- ***     player: honest but slow, and until each player is re-done
-- ***     their average/badge would read wrong (see above). Rejected
-- ***     as the default; it remains Joel's choice if he prefers it,
-- ***     in which case DO NOT RUN this file at all.
-- ***   * Trade-off to know: after doubling, old scores only ever read
-- ***     as even numbers (2, 4, 6, 8, 10). That is correct — the old
-- ***     5-point scale had no finer granularity — but a reviewer
-- ***     should not mistake an old 8 for a fresh 8/10 rating.
-- ***
-- *** ROLLBACK (deploy window only, before any new evaluation is
-- *** saved with the v70 live build). Exact SQL — run as one
-- *** transaction; it must halve the scores AND delete the marker AND
-- *** drop the CHECK, otherwise a later re-run is either blocked by a
-- *** stale marker or, worse, unblocked against already-doubled data:
-- ***
-- ***   begin;
-- ***   set local lock_timeout = '10s';
-- ***   lock table public.evaluations in share row exclusive mode;
-- ***   alter table public.evaluations
-- ***     drop constraint if exists evaluations_score_1_to_10_check;
-- ***   update public.evaluations set score = score / 2
-- ***   where score in (2, 4, 6, 8, 10);
-- ***   alter table public.evaluations
-- ***     add constraint evaluations_score_check check (score >= 1 and score <= 5);
-- ***   delete from public.schema_migrations
-- ***   where id = 'p1-evaluation-scores-1-5-to-1-10';
-- ***   commit;
-- ***
-- ***   The (now empty) public.schema_migrations table itself is left
-- ***   in place — harmless, RLS on, no policies, no app-role grants.
-- ***   After new 1-10 evaluations have been saved, this rollback is NO
-- ***   LONGER SAFE — it would halve new even scores too, and deleting
-- ***   the marker would re-arm a migration that must never run again.
-- ***   There is no safe rollback after that point; the migration would
-- ***   have to be undone from a backup instead.

-- ============================================================================
-- PART 1 — PRE-CHECKS. Plain SELECTs, safe to run any time. Run these
-- first, paste the results back to Cosmo, and do not proceed until
-- Cosmo confirms. Expect: (a) distribution shows only 1,2,3,4,5;
-- (b) total row count noted for comparison; (c) NO constraint
-- mentioning score (before the first run — see (c) note: the
-- evaluations_score_1_to_10_check that Part 2 adds must NOT already
-- be there); (d) newest row predates the v70 deploy (no 1-10 score
-- saved yet); (e) ZERO scores outside 1-5; (f) ZERO NULL scores;
-- (g) marker table absent (or, after a rollback/retest, present with
-- Cosmo confirming the marker row is absent).
-- The DO block in Part 2 re-checks (a)/(c)/(e)/(f)/(g) itself — marker
-- first — and aborts if any of them fails, so a blind full-file run is
-- still safe — but read the results anyway: a guard failure means
-- STOP, not "run it again and see".
-- ============================================================================

-- (a) Score distribution before the migration (expect only 1-5, none > 5)
select score, count(*) as rows from public.evaluations group by score order by score;

-- (b) Total evaluation rows (note the number; post-check must match it)
select count(*) as total_evaluation_rows from public.evaluations;

-- (c) Constraints on evaluations. Before the FIRST run expect NO
--     constraint mentioning score; if one exists, STOP — doubling
--     could violate it. In particular, if
--     evaluations_score_1_to_10_check already appears here, Part 2
--     has already run (it adds that CHECK itself, after doubling):
--     STOP, check the marker in (g)/Part 3 (e), and do NOT re-run.
--     (Inside Part 2 the guard excludes that one named constraint so
--     it cannot trip its own guard on a re-run — the marker raises
--     first anyway — but at pre-check time its presence is a stop.)
select conname, pg_get_constraintdef(oid) as definition
from pg_constraint where conrelid = 'public.evaluations'::regclass;

-- (d) Newest evaluation row — confirm it predates the v70 deploy, i.e. no
--     1-10 score has been saved yet. If the newest row is from after
--     the v70 live build went live, STOP — do not run the migration.
select max(created_at) as newest_evaluation_row from public.evaluations;

-- (e) Scores outside the old 1-5 range (expect 0). Any row here means
--     the migration has already been applied, or a new 1-10 score
--     exists — either way, DO NOT RUN Part 2.
select count(*) as scores_outside_1_to_5 from public.evaluations where score is null or score not between 1 and 5;

-- (f) NULL scores (expect 0). A NULL score would survive the doubling
--     unchanged and break the post-check distribution.
select count(*) as null_scores from public.evaluations where score is null;

-- (g) Run-once marker table (expect NULL = absent before the first
--     run; Part 2 creates it). If it already exists, STOP and have
--     Cosmo confirm whether marker 'p1-evaluation-scores-1-5-to-1-10'
--     is present (migration already applied — do not re-run) or absent
--     (rollback/retest state). A plain SELECT from the table is not
--     used here because it would error while the table is absent;
--     Part 2 checks the marker row itself, under lock, before doubling.
select to_regclass('public.schema_migrations') as marker_table_before_migration;

-- ============================================================================
-- PART 2 — MIGRATION. ONE atomic DO block: lock + marker + guards +
-- update + post-checks + CHECK constraint, all in a single transaction.
-- If any guard or post-check fails, the block RAISES and Postgres rolls
-- the whole thing back — scores, marker and CHECK included, nothing is
-- changed. Run it exactly once, in the deploy window (see header).
-- ============================================================================

do $$
declare
  v_total_before bigint;
  v_bad_range bigint;
  v_null_scores bigint;
  v_score_check bigint;
  v_marker_exists boolean;
  v_own_check_def text;
  v_old_check_def text;
  v_total_after bigint;
  v_bad_after bigint;
begin
  -- B6 concurrency fix, FIRST: bound the wait, then lock evaluations
  -- against concurrent writes for the whole transaction. SHARE ROW
  -- EXCLUSIVE conflicts with ROW EXCLUSIVE (INSERT/UPDATE/DELETE) and
  -- with itself (a second run of this file), but not with plain
  -- SELECTs. EXECUTE is used for the utility/DDL statements so the
  -- block parses identically everywhere.
  execute 'set local lock_timeout = ''10s''';
  execute 'lock table public.evaluations in share row exclusive mode';

  -- B6 run-once marker table: created if absent, RLS enabled with NO
  -- policies, and every privilege revoked from anon/authenticated/
  -- PUBLIC, so only the SQL-editor/postgres role running this file
  -- can read or write it. (If the table already existed with some
  -- other shape, the marker check/insert below fails and the whole
  -- transaction rolls back — see Part 1 (g) stop rule.)
  execute 'create table if not exists public.schema_migrations '
       || '(id text primary key, applied_at timestamptz not null default now())';
  execute 'alter table public.schema_migrations enable row level security';
  execute 'revoke all on table public.schema_migrations '
       || 'from public, anon, authenticated';

  -- Marker check BEFORE doubling (raises first on any re-run, whatever
  -- the scores — including the all-scores-1-2 / empty-table case the
  -- old range-only guard missed), then insert in the same transaction.
  -- A later guard failure rolls this insert back too.
  select exists (
    select 1 from public.schema_migrations
    where id = 'p1-evaluation-scores-1-5-to-1-10'
  ) into v_marker_exists;
  if v_marker_exists then
    raise exception 'REFUSING TO RUN: marker p1-evaluation-scores-1-5-to-1-10 is already present in public.schema_migrations. This migration has already been applied. Do NOT run this file again, and do not delete the marker to force it.';
  end if;
  insert into public.schema_migrations (id)
  values ('p1-evaluation-scores-1-5-to-1-10');

  -- Guards (same as Part 1 (a)/(c)/(e)/(f), enforced, not advisory).
  select count(*) into v_total_before from public.evaluations;
  select count(*) into v_bad_range
    from public.evaluations where score is null or score not between 1 and 5;
  if v_bad_range > 0 then
    raise exception 'REFUSING TO RUN: % evaluation row(s) have a score outside 1-5 (or NULL). The migration has probably already been applied, or a new 1-10 score exists. Do NOT run this file again.', v_bad_range;
  end if;
  select count(*) into v_null_scores
    from public.evaluations where score is null;
  if v_null_scores > 0 then
    raise exception 'REFUSING TO RUN: % evaluation row(s) have a NULL score.', v_null_scores;
  end if;
  -- Any constraint mentioning score refuses, EXCEPT this file's own
  -- evaluations_score_1_to_10_check (added below, after doubling), so
  -- the CHECK cannot trip its own guard on a re-run — the marker above
  -- raises first anyway. If that named constraint somehow already
  -- exists, its definition must be exactly the 1-10 range.
  select count(*) into v_score_check
    from pg_constraint
    where conrelid = 'public.evaluations'::regclass
      and conname not in ('evaluations_score_1_to_10_check', 'evaluations_score_check')
      and pg_get_constraintdef(oid) ilike '%score%';
  if v_score_check > 0 then
    raise exception 'REFUSING TO RUN: evaluations has a constraint mentioning score other than evaluations_score_1_to_10_check. Doubling could violate it.';
  end if;
  select pg_get_constraintdef(oid) into v_own_check_def
    from pg_constraint
    where conrelid = 'public.evaluations'::regclass
      and conname = 'evaluations_score_1_to_10_check';
  if v_own_check_def is not null
     and not (v_own_check_def ilike '%score >= 1%'
              and v_own_check_def ilike '%score <= 10%') then
    raise exception 'REFUSING TO RUN: evaluations_score_1_to_10_check already exists with an unexpected definition: %. STOP and have Cosmo review it.', v_own_check_def;
  end if;

  -- Live pre-check Dec 18, 2026 found pre-existing evaluations_score_check
  -- CHECK (score 1-5). Verify its definition, then drop it in-txn before
  -- doubling (replaced by the 1-10 CHECK below; rollback restores it).
  select pg_get_constraintdef(oid) into v_old_check_def
    from pg_constraint
    where conrelid = 'public.evaluations'::regclass
      and conname = 'evaluations_score_check';
  if v_old_check_def is not null then
    if not (v_old_check_def ilike '%score >= 1%'
            and v_old_check_def ilike '%score <= 5%') then
      raise exception 'REFUSING TO RUN: evaluations_score_check has unexpected definition: %.', v_old_check_def;
    end if;
    execute 'alter table public.evaluations drop constraint evaluations_score_check';
  end if;

  -- Migrate: 1->2, 2->4, 3->6, 4->8, 5->10. (The guards above guarantee
  -- every row is 1-5 at this point, under lock, so this touches every
  -- row exactly once and no concurrent write can interleave.)
  update public.evaluations
  set score = score * 2
  where score between 1 and 5;

  -- Post-checks, still inside the same transaction: any failure rolls
  -- back scores, marker and CHECK together. NULL blindness fixed
  -- (B6): "score not in (...)" alone is NULL, not true, for a NULL
  -- score, so NULL must be tested explicitly.
  select count(*) into v_total_after from public.evaluations;
  if v_total_after <> v_total_before then
    raise exception 'ROW COUNT CHANGED during migration (% -> %). Rolled back.', v_total_before, v_total_after;
  end if;
  select count(*) into v_bad_after
    from public.evaluations
    where score is null or score not in (2, 4, 6, 8, 10);
  if v_bad_after > 0 then
    raise exception 'AFTER MIGRATION, % row(s) have a NULL score or a score outside 2/4/6/8/10. Rolled back.', v_bad_after;
  end if;

  -- S6: lock the new scale in at the database, if not already present
  -- (guarded by the pg_constraint lookup above; adding a CHECK takes
  -- a brief ACCESS EXCLUSIVE lock, bounded by the lock_timeout set at
  -- the top — on timeout everything rolls back, retry when quiet).
  -- Note: CHECK (score between 1 and 10) still passes on NULL; see
  -- header. It does reject any stored score below 1 or above 10.
  if v_own_check_def is null then
    execute 'alter table public.evaluations '
         || 'add constraint evaluations_score_1_to_10_check '
         || 'check (score between 1 and 10)';
  end if;

  raise notice 'Migration done: % evaluation row(s) doubled, all scores now in 2/4/6/8/10, marker p1-evaluation-scores-1-5-to-1-10 recorded, CHECK evaluations_score_1_to_10_check in place.', v_total_after;
end $$;

-- ============================================================================
-- PART 3 — POST-CHECKS. Run immediately after Part 2, before deploying.
-- Expect: total rows UNCHANGED from Part 1 (b); no score above 10;
-- no NULL scores; no odd scores left from the old scale — run this
-- BEFORE any new evaluation is saved with the v70 live build (after
-- the deploy, odd scores 1,3,5,7,9 are legitimate new 1-10 ratings,
-- so this check is only meaningful in the deploy window); distribution
-- shows only 2,4,6,8,10; exactly one marker row; the 1-10 CHECK present.
-- ============================================================================

-- (a) Total rows unchanged
select count(*) as total_evaluation_rows from public.evaluations;

-- (b) No score above 10 (expect 0)
select count(*) as scores_above_10 from public.evaluations where score > 10;

-- (c) No odd scores left from the old scale (expect 0 — deploy-window
--     only, see above)
select count(*) as odd_scores from public.evaluations where score % 2 = 1;

-- (d) Distribution after the migration (expect only 2, 4, 6, 8, 10)
select score, count(*) as rows from public.evaluations group by score order by score;

-- (e) Run-once marker (expect exactly this one row)
select id, applied_at from public.schema_migrations
where id = 'p1-evaluation-scores-1-5-to-1-10';

-- (f) 1-10 CHECK constraint (expect exactly this one row, definition
--     CHECK ((score >= 1) AND (score <= 10)) or equivalent)
select conname, pg_get_constraintdef(oid) as definition
from pg_constraint
where conrelid = 'public.evaluations'::regclass
  and conname = 'evaluations_score_1_to_10_check';

-- (g) NULL scores after the migration (expect 0)
select count(*) as null_scores from public.evaluations where score is null;

-- ============================================================================
-- TEST-ONLY SEED ROWS — test project only, NEVER in live.
-- To test this migration in the TEST project: replace the three
-- placeholders below with a real test player id, org id and coach user
-- id from the test project (RUN-SHEET.md steps 3-4), run this block,
-- then run Parts 1-3 above. Expect the three seed scores 2, 4, 5 to
-- become 4, 8, 10. Delete the seed rows afterwards so they do not
-- pollute later P1 tests. To test the run-once guard, run Part 2 a
-- second time on the seeded test data and expect it to RAISE on the
-- marker (marker already present) with nothing changed — then delete
-- the seed rows. Note deleting seed rows does NOT reset the migration:
-- the marker row and the 1-10 CHECK remain, by design. To re-test
-- Part 2 from scratch in the TEST project only, first run the exact
-- rollback SQL in the header (halve + delete marker + drop CHECK),
-- then re-seed. Never do that reset in live outside the deploy-window
-- rollback.
-- ============================================================================

-- insert into public.evaluations
--   (organization_id, player_id, coach_user_id, evaluation_date, skill_name, score, comments)
-- values
--   ('<TEST_ORG_ID>', '<TEST_PLAYER_ID>', '<TEST_COACH_USER_ID>', CURRENT_DATE, 'Serve', 2, 'P1 migration test seed'),
--   ('<TEST_ORG_ID>', '<TEST_PLAYER_ID>', '<TEST_COACH_USER_ID>', CURRENT_DATE, 'Return', 4, 'P1 migration test seed'),
--   ('<TEST_ORG_ID>', '<TEST_PLAYER_ID>', '<TEST_COACH_USER_ID>', CURRENT_DATE, 'Footwork', 5, 'P1 migration test seed');

-- delete from public.evaluations where comments = 'P1 migration test seed';
