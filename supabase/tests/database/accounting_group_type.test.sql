-- pgTAP: accounting_groups.type is limited to known values (issue #86), only
-- one club group can exist, and create_accounting_group builds no club group.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT no_plan();

INSERT INTO auth.users (id, email)
VALUES ('86000000-0000-4000-8000-000000000001', 'issue86-accounting@example.test');
INSERT INTO public.profiles (id, name, student_number, grade)
VALUES ('86000000-0000-4000-8000-000000000001', 'Issue 86 accounting', '9986001', 3);
INSERT INTO public.roles (id, name, type)
VALUES ('86000000-0000-4000-8000-000000000002', '会計', 'accounting');
INSERT INTO public.user_roles (user_id, role_id)
VALUES ('86000000-0000-4000-8000-000000000001', '86000000-0000-4000-8000-000000000002');

-- Constraint and index (checked as the table owner, as PostgREST writers would hit them).
SELECT lives_ok($$INSERT INTO public.accounting_groups (name, type) VALUES ('issue86 general', 'general')$$, 'general type is accepted');
SELECT lives_ok($$INSERT INTO public.accounting_groups (name, type) VALUES ('issue86 team', 'team')$$, 'team type is accepted');
SELECT lives_ok($$INSERT INTO public.accounting_groups (name, type) VALUES ('issue86 untyped', NULL)$$, 'NULL type stays accepted as legacy-open');
SELECT throws_ok($$INSERT INTO public.accounting_groups (name, type) VALUES ('issue86 future', 'future_type')$$, '23514', NULL, 'unknown type is rejected by the check constraint');
SELECT throws_ok($$INSERT INTO public.accounting_groups (name, type) VALUES ('issue86 japanese', '部門')$$, '23514', NULL, 'free-text type is rejected by the check constraint');
SELECT throws_ok($$INSERT INTO public.accounting_groups (name, type) VALUES ('issue86 case', 'General')$$, '23514', NULL, 'type is case sensitive');
SELECT throws_ok($$UPDATE public.accounting_groups SET type = 'leader' WHERE name = 'issue86 team'$$, '23514', NULL, 'updating to an unknown type is rejected');
SELECT is((SELECT count(*) FROM public.accounting_groups WHERE type = 'club'), 1::bigint, 'exactly one club group is seeded');
SELECT throws_ok($$INSERT INTO public.accounting_groups (name, type) VALUES ('issue86 second club', 'club')$$, '23505', NULL, 'a second club group is rejected');
SELECT throws_ok($$UPDATE public.accounting_groups SET type = 'club' WHERE name = 'issue86 team'$$, '23505', NULL, 'promoting a group to a second club is rejected');

-- RPC (as an authenticated accounting user).
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"86000000-0000-4000-8000-000000000001"}', true);
SELECT ok(public.create_accounting_group('issue86 rpc general', 'general') IS NOT NULL, 'RPC creates a general group');
SELECT ok(public.create_accounting_group('issue86 rpc team', 'team') IS NOT NULL, 'RPC creates a team group');
SELECT throws_ok($$SELECT public.create_accounting_group('issue86 rpc club', 'club')$$, '22023', NULL, 'RPC refuses to create a club group');
SELECT throws_ok($$SELECT public.create_accounting_group('issue86 rpc japanese', '部門')$$, '22023', NULL, 'RPC rejects a free-text type');
SELECT throws_ok($$SELECT public.create_accounting_group('issue86 rpc case', 'General')$$, '22023', NULL, 'RPC rejects a differently cased type');
SELECT throws_ok($$SELECT public.create_accounting_group('issue86 rpc empty', '')$$, '22023', NULL, 'RPC rejects an empty type');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.accounting_groups WHERE name LIKE 'issue86 rpc %'), 2::bigint, 'rejected RPC calls created nothing');

SELECT * FROM finish();
ROLLBACK;
