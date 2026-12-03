-- =============================================================================
-- ONE-OFF SCRIPT — DELETE THIS FILE AFTER IT HAS BEEN EXECUTED.
--
-- Purpose: flag existing accounts that still use the predictable initial
-- password (<yy>rc<student number>, see lib/account.ts deriveInitialPassword)
-- so that the app forces a password change. The flags expire on
-- 2026-12-28T23:59:59+09:00; after that date this script is obsolete.
--
-- This is intentionally NOT a migration and NOT app code: it must run exactly
-- once, by a human, against the target database (run it before 2026-12-14).
-- Re-running it is harmless: it writes the same fixed deadline again.
--
-- How to run (Supabase SQL editor or psql as postgres):
--   1. Run section (a) and check the listed users.
--   2. Run section (b). It runs in a transaction and RETURNs the updated rows.
--      The UPDATE re-evaluates the same predicate as (a), so the row count
--      must equal the preview count. COMMIT only if it does; otherwise ROLLBACK.
--
-- Student number candidates (a user matches if either one does):
--   - what extractStudentNumberFromUser() returns first:
--     user_metadata.student_number when it is a 7-digit JSON string;
--   - the 7-digit local part of the email address. Login derives the email
--     from the typed student number, and updateMember can change
--     user_metadata.student_number without changing the email, so the initial
--     password may come from the email even when the metadata differs.
-- Excluded: banned users (soft-deleted members are banned), soft-deleted
-- profiles, soft-deleted auth users, and retired members (profiles.grade = 0).
-- crypt() lives in the "extensions" schema (pgcrypto) on Supabase.
-- =============================================================================

-- (a) Preview: users whose password still equals the initial password.
with candidates as (
  select
    u.id,
    u.encrypted_password,
    case
      when jsonb_typeof(u.raw_user_meta_data -> 'student_number') = 'string'
        and u.raw_user_meta_data ->> 'student_number' ~ '^[0-9]{7}$'
      then u.raw_user_meta_data ->> 'student_number'
    end as metadata_student_number,
    substring(u.email from '^([0-9]{7})@') as email_student_number
  from auth.users u
  left join public.profiles p on p.id = u.id
  where u.deleted_at is null
    and (u.banned_until is null or u.banned_until <= now())
    and p.deleted_at is null
    and coalesce(p.grade, 1) <> 0
    and u.encrypted_password like '$2%'
),
targets as (
  select distinct on (c.id) c.id, sn.student_number
  from candidates c
  cross join lateral (
    values (c.metadata_student_number), (c.email_student_number)
  ) as sn(student_number)
  where sn.student_number is not null
    and c.encrypted_password = extensions.crypt(
      substr(sn.student_number, 3, 2) || 'rc' || sn.student_number,
      c.encrypted_password
    )
  order by c.id
)
select t.id, t.student_number, p.name
from targets t
left join public.profiles p on p.id = t.id
order by t.student_number;

-- (b) Update: set the forced-change flags for exactly the users listed above.
begin;

with candidates as (
  select
    u.id,
    u.encrypted_password,
    case
      when jsonb_typeof(u.raw_user_meta_data -> 'student_number') = 'string'
        and u.raw_user_meta_data ->> 'student_number' ~ '^[0-9]{7}$'
      then u.raw_user_meta_data ->> 'student_number'
    end as metadata_student_number,
    substring(u.email from '^([0-9]{7})@') as email_student_number
  from auth.users u
  left join public.profiles p on p.id = u.id
  where u.deleted_at is null
    and (u.banned_until is null or u.banned_until <= now())
    and p.deleted_at is null
    and coalesce(p.grade, 1) <> 0
    and u.encrypted_password like '$2%'
),
targets as (
  select distinct on (c.id) c.id, sn.student_number
  from candidates c
  cross join lateral (
    values (c.metadata_student_number), (c.email_student_number)
  ) as sn(student_number)
  where sn.student_number is not null
    and c.encrypted_password = extensions.crypt(
      substr(sn.student_number, 3, 2) || 'rc' || sn.student_number,
      c.encrypted_password
    )
  order by c.id
)
update auth.users u
set raw_app_meta_data = coalesce(u.raw_app_meta_data, '{}'::jsonb)
    || jsonb_build_object(
      'must_change_password', true,
      'temp_password_expires_at', '2026-12-28T23:59:59+09:00'
    ),
  updated_at = now()
from targets t
where u.id = t.id
returning u.id, t.student_number, u.raw_app_meta_data;

-- Check the returned row count against the preview, then run ONE of:
-- commit;
-- rollback;
