-- A regular user cannot edit their profile through PostgREST; admins retain write access.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;

INSERT INTO auth.users (id, email) VALUES
  ('a6200000-0000-4000-8000-000000000001', 'profile-owner@example.test'),
  ('a6200000-0000-4000-8000-000000000002', 'profile-target@example.test'),
  ('a6200000-0000-4000-8000-000000000003', 'profile-admin@example.test');

INSERT INTO public.profiles (id, name, student_number, grade) VALUES
  ('a6200000-0000-4000-8000-000000000001', 'Profile Owner', '9962001', 2),
  ('a6200000-0000-4000-8000-000000000002', 'Profile Target', '9962002', 3),
  ('a6200000-0000-4000-8000-000000000003', 'Profile Admin', '9962003', 4);

INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('a6210000-0000-4000-8000-000000000001', 'Profile test admin', 'admin', NULL);
INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('a6200000-0000-4000-8000-000000000003', 'a6210000-0000-4000-8000-000000000001');

SELECT plan(12);

SELECT ok(
  NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename = 'profiles'
      AND policyname = 'profiles_update_own'
  ),
  'profiles_update_own policy is absent'
);

SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"sub":"a6200000-0000-4000-8000-000000000001","role":"authenticated"}',
  true
);

SELECT is(
  (SELECT count(*)::integer FROM public.profiles
    WHERE id = 'a6200000-0000-4000-8000-000000000001'),
  1,
  'a user can still select their own profile'
);

WITH changed AS (
  UPDATE public.profiles SET name = 'Changed Name'
  WHERE id = 'a6200000-0000-4000-8000-000000000001' RETURNING 1
)
SELECT is(
  (SELECT count(*)::integer FROM changed),
  0,
  'a user cannot update their own name'
);
WITH changed AS (
  UPDATE public.profiles SET student_number = '9962991'
  WHERE id = 'a6200000-0000-4000-8000-000000000001' RETURNING 1
)
SELECT is(
  (SELECT count(*)::integer FROM changed),
  0,
  'a user cannot update their own student number'
);
WITH changed AS (
  UPDATE public.profiles SET grade = 5
  WHERE id = 'a6200000-0000-4000-8000-000000000001' RETURNING 1
)
SELECT is(
  (SELECT count(*)::integer FROM changed),
  0,
  'a user cannot update their own grade'
);
WITH changed AS (
  UPDATE public.profiles SET deleted_at = now()
  WHERE id = 'a6200000-0000-4000-8000-000000000001' RETURNING 1
)
SELECT is(
  (SELECT count(*)::integer FROM changed),
  0,
  'a user cannot update their own deleted_at'
);

SELECT is(
  (SELECT name FROM public.profiles WHERE id = 'a6200000-0000-4000-8000-000000000001'),
  'Profile Owner',
  'the original name remains unchanged'
);
SELECT is(
  (SELECT student_number FROM public.profiles WHERE id = 'a6200000-0000-4000-8000-000000000001'),
  '9962001',
  'the original student number remains unchanged'
);
SELECT is(
  (SELECT grade FROM public.profiles WHERE id = 'a6200000-0000-4000-8000-000000000001'),
  2,
  'the original grade remains unchanged'
);
SELECT ok(
  (SELECT deleted_at IS NULL FROM public.profiles
    WHERE id = 'a6200000-0000-4000-8000-000000000001'),
  'the original deleted_at remains unchanged'
);

SELECT set_config(
  'request.jwt.claims',
  '{"sub":"a6200000-0000-4000-8000-000000000003","role":"authenticated"}',
  true
);
WITH changed AS (
  UPDATE public.profiles SET name = 'Admin Updated Target'
  WHERE id = 'a6200000-0000-4000-8000-000000000002' RETURNING 1
)
SELECT is(
  (SELECT count(*)::integer FROM changed),
  1,
  'an admin can update another profile'
);
SELECT is(
  (SELECT name FROM public.profiles WHERE id = 'a6200000-0000-4000-8000-000000000002'),
  'Admin Updated Target',
  'the admin profile update is persisted'
);

RESET ROLE;
SELECT * FROM finish();
ROLLBACK;
