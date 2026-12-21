-- ============================================================================
-- RallyCoach v81 CORRECTIVE migration — LIVE PROJECT ONLY
-- Run ONLY in the live RallyCoach project, ref svwixvsafqhcvaoeplkm.
-- *** STOP AND CHECK THE REF IN THE DASHBOARD URL BEFORE RUNNING. ***
--
-- Why this exists (Dec 21, 2026): the intended v81 SQL could not be pasted
-- into the Supabase editor, so a similar-but-NOT-identical migration was
-- entered by hand and run twice on live. Live therefore has, among other
-- differences: organizations.plan NOT NULL DEFAULT 'beta' with a check
-- constraint that allows 'comp', the existing organization backfilled
-- plan='comp' / created_by=Joel, a wrong create_organization(text,uuid)
-- overload, wrongly-named indexes, and a coach_invites table of unknown
-- shape (empty). This file removes those deviations, then runs the
-- intended v81 body VERBATIM (byte-identical to signup-invites-live.sql
-- between its begin; and commit;, verified programmatically at build time
-- by proof/build_corrective.py).
--
-- Gates: run DISCOVERY.sql first (read-only) and compare against its
-- expected values; STOP if anything unexpected appears (extra triggers,
-- extra functions, coach_invites rows, wrong column types). Run this file
-- TWICE back-to-back, before signups are reopened and before any invite
-- exists — the coach_invites guard below refuses to run if that table has
-- any rows, by design. Single transaction: any failure rolls back all.
-- Idempotent over both the improvised state and the corrected state
-- (local Postgres proof: correction/proof/run_correction_proof.py).
-- ============================================================================
begin;

-- ---------------------------------------------------------------------------
-- FIX 1. coach_invites: shape unknown, so if it holds ANY rows, abort the
-- whole transaction untouched; if empty (or absent), drop it and let the
-- intended body below recreate it exactly. Its indexes, policies and
-- triggers die with it. CASCADE also drops anything that depends on the
-- table's row type (e.g. an improvised function returning coach_invites);
-- the intended body recreates the five RPCs afterwards. DISCOVERY.sql
-- enumerates functions first so any such dependent is seen before this runs.
-- ---------------------------------------------------------------------------
do $$
declare v_has_rows boolean;
begin
  if to_regclass('public.coach_invites') is not null then
    execute 'select exists (select 1 from public.coach_invites)' into v_has_rows;
    if v_has_rows then
      raise exception 'coach_invites_not_empty_aborting_correction';
    end if;
  end if;
end $$;
drop table if exists public.coach_invites cascade;

-- ---------------------------------------------------------------------------
-- FIX 2. Wrong create_organization overload from the improvised run.
-- No CASCADE: if anything unexpectedly depends on it, fail loud and roll
-- back rather than silently dropping the dependent.
-- ---------------------------------------------------------------------------
drop function if exists public.create_organization(text, uuid);

-- ---------------------------------------------------------------------------
-- FIX 2b. Drop the five RPCs and the helper by their intended signatures.
-- Their improvised bodies are unknown, and CREATE OR REPLACE alone cannot
-- repair every difference: it refuses to change input parameter names or
-- return type, so an improvised RPC with renamed parameters would stall
-- the correction. Dropping first lets the intended body recreate them
-- exactly. No CASCADE (fail loud on unexpected dependents). If discovery
-- shows any of these names with a DIFFERENT argument-type signature, STOP
-- before running this file: that overload would survive alongside the
-- intended one and must be reviewed/dropped deliberately.
-- ---------------------------------------------------------------------------
drop function if exists public.create_organization(text, text, uuid);
drop function if exists public.create_coach_invite(uuid, text, text);
drop function if exists public.list_coach_invites(uuid);
drop function if exists public.revoke_coach_invite(uuid);
drop function if exists public.accept_coach_invite(text);
drop function if exists public.rc_require_confirmed_user();

-- ---------------------------------------------------------------------------
-- FIX 3. organizations.plan back to intended: nullable, no default, legacy
-- organization plan/created_by/creation_request_id/trial_ends_at all NULL.
-- Drops EVERY check constraint on organizations that references the plan
-- column (name unknown; matched via pg_constraint.conkey, so unrelated
-- checks on organizations are untouched), then the intended body re-adds
-- organizations_plan_check with the exact intended definition.
-- Column types are asserted first: if the improvised run created any of
-- the four columns with a wrong type, abort for manual review instead of
-- silently keeping it (the intended body's ADD COLUMN IF NOT EXISTS would
-- not repair a wrong type).
-- The legacy-row reset keys on plan='comp' (only the backfilled existing
-- organization matches; after the first run plan is NULL, so a second run
-- changes nothing). More than one 'comp' row means the state is not what
-- was reported: abort.
-- ---------------------------------------------------------------------------
do $$
declare
  v_plan_attnum smallint;
  r record;
  v_set text := 'plan = null';
begin
  select attnum into v_plan_attnum from pg_attribute
   where attrelid = 'public.organizations'::regclass and attname = 'plan'
     and not attisdropped;
  if v_plan_attnum is null then
    return;  -- pristine pre-v81 state: intended body adds everything
  end if;

  if exists (
    select 1 from (values ('plan','text'), ('created_by','uuid'),
                          ('creation_request_id','uuid'),
                          ('trial_ends_at','timestamp with time zone'))
                  as want(col, typ)
    join pg_attribute a
      on a.attrelid = 'public.organizations'::regclass
     and a.attname = want.col and not a.attisdropped
    where format_type(a.atttypid, a.atttypmod) <> want.typ
  ) then
    raise exception 'organizations_v81_column_type_mismatch_aborting';
  end if;

  if (select count(*) from public.organizations where plan = 'comp') > 1 then
    raise exception 'multiple_comp_organizations_aborting_correction';
  end if;

  for r in
    select conname from pg_constraint
     where conrelid = 'public.organizations'::regclass
       and contype = 'c' and v_plan_attnum = any (conkey)
  loop
    execute format('alter table public.organizations drop constraint %I', r.conname);
  end loop;

  alter table public.organizations alter column plan drop not null;
  alter table public.organizations alter column plan drop default;

  if exists (select 1 from pg_attribute
              where attrelid = 'public.organizations'::regclass
                and attname = 'created_by' and not attisdropped) then
    v_set := v_set || ', created_by = null';
  end if;
  if exists (select 1 from pg_attribute
              where attrelid = 'public.organizations'::regclass
                and attname = 'creation_request_id' and not attisdropped) then
    v_set := v_set || ', creation_request_id = null';
  end if;
  if exists (select 1 from pg_attribute
              where attrelid = 'public.organizations'::regclass
                and attname = 'trial_ends_at' and not attisdropped) then
    v_set := v_set || ', trial_ends_at = null';
  end if;
  execute 'update public.organizations set ' || v_set || ' where plan = ''comp''';
end $$;

-- ---------------------------------------------------------------------------
-- FIX 4. Indexes: drop the wrongly-named improvised indexes, and also the
-- intended-named ones, so the intended body recreates all five with exact
-- definitions even if an improvised index reused an intended name with a
-- wrong definition. (coach_invites indexes already died with FIX 1; the
-- drops below are no-ops then, and cover an index of that name left on
-- some other table.) Recreating the membership unique index re-validates
-- no duplicate memberships exist; duplicates abort the transaction safely.
-- ---------------------------------------------------------------------------
drop index if exists public.organizations_one_per_creator;
drop index if exists public.organizations_creation_request;
drop index if exists public.coach_memberships_org_user_unique;
drop index if exists public.organizations_creation_request_uidx;
drop index if exists public.coach_memberships_org_user_uidx;
drop index if exists public.coach_invites_org_idx;
drop index if exists public.coach_invites_email_idx;
drop index if exists public.coach_invites_pending_uidx;

-- ===========================================================================
-- INTENDED v81 BODY — verbatim from signup-invites-live.sql (see header).
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1. Organization plan / provenance columns (existing orgs keep plan NULL)
-- ---------------------------------------------------------------------------
alter table public.organizations add column if not exists plan text;
alter table public.organizations add column if not exists created_by uuid;
alter table public.organizations add column if not exists creation_request_id uuid;
alter table public.organizations add column if not exists trial_ends_at timestamptz;

do $$ begin
  if not exists (select 1 from pg_constraint where conname='organizations_plan_check') then
    alter table public.organizations add constraint organizations_plan_check
      check (plan is null or plan in ('individual','club','large'));
  end if;
end $$;

-- Idempotency key for create_organization: one org per (creator, request).
create unique index if not exists organizations_creation_request_uidx
  on public.organizations (created_by, creation_request_id)
  where creation_request_id is not null;

-- One membership per user per organization. accept_coach_invite's
-- ON CONFLICT depends on this; creating it here also surfaces any
-- pre-existing duplicate membership rows (the transaction fails safely
-- and nothing is applied until they are deduped).
create unique index if not exists coach_memberships_org_user_uidx
  on public.coach_memberships (organization_id, user_id);

-- Re-assert P1 write hygiene now that self-serve signups exist:
-- authenticated may read organizations/memberships (RLS still applies)
-- but never write them directly — creation/invites go through RPCs.
revoke all on public.organizations, public.coach_memberships from anon, public;
revoke insert, update, delete, truncate, references, trigger
  on public.organizations, public.coach_memberships from authenticated;
grant select on public.organizations, public.coach_memberships to authenticated;

-- ---------------------------------------------------------------------------
-- 2. Coach invites. Token plaintext is returned ONCE by create_coach_invite
--    and never stored; only its SHA-256 hash lives here.
-- ---------------------------------------------------------------------------
create table if not exists public.coach_invites (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  email text not null check (email = lower(btrim(email)) and position('@' in email) > 1),
  role text not null check (role in ('coach','admin')),
  token_hash text not null unique check (length(token_hash) = 64),
  invited_by uuid not null,
  expires_at timestamptz not null,
  accepted_at timestamptz,
  accepted_by uuid,
  revoked_at timestamptz,
  created_at timestamptz not null default now(),
  constraint coach_invites_one_outcome check (accepted_at is null or revoked_at is null)
);

create index if not exists coach_invites_org_idx
  on public.coach_invites (organization_id, created_at desc);
create index if not exists coach_invites_email_idx
  on public.coach_invites (email) where accepted_at is null and revoked_at is null;
-- At most one pending invite per organization+email.
create unique index if not exists coach_invites_pending_uidx
  on public.coach_invites (organization_id, email)
  where accepted_at is null and revoked_at is null;

-- RLS on, and deliberately NO policies and NO table grants: every access
-- goes through the security-definer RPCs below, which check auth.uid(),
-- role, expiry and email themselves. Even an org admin cannot read
-- token_hash through the API.
alter table public.coach_invites enable row level security;
revoke all on public.coach_invites from anon, authenticated, public;

-- ---------------------------------------------------------------------------
-- 2b. Confirmed-account check. Invite email matching is only meaningful
--     if the account's email is confirmed; this also rejects anonymous
--     sign-ins (no email, never confirmed) regardless of Auth settings.
--     Returns the account email from auth.users (not the JWT claim, so a
--     stale JWT after an email change cannot match an old invite).
-- ---------------------------------------------------------------------------
create or replace function public.rc_require_confirmed_user()
returns text
language plpgsql security definer set search_path to 'public'
as $function$
declare v_email text; v_confirmed timestamptz;
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  select lower(btrim(email)), email_confirmed_at into v_email, v_confirmed
    from auth.users where id = auth.uid();
  if not found or v_email is null or v_email = '' or v_confirmed is null then
    raise exception 'email_not_confirmed'; end if;
  return v_email;
end;
$function$;
revoke execute on function public.rc_require_confirmed_user() from anon, authenticated, public;

-- ---------------------------------------------------------------------------
-- 3. create_organization — atomic: organization + owner membership +
--    starter drills (same 14 as STARTER_DRILLS in the app; keep in sync).
--    Idempotent on (caller, p_request_id): a double-tap or retry with the
--    same request id returns the same organization instead of a duplicate.
--    A caller who already belongs to an organization cannot create another
--    in this slice (the idempotent-retry case above is checked first).
-- ---------------------------------------------------------------------------
create or replace function public.create_organization(
  p_name text, p_plan text, p_request_id uuid)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $function$
declare
  v_uid uuid := auth.uid();
  v_name text := btrim(coalesce(p_name,''));
  v_org public.organizations%rowtype;
  v_created boolean := false;
begin
  perform public.rc_require_confirmed_user();
  if length(v_name) < 2 or length(v_name) > 80 then
    raise exception 'invalid_organization_name'; end if;
  if p_plan not in ('individual','club','large') then
    raise exception 'invalid_plan'; end if;
  if p_request_id is null then raise exception 'missing_request_id'; end if;

  -- Serialize concurrent creates by the same user (double-tap race).
  perform pg_advisory_xact_lock(hashtextextended(v_uid::text, 81));

  select * into v_org from public.organizations
   where created_by = v_uid and creation_request_id = p_request_id;
  if found then
    return jsonb_build_object('organization_id', v_org.id, 'name', v_org.name,
      'plan', v_org.plan, 'role', 'owner', 'created', false);
  end if;

  if exists (select 1 from public.coach_memberships where user_id = v_uid) then
    raise exception 'already_belongs_to_organization'; end if;

  insert into public.organizations (name, plan, created_by, creation_request_id, trial_ends_at)
  values (v_name, p_plan, v_uid, p_request_id, now() + interval '14 days')
  returning * into v_org;
  v_created := true;

  insert into public.coach_memberships (organization_id, user_id, role)
  values (v_org.id, v_uid, 'owner');

  insert into public.drills
    (organization_id, coach_user_id, name, focus, minutes, players_min, players_max, setup, archived)
  select v_org.id, v_uid, d.name, d.focus, d.minutes, d.pmin, d.pmax, d.setup, false
  from (values
    ('Third-shot drop ladder','Thirds',15,1,4,'Feed from kitchen, drop and move in; 7/10 in kitchen to advance'),
    ('Third-shot drive + fifth reset','Thirds',15,2,4,'Drive third, reset the fifth, then play it out'),
    ('Reset from transition','Resets',15,2,4,'Partner attacks from kitchen, reset soft into kitchen'),
    ('Block / counter at kitchen','Resets',10,2,4,'Speedups at body, block back to feet'),
    ('Deep serve + return targets','Serves / returns',10,1,4,'Serve deep middle, return deep and move in'),
    ('Return and run','Serves / returns',10,2,4,'Return cross-court deep, sprint to kitchen line'),
    ('Cross-court dink rally','Kitchen / dinks',15,2,4,'Dink cross-court, only attack a high ball'),
    ('Dink to the middle / feet','Kitchen / dinks',10,2,4,'Move partner with dinks to feet and middle'),
    ('Transition zone survival','Transition',15,2,4,'Start mid-court, reset twice then advance'),
    ('Hands battle 7-11','Hands / speedups',10,2,4,'Kitchen volleys, first to 7, speedup off the bounce only'),
    ('Speedup / counter drill','Hands / speedups',10,2,4,'One speeds up off dink, other counters to feet'),
    ('Stack / positioning walk-through','Strategy / positioning',10,4,6,'Walk serve/return positioning, who takes middle'),
    ('Middle-ball ownership game','Strategy / positioning',15,4,6,'Live points, middle ball called out loud every time'),
    ('Clinic rotation: king of the court','Strategy / positioning',20,5,8,'Winners stay, split after 2 wins, coach feeds in')
  ) as d(name, focus, minutes, pmin, pmax, setup);

  return jsonb_build_object('organization_id', v_org.id, 'name', v_org.name,
    'plan', v_org.plan, 'role', 'owner', 'created', v_created,
    'trial_ends_at', v_org.trial_ends_at);
end;
$function$;

-- ---------------------------------------------------------------------------
-- 4. create_coach_invite — owner/admin only. Returns the plaintext token
--    ONCE (the app builds a copyable link; no email is sent by RallyCoach
--    in this slice). A fresh invite for the same org+email supersedes any
--    still-pending one, so only the newest link works.
-- ---------------------------------------------------------------------------
create or replace function public.create_coach_invite(
  p_organization_id uuid, p_email text, p_role text)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $function$
declare
  v_uid uuid := auth.uid();
  v_email text := lower(btrim(coalesce(p_email,'')));
  v_token text;
  v_invite public.coach_invites%rowtype;
begin
  if v_uid is null then raise exception 'not_signed_in'; end if;
  if not public.is_org_admin(p_organization_id) then
    raise exception 'not_organization_admin'; end if;
  if p_role not in ('coach','admin') then raise exception 'invalid_role'; end if;
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'invalid_email'; end if;
  if exists (
    select 1 from public.coach_memberships m
    join auth.users u on u.id = m.user_id
    where m.organization_id = p_organization_id
      and lower(u.email) = v_email) then
    raise exception 'already_a_member'; end if;

  perform pg_advisory_xact_lock(
    hashtextextended(p_organization_id::text || ':' || v_email, 81));
  update public.coach_invites set revoked_at = now()
   where organization_id = p_organization_id and email = v_email
     and accepted_at is null and revoked_at is null;

  v_token := replace(gen_random_uuid()::text,'-','')
          || replace(gen_random_uuid()::text,'-','');
  insert into public.coach_invites
    (organization_id, email, role, token_hash, invited_by, expires_at)
  values (p_organization_id, v_email, p_role,
          encode(sha256(convert_to(v_token,'UTF8')),'hex'),
          v_uid, now() + interval '7 days')
  returning * into v_invite;

  return jsonb_build_object('invite_id', v_invite.id, 'email', v_invite.email,
    'role', v_invite.role, 'token', v_token, 'expires_at', v_invite.expires_at);
end;
$function$;

-- ---------------------------------------------------------------------------
-- 5. list_coach_invites — owner/admin only, safe columns only (no hash).
--    Pending = not accepted, not revoked (expired ones flagged, so an
--    admin can see and re-issue).
-- ---------------------------------------------------------------------------
create or replace function public.list_coach_invites(p_organization_id uuid)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $function$
declare v_out jsonb;
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  if not public.is_org_admin(p_organization_id) then
    raise exception 'not_organization_admin'; end if;
  select coalesce(jsonb_agg(jsonb_build_object(
           'invite_id', i.id, 'email', i.email, 'role', i.role,
           'expires_at', i.expires_at, 'created_at', i.created_at,
           'expired', i.expires_at <= now())
         order by i.created_at desc), '[]'::jsonb)
    into v_out
    from public.coach_invites i
   where i.organization_id = p_organization_id
     and i.accepted_at is null and i.revoked_at is null;
  return v_out;
end;
$function$;

-- ---------------------------------------------------------------------------
-- 6. revoke_coach_invite — owner/admin of the invite's organization.
--    Revoking an already-revoked invite is a no-op success; an accepted
--    invite cannot be revoked.
-- ---------------------------------------------------------------------------
create or replace function public.revoke_coach_invite(p_invite_id uuid)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $function$
declare v_invite public.coach_invites%rowtype;
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  select * into v_invite from public.coach_invites where id = p_invite_id for update;
  if not found then raise exception 'invite_not_found'; end if;
  if not public.is_org_admin(v_invite.organization_id) then
    raise exception 'not_organization_admin'; end if;
  if v_invite.accepted_at is not null then raise exception 'invite_already_accepted'; end if;
  if v_invite.revoked_at is null then
    update public.coach_invites set revoked_at = now() where id = p_invite_id;
  end if;
  return jsonb_build_object('invite_id', p_invite_id, 'revoked', true);
end;
$function$;

-- ---------------------------------------------------------------------------
-- 7. accept_coach_invite — caller must be signed in with the invited
--    email. Single-use: row is locked, outcome checked, membership +
--    accepted mark commit together. Retry by the same user after a
--    successful accept returns the same result (idempotent).
-- ---------------------------------------------------------------------------
create or replace function public.accept_coach_invite(p_token text)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $function$
declare
  v_uid uuid := auth.uid();
  v_email text;
  v_invite public.coach_invites%rowtype;
  v_org_name text;
  v_existing_role text;
begin
  v_email := public.rc_require_confirmed_user();
  -- Same per-user lock as create_organization: the two cannot race.
  perform pg_advisory_xact_lock(hashtextextended(v_uid::text, 81));
  if p_token is null or length(btrim(p_token)) < 32 then
    raise exception 'invite_not_found'; end if;
  select * into v_invite from public.coach_invites
   where token_hash = encode(sha256(convert_to(btrim(p_token),'UTF8')),'hex')
   for update;
  if not found then raise exception 'invite_not_found'; end if;
  if v_invite.accepted_at is not null then
    if v_invite.accepted_by = v_uid then
      select name into v_org_name from public.organizations
       where id = v_invite.organization_id;
      return jsonb_build_object('organization_id', v_invite.organization_id,
        'name', v_org_name, 'role', v_invite.role, 'already_accepted', true);
    end if;
    raise exception 'invite_already_used';
  end if;
  if v_invite.revoked_at is not null then raise exception 'invite_revoked'; end if;
  if v_invite.expires_at <= now() then raise exception 'invite_expired'; end if;
  if v_email = '' or v_email <> v_invite.email then
    raise exception 'invite_email_mismatch'; end if;

  select role into v_existing_role from public.coach_memberships
   where organization_id = v_invite.organization_id and user_id = v_uid;
  if not found then
    insert into public.coach_memberships (organization_id, user_id, role)
    values (v_invite.organization_id, v_uid, v_invite.role)
    on conflict (organization_id, user_id) do nothing;
    v_existing_role := v_invite.role;
  end if;

  update public.coach_invites
     set accepted_at = now(), accepted_by = v_uid
   where id = v_invite.id;

  select name into v_org_name from public.organizations
   where id = v_invite.organization_id;
  -- Report the caller's ACTUAL role (an existing coach accepting an
  -- admin invite stays coach; the invite is still consumed).
  return jsonb_build_object('organization_id', v_invite.organization_id,
    'name', v_org_name, 'role', lower(btrim(v_existing_role)),
    'already_accepted', false);
end;
$function$;

-- ---------------------------------------------------------------------------
-- 8. Execute hygiene: authenticated only, anon/PUBLIC zero.
-- ---------------------------------------------------------------------------
revoke execute on function public.create_organization(text,text,uuid) from anon, public;
revoke execute on function public.create_coach_invite(uuid,text,text) from anon, public;
revoke execute on function public.list_coach_invites(uuid) from anon, public;
revoke execute on function public.revoke_coach_invite(uuid) from anon, public;
revoke execute on function public.accept_coach_invite(text) from anon, public;
grant execute on function public.create_organization(text,text,uuid) to authenticated;
grant execute on function public.create_coach_invite(uuid,text,text) to authenticated;
grant execute on function public.list_coach_invites(uuid) to authenticated;
grant execute on function public.revoke_coach_invite(uuid) to authenticated;
grant execute on function public.accept_coach_invite(text) to authenticated;

commit;

-- Read-backs. Expect: coach_invites RLS on, 0 policies, 0 table grants to
-- anon/authenticated/PUBLIC; organizations new columns present; 1 unique
-- creation-request index; 5 RPCs executable by authenticated only.
select relname as table_name, relrowsecurity as rls_enabled from pg_class
where relnamespace='public'::regnamespace and relname='coach_invites';
select count(*) as coach_invites_policies from pg_policies
where schemaname='public' and tablename='coach_invites';
select table_name, grantee, privilege_type from information_schema.role_table_grants
where table_schema='public' and table_name='coach_invites'
  and grantee in ('anon','authenticated','PUBLIC') order by grantee, privilege_type;
select column_name, data_type from information_schema.columns
where table_schema='public' and table_name='organizations'
  and column_name in ('plan','created_by','creation_request_id','trial_ends_at')
order by column_name;
select indexname from pg_indexes where schemaname='public'
  and indexname in ('organizations_creation_request_uidx','coach_invites_org_idx','coach_invites_email_idx',
                    'coach_invites_pending_uidx','coach_memberships_org_user_uidx')
order by indexname;
select table_name, grantee, privilege_type from information_schema.role_table_grants
where table_schema='public' and table_name in ('organizations','coach_memberships')
  and grantee in ('anon','authenticated','PUBLIC')
  and privilege_type in ('INSERT','UPDATE','DELETE') order by table_name, grantee;
select p.proname,
  has_function_privilege('authenticated',p.oid,'execute') as auth_can_execute,
  has_function_privilege('anon',p.oid,'execute') as anon_can_execute,
  exists(select 1 from aclexplode(p.proacl) a where a.grantee=0 and a.privilege_type='EXECUTE') as public_can_execute,
  p.prosecdef as security_definer
from pg_proc p where p.pronamespace='public'::regnamespace
  and p.proname in ('create_organization','create_coach_invite','list_coach_invites',
                    'revoke_coach_invite','accept_coach_invite') order by p.proname;

-- ---------------------------------------------------------------------------
-- Extra corrective read-backs. Expect: plan nullable with NO default;
-- existing organization plan/created_by/creation_request_id/trial_ends_at
-- all NULL; wrong overload count 0; wrong indexes 0 rows; plan check
-- definition exactly CHECK ((plan IS NULL) OR (plan = ANY (ARRAY[...])));
-- coach_invites exactly the 11 intended columns in order.
-- ---------------------------------------------------------------------------
select column_name, data_type, is_nullable, column_default
from information_schema.columns
where table_schema='public' and table_name='organizations'
  and column_name in ('plan','created_by','creation_request_id','trial_ends_at')
order by column_name;
select id, name, plan, created_by, creation_request_id, trial_ends_at
from public.organizations order by created_at;
select count(*) as wrong_create_organization_overload
from pg_proc p where p.pronamespace='public'::regnamespace
  and p.proname='create_organization'
  and pg_get_function_identity_arguments(p.oid) ~ '^[^,]*text,[^,]*uuid$';
select indexname from pg_indexes where schemaname='public'
  and indexname in ('organizations_one_per_creator','organizations_creation_request',
                    'coach_memberships_org_user_unique')
order by indexname;
select conname, pg_get_constraintdef(oid) as definition from pg_constraint
where conrelid='public.organizations'::regclass and contype='c'
order by conname;
select ordinal_position, column_name, data_type, is_nullable, column_default
from information_schema.columns
where table_schema='public' and table_name='coach_invites'
order by ordinal_position;
select count(*) as coach_invites_rows from public.coach_invites;
