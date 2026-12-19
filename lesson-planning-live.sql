-- ============================================================================
-- RallyCoach v80 lesson planning -- LIVE PROJECT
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
--   * Deploy order: this SQL FIRST, app second. The v80 app
--     verifyCols-checks the new tables at sign-in and will block
--     access if they do not exist yet.
--   * Single transaction (begin/commit below): a mid-file error rolls
--     everything back; fix the cause, re-run the whole file.
--
-- What this does:
--   drills + lesson_plans (one plan per scheduled lesson),
--   players.next_focus + players.drill_live_split. RLS first,
--   authenticated member policies, anon/PUBLIC zero.
--   No money-path changes.
-- ============================================================================
begin;

create table if not exists public.drills (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  coach_user_id uuid not null,
  name text not null check (length(trim(name)) > 0),
  focus text not null default 'Strategy / positioning',
  minutes integer not null default 15 check (minutes > 0 and minutes <= 240),
  players_min integer check (players_min is null or players_min > 0),
  players_max integer check (players_max is null or players_max > 0),
  setup text,
  archived boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint drills_players_range check (players_min is null or players_max is null or players_max >= players_min)
);

create table if not exists public.lesson_plans (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  coach_user_id uuid not null,
  scheduled_lesson_id uuid not null unique
    references public.scheduled_lessons (id) on delete cascade,
  focuses jsonb not null default '[]'::jsonb check (jsonb_typeof(focuses) = 'array'),
  drill_live_split text check (drill_live_split is null or drill_live_split in
    ('mostly_drills','half_half','mostly_live')),
  blocks jsonb not null default '[]'::jsonb check (jsonb_typeof(blocks) = 'array'),
  watch_fors jsonb not null default '{}'::jsonb check (jsonb_typeof(watch_fors) = 'object'),
  status text not null default 'draft' check (status in ('draft','done')),
  covered text,
  feedback text,
  next_focus text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.players add column if not exists next_focus text;
alter table public.players add column if not exists drill_live_split text;
-- split check added separately so re-runs on a column created by an
-- earlier partial run still converge
do $$ begin
  if not exists (select 1 from pg_constraint where conname='players_drill_live_split_check') then
    alter table public.players add constraint players_drill_live_split_check
      check (drill_live_split is null or drill_live_split in ('mostly_drills','half_half','mostly_live'));
  end if;
end $$;

create index if not exists drills_org_focus_idx on public.drills (organization_id, focus, archived);
create index if not exists lesson_plans_org_idx on public.lesson_plans (organization_id, status);

-- RLS FIRST, before policies/grants.
alter table public.drills enable row level security;
alter table public.lesson_plans enable row level security;

-- Parent-org guard: a plan's scheduled lesson must be in the plan's org.
create or replace function public.validate_parent_org_lesson_plans()
returns trigger language plpgsql security definer set search_path to 'public'
as $function$
declare v_org uuid;
begin
  select s.organization_id into v_org from public.scheduled_lessons s
   where s.id = new.scheduled_lesson_id;
  if not found then
    raise exception 'lesson_plans.scheduled_lesson_id % not found', new.scheduled_lesson_id;
  end if;
  if v_org is distinct from new.organization_id then
    raise exception 'lesson_plans organization % does not match scheduled lesson organization %',
      new.organization_id, v_org;
  end if;
  return new;
end;
$function$;

create or replace function public.planning_set_updated_at()
returns trigger language plpgsql set search_path to 'public'
as $function$ begin new.updated_at = now(); return new; end; $function$;

-- Policies: P1 pattern, all TO authenticated. INSERT requires coach=caller.
drop policy if exists "Members can view drills" on public.drills;
create policy "Members can view drills" on public.drills for select
  to authenticated using (public.is_org_member(organization_id));
drop policy if exists "Members can add drills" on public.drills;
create policy "Members can add drills" on public.drills for insert
  to authenticated with check (public.is_org_member(organization_id) and coach_user_id = auth.uid());
drop policy if exists "Members can update drills" on public.drills;
create policy "Members can update drills" on public.drills for update
  to authenticated using (public.is_org_member(organization_id))
  with check (public.is_org_member(organization_id));
drop policy if exists "Members can delete drills" on public.drills;
create policy "Members can delete drills" on public.drills for delete
  to authenticated using (public.is_org_member(organization_id));

drop policy if exists "Members can view lesson plans" on public.lesson_plans;
create policy "Members can view lesson plans" on public.lesson_plans for select
  to authenticated using (public.is_org_member(organization_id));
drop policy if exists "Members can add lesson plans" on public.lesson_plans;
create policy "Members can add lesson plans" on public.lesson_plans for insert
  to authenticated with check (public.is_org_member(organization_id) and coach_user_id = auth.uid());
drop policy if exists "Members can update lesson plans" on public.lesson_plans;
create policy "Members can update lesson plans" on public.lesson_plans for update
  to authenticated using (public.is_org_member(organization_id))
  with check (public.is_org_member(organization_id));
drop policy if exists "Members can delete lesson plans" on public.lesson_plans;
create policy "Members can delete lesson plans" on public.lesson_plans for delete
  to authenticated using (public.is_org_member(organization_id));

-- Triggers: org/coach immutability (existing P1 functions), parent-org, updated_at.
drop trigger if exists prevent_org_change on public.drills;
create trigger prevent_org_change before update on public.drills
  for each row execute function public.prevent_org_change();
drop trigger if exists prevent_coach_reattribution on public.drills;
create trigger prevent_coach_reattribution before update on public.drills
  for each row execute function public.prevent_coach_reattribution();
drop trigger if exists drills_set_updated_at on public.drills;
create trigger drills_set_updated_at before update on public.drills
  for each row execute function public.planning_set_updated_at();

drop trigger if exists prevent_org_change on public.lesson_plans;
create trigger prevent_org_change before update on public.lesson_plans
  for each row execute function public.prevent_org_change();
drop trigger if exists prevent_coach_reattribution on public.lesson_plans;
create trigger prevent_coach_reattribution before update on public.lesson_plans
  for each row execute function public.prevent_coach_reattribution();
drop trigger if exists validate_parent_org on public.lesson_plans;
create trigger validate_parent_org before insert or update on public.lesson_plans
  for each row execute function public.validate_parent_org_lesson_plans();
drop trigger if exists lesson_plans_set_updated_at on public.lesson_plans;
create trigger lesson_plans_set_updated_at before update on public.lesson_plans
  for each row execute function public.planning_set_updated_at();

-- Grants: authenticated CRUD only; anon/PUBLIC zero.
revoke all on public.drills, public.lesson_plans from anon, public;
revoke truncate, references, trigger on public.drills, public.lesson_plans from authenticated;
grant select, insert, update, delete on public.drills, public.lesson_plans to authenticated;
revoke execute on function public.validate_parent_org_lesson_plans() from anon, authenticated, public;
revoke execute on function public.planning_set_updated_at() from anon, authenticated, public;

commit;

-- Read-backs. Expect: 2 tables RLS on; 8 policies all authenticated;
-- authenticated grants = 8, anon/PUBLIC = 0; players columns present;
-- 7 triggers enabled; 2 indexes.
select relname as table_name, relrowsecurity as rls_enabled from pg_class
where relnamespace='public'::regnamespace and relname in ('drills','lesson_plans') order by relname;
select tablename, policyname, cmd, roles from pg_policies
where schemaname='public' and tablename in ('drills','lesson_plans') order by tablename, policyname;
select table_name, grantee, privilege_type from information_schema.role_table_grants
where table_schema='public' and table_name in ('drills','lesson_plans')
  and grantee in ('anon','authenticated','PUBLIC') order by table_name, grantee, privilege_type;
select column_name, data_type from information_schema.columns
where table_schema='public' and table_name='players'
  and column_name in ('next_focus','drill_live_split') order by column_name;
select c.relname as table_name, t.tgname, t.tgenabled from pg_trigger t
join pg_class c on c.oid=t.tgrelid
where c.relnamespace='public'::regnamespace and c.relname in ('drills','lesson_plans')
  and not t.tgisinternal order by c.relname, t.tgname;
select indexname, indexdef from pg_indexes where schemaname='public'
  and indexname in ('drills_org_focus_idx','lesson_plans_org_idx') order by indexname;
select p.proname,
  has_function_privilege('authenticated',p.oid,'execute') as auth_can_execute,
  has_function_privilege('anon',p.oid,'execute') as anon_can_execute,
  exists(select 1 from aclexplode(p.proacl) a where a.grantee=0 and a.privilege_type='EXECUTE') as public_can_execute
from pg_proc p where p.pronamespace='public'::regnamespace
  and p.proname in ('validate_parent_org_lesson_plans','planning_set_updated_at') order by p.proname;
