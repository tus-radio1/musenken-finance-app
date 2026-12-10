-- Issue #87: the member lifecycle roles must exist exactly once, and the
-- migration's INSERT must be idempotent. All changes roll back.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT plan(6);

SELECT is(
  (SELECT count(*)::int FROM public.roles WHERE name = '仮部員'),
  1,
  'exactly one 仮部員 role exists'
);
SELECT is(
  (SELECT count(*)::int FROM public.roles
    WHERE name = '仮部員' AND type = 'general' AND accounting_group_id IS NULL),
  1,
  '仮部員 is a global general role'
);
SELECT is(
  (SELECT count(*)::int FROM public.roles WHERE name = 'OB・OG'),
  1,
  'exactly one OB・OG role exists'
);
SELECT is(
  (SELECT count(*)::int FROM public.roles WHERE name = 'OB・OG' AND type = 'general'),
  1,
  'OB・OG is a general role'
);

CREATE TEMP TABLE roles_before AS SELECT id FROM public.roles;

-- Copy of the INSERT in 20261210150000_ensure_member_lifecycle_roles.sql
INSERT INTO public.roles (name, type, accounting_group_id)
SELECT v.name, 'general', NULL
FROM (VALUES ('仮部員'), ('OB・OG')) AS v(name)
WHERE NOT EXISTS (
  SELECT 1 FROM public.roles r WHERE r.name = v.name
);

SELECT is(
  (SELECT count(*)::int FROM public.roles),
  (SELECT count(*)::int FROM roles_before),
  're-running the migration INSERT adds no role rows'
);
SELECT is(
  (SELECT count(*)::int FROM public.roles r
    WHERE NOT EXISTS (SELECT 1 FROM roles_before b WHERE b.id = r.id)),
  0,
  're-running the migration INSERT creates no new role ids'
);

SELECT * FROM finish();
ROLLBACK;
