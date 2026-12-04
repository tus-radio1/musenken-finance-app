BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT no_plan();

-- Hook input/output contract.
SELECT is(
  public.custom_access_token_hook('{"claims":{"sub":"user-1","role":"authenticated"}}'::jsonb)->'claims',
  '{"sub":"user-1","role":"authenticated"}'::jsonb,
  'hook returns claims unchanged when there is no temporary-password flag'
);
SELECT is(
  public.custom_access_token_hook('{"claims":{"app_metadata":{"must_change_password":false}}}'::jsonb)->'claims',
  '{"app_metadata":{"must_change_password":false}}'::jsonb,
  'hook returns claims unchanged when must_change_password is false'
);
SELECT is(
  public.custom_access_token_hook(jsonb_build_object('claims', jsonb_build_object(
    'sub', 'user-1', 'app_metadata', jsonb_build_object(
      'must_change_password', true, 'temp_password_expires_at', '2999-01-01T00:00:00Z'
    )
  )))->'claims'->'sub',
  '"user-1"'::jsonb,
  'hook accepts an in-window temporary password without changing claims'
);
SELECT is(
  public.custom_access_token_hook(jsonb_build_object('claims', jsonb_build_object(
    'app_metadata', jsonb_build_object(
      'must_change_password', true, 'temp_password_expires_at', pg_catalog.now()::text
    )
  )))->'error'->>'message',
  'temp_password_expired',
  'hook treats an expiry exactly equal to now as expired'
);
SELECT is(
  public.custom_access_token_hook('{"claims":{"app_metadata":{"must_change_password":true,"temp_password_expires_at":"2000-01-01T00:00:00Z"}}}'::jsonb)->'error'->>'message',
  'temp_password_expired',
  'hook rejects an expired temporary password'
);
SELECT is(
  public.custom_access_token_hook('{"claims":{"app_metadata":{"must_change_password":true}}}'::jsonb)->'error'->>'message',
  'temp_password_expired',
  'hook fails closed when the expiry is missing'
);
SELECT is(
  public.custom_access_token_hook('{"claims":{"app_metadata":{"must_change_password":true,"temp_password_expires_at":"not-a-date"}}}'::jsonb)->'error'->>'message',
  'temp_password_expired',
  'hook fails closed when the expiry is malformed'
);
SELECT is(
  public.custom_access_token_hook('{"claims":{"app_metadata":{"must_change_password":"true","temp_password_expires_at":"2000-01-01T00:00:00Z"}}}'::jsonb)->'claims'->'app_metadata'->>'must_change_password',
  'true',
  'hook ignores non-boolean must_change_password values'
);
SELECT is(
  public.custom_access_token_hook('{"authentication_method":"token_refresh","claims":{"app_metadata":{"must_change_password":true,"temp_password_expires_at":"2000-01-01T00:00:00Z"}}}'::jsonb)->'error'->>'message',
  'temp_password_expired',
  'hook rejects an expired password during token refresh'
);
SELECT is(
  public.custom_access_token_hook('{"authentication_method":"token_refresh","claims":{"app_metadata":{"must_change_password":true,"temp_password_expires_at":"2999-01-01T00:00:00Z"}}}'::jsonb)->'claims'->'app_metadata'->>'must_change_password',
  'true',
  'hook permits an in-window password during token refresh'
);
SELECT ok(NOT has_function_privilege('anon', 'public.custom_access_token_hook(jsonb)', 'EXECUTE'), 'anon cannot execute the token hook');
SELECT ok(NOT has_function_privilege('authenticated', 'public.custom_access_token_hook(jsonb)', 'EXECUTE'), 'authenticated cannot execute the token hook');

-- Seed a real admin with data in every user-facing table. The same JWT is used
-- below first without the flag and then with it, so restrictive policies are
-- exercised independently of each table's existing permissive rules.
INSERT INTO auth.users (id, email) VALUES
  ('f9800000-0000-4000-8000-000000000001', 'issue98-admin@example.test'),
  ('f9800000-0000-4000-8000-000000000002', 'issue98-target@example.test'),
  ('f9800000-0000-4000-8000-000000000003', 'issue98-insert@example.test');
INSERT INTO public.profiles (id, name, student_number) VALUES
  ('f9800000-0000-4000-8000-000000000001', 'Issue 98 Admin', '9999891'),
  ('f9800000-0000-4000-8000-000000000002', 'Issue 98 Target', '9999892');
INSERT INTO public.accounting_groups (id, name, type)
VALUES ('f9820000-0000-4000-8000-000000000001', 'Issue 98 Gate Group', 'general');
INSERT INTO public.fiscal_years (year, start_date, end_date)
VALUES
  (2097, DATE '2097-04-01', DATE '2098-03-31'),
  (2098, DATE '2098-04-01', DATE '2099-03-31');
INSERT INTO public.budgets (id, accounting_group_id, fiscal_year_id, amount)
VALUES ('f9830000-0000-4000-8000-000000000001', 'f9820000-0000-4000-8000-000000000001', 2098, 1000);
INSERT INTO public.roles (id, name, type)
VALUES ('f9810000-0000-4000-8000-000000000001', 'Issue 98 Admin', 'admin');
INSERT INTO public.user_roles (id, user_id, role_id)
VALUES ('f9840000-0000-4000-8000-000000000001', 'f9800000-0000-4000-8000-000000000001', 'f9810000-0000-4000-8000-000000000001');
INSERT INTO public.subsidy_items (
  id, category, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, justification
) VALUES (
  'f9850000-0000-4000-8000-000000000001', 'activity', 'other',
  'f9820000-0000-4000-8000-000000000001', 'f9800000-0000-4000-8000-000000000001',
  2098, 'Issue 98 subsidy', 100, 'Gate test fixture'
);
INSERT INTO public.financial_accounts (id, name, type)
VALUES ('f9860000-0000-4000-8000-000000000001', 'Issue 98 account', 'other');
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  created_by, financial_account_id, transaction_kind
) VALUES (
  'f9870000-0000-4000-8000-000000000001', DATE '2098-05-01', -100,
  'Issue 98 transaction', 'f9820000-0000-4000-8000-000000000001', 2098,
  'f9800000-0000-4000-8000-000000000001', 'f9860000-0000-4000-8000-000000000001', 'expense'
);
INSERT INTO public.audit_logs (id, table_name, record_id, action, changed_by)
VALUES (
  'f9880000-0000-4000-8000-000000000001', 'profiles',
  'f9800000-0000-4000-8000-000000000001', 'INSERT',
  'f9800000-0000-4000-8000-000000000001'
);
INSERT INTO public.system_config (key, value, description)
VALUES ('issue98_gate_test', 'seeded', 'Temporary-password gate fixture');

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims',
  '{"sub":"f9800000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT ok(NOT public.password_change_pending(), 'the same user is not gated without the flag');
SELECT is((SELECT count(*) FROM public.profiles WHERE id = 'f9800000-0000-4000-8000-000000000001'), 1::bigint, 'normal user retains profile access');
SELECT is((SELECT count(*) FROM public.accounting_groups WHERE id = 'f9820000-0000-4000-8000-000000000001'), 1::bigint, 'normal user retains accounting group access');
SELECT is((SELECT count(*) FROM public.fiscal_years WHERE year = 2098), 1::bigint, 'normal user retains fiscal year access');
SELECT is((SELECT count(*) FROM public.budgets WHERE id = 'f9830000-0000-4000-8000-000000000001'), 1::bigint, 'normal user retains budget access');
SELECT is((SELECT count(*) FROM public.roles WHERE id = 'f9810000-0000-4000-8000-000000000001'), 1::bigint, 'normal user retains role access');
SELECT is((SELECT count(*) FROM public.user_roles WHERE id = 'f9840000-0000-4000-8000-000000000001'), 1::bigint, 'normal user retains user-role access');
SELECT is((SELECT count(*) FROM public.subsidy_items WHERE id = 'f9850000-0000-4000-8000-000000000001'), 1::bigint, 'normal user retains subsidy access');
SELECT is((SELECT count(*) FROM public.transactions WHERE id = 'f9870000-0000-4000-8000-000000000001'), 1::bigint, 'normal user retains transaction access');
SELECT is((SELECT count(*) FROM public.financial_accounts WHERE id = 'f9860000-0000-4000-8000-000000000001'), 1::bigint, 'normal user retains financial-account access');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE id = 'f9880000-0000-4000-8000-000000000001'), 1::bigint, 'normal user retains audit-log access');
SELECT is((SELECT count(*) FROM public.system_config WHERE key = 'issue98_gate_test'), 1::bigint, 'normal user retains system-config access');

SELECT set_config('request.jwt.claims',
  '{"sub":"f9800000-0000-4000-8000-000000000001","role":"authenticated","app_metadata":{"must_change_password":true,"temp_password_expires_at":"2999-01-01T00:00:00Z"}}', true);
SELECT ok(public.password_change_pending(), 'must-change JWT activates the database gate');
SELECT ok(NOT public.is_admin(), 'admin helper returns false for must-change JWT');
SELECT ok(NOT public.has_role('Issue 98 Admin'), 'role helper returns false for must-change JWT');
SELECT ok(NOT public.is_club_group((SELECT id FROM public.accounting_groups WHERE type = 'club' LIMIT 1)), 'club-group helper returns false for must-change JWT');
SELECT ok(NOT public.is_accounting_or_admin(), 'accounting/admin helper returns false for must-change JWT');
SELECT ok(NOT public.can_view_club_ledger(), 'club-ledger helper returns false for must-change JWT');
SELECT ok(NOT public.can_file_into_group('f9820000-0000-4000-8000-000000000001'), 'group-filing helper returns false for must-change JWT');

SELECT is((SELECT count(*) FROM public.profiles WHERE id = 'f9800000-0000-4000-8000-000000000001'), 0::bigint, 'flagged user cannot select profiles');
SELECT is((SELECT count(*) FROM public.accounting_groups WHERE id = 'f9820000-0000-4000-8000-000000000001'), 0::bigint, 'flagged user cannot select accounting groups');
SELECT is((SELECT count(*) FROM public.fiscal_years WHERE year = 2098), 0::bigint, 'flagged user cannot select fiscal years');
SELECT is((SELECT count(*) FROM public.budgets WHERE id = 'f9830000-0000-4000-8000-000000000001'), 0::bigint, 'flagged user cannot select budgets');
SELECT is((SELECT count(*) FROM public.roles WHERE id = 'f9810000-0000-4000-8000-000000000001'), 0::bigint, 'flagged user cannot select roles');
SELECT is((SELECT count(*) FROM public.user_roles WHERE id = 'f9840000-0000-4000-8000-000000000001'), 0::bigint, 'flagged user cannot select user roles');
SELECT is((SELECT count(*) FROM public.subsidy_items WHERE id = 'f9850000-0000-4000-8000-000000000001'), 0::bigint, 'flagged user cannot select subsidy items');
SELECT is((SELECT count(*) FROM public.transactions WHERE id = 'f9870000-0000-4000-8000-000000000001'), 0::bigint, 'flagged user cannot select transactions');
SELECT is((SELECT count(*) FROM public.financial_accounts WHERE id = 'f9860000-0000-4000-8000-000000000001'), 0::bigint, 'flagged user cannot select financial accounts');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE id = 'f9880000-0000-4000-8000-000000000001'), 0::bigint, 'flagged user cannot select audit logs');
SELECT is((SELECT count(*) FROM public.system_config WHERE key = 'issue98_gate_test'), 0::bigint, 'flagged user cannot select system config');

SELECT throws_ok(
  $$INSERT INTO public.profiles (id, name, student_number) VALUES ('f9800000-0000-4000-8000-000000000003', 'Blocked profile', '9999893')$$,
  '42501', NULL, 'flagged user cannot insert profiles'
);
SELECT throws_ok(
  $$INSERT INTO public.accounting_groups (id, name, type) VALUES ('f9820000-0000-4000-8000-000000000002', 'Blocked group', 'general')$$,
  '42501', NULL, 'flagged user cannot insert accounting groups'
);
SELECT throws_ok(
  $$INSERT INTO public.fiscal_years (year, start_date, end_date) VALUES (2100, DATE '2100-04-01', DATE '2101-03-31')$$,
  '42501', NULL, 'flagged user cannot insert fiscal years'
);
SELECT throws_ok(
  $$INSERT INTO public.budgets (id, accounting_group_id, fiscal_year_id, amount) VALUES ('f9830000-0000-4000-8000-000000000002', 'f9820000-0000-4000-8000-000000000001', 2097, 2000)$$,
  '42501', NULL, 'flagged user cannot insert budgets'
);
SELECT throws_ok(
  $$INSERT INTO public.roles (id, name, type) VALUES ('f9810000-0000-4000-8000-000000000002', 'Blocked role', 'general')$$,
  '42501', NULL, 'flagged user cannot insert roles'
);
SELECT throws_ok(
  $$INSERT INTO public.user_roles (id, user_id, role_id) VALUES ('f9840000-0000-4000-8000-000000000002', 'f9800000-0000-4000-8000-000000000002', 'f9810000-0000-4000-8000-000000000001')$$,
  '42501', NULL, 'flagged user cannot insert user roles'
);
SELECT throws_ok(
  $$INSERT INTO public.subsidy_items (id, category, expense_type, accounting_group_id, applicant_id, fiscal_year_id, name, requested_amount, justification) VALUES ('f9850000-0000-4000-8000-000000000002', 'activity', 'other', 'f9820000-0000-4000-8000-000000000001', 'f9800000-0000-4000-8000-000000000001', 2098, 'Blocked subsidy', 100, 'Gate test')$$,
  '42501', NULL, 'flagged user cannot insert subsidy items'
);
SELECT throws_ok(
  $$INSERT INTO public.transactions (id, date, amount, description, accounting_group_id, fiscal_year_id, created_by, financial_account_id, transaction_kind) VALUES ('f9870000-0000-4000-8000-000000000002', DATE '2098-05-02', -100, 'Blocked transaction', 'f9820000-0000-4000-8000-000000000001', 2098, 'f9800000-0000-4000-8000-000000000001', 'f9860000-0000-4000-8000-000000000001', 'expense')$$,
  '42501', NULL, 'flagged user cannot insert transactions'
);
SELECT throws_ok(
  $$INSERT INTO public.financial_accounts (id, name, type) VALUES ('f9860000-0000-4000-8000-000000000002', 'Blocked account', 'other')$$,
  '42501', NULL, 'flagged user cannot insert financial accounts'
);
SELECT throws_ok(
  $$INSERT INTO public.audit_logs (id, table_name, record_id, action, changed_by) VALUES ('f9880000-0000-4000-8000-000000000002', 'profiles', 'f9800000-0000-4000-8000-000000000001', 'INSERT', 'f9800000-0000-4000-8000-000000000001')$$,
  '42501', NULL, 'flagged user cannot insert audit logs'
);
SELECT throws_ok(
  $$INSERT INTO public.system_config (key, value, description) VALUES ('issue98_gate_blocked', 'blocked', 'Gate test')$$,
  '42501', NULL, 'flagged user cannot insert system config'
);

WITH changed AS (UPDATE public.profiles SET name = 'Changed' WHERE id = 'f9800000-0000-4000-8000-000000000001' RETURNING 1) SELECT is((SELECT count(*) FROM changed), 0::bigint, 'flagged user cannot update profiles');
WITH changed AS (UPDATE public.accounting_groups SET name = 'Changed' WHERE id = 'f9820000-0000-4000-8000-000000000001' RETURNING 1) SELECT is((SELECT count(*) FROM changed), 0::bigint, 'flagged user cannot update accounting groups');
WITH changed AS (UPDATE public.fiscal_years SET is_current = true WHERE year = 2098 RETURNING 1) SELECT is((SELECT count(*) FROM changed), 0::bigint, 'flagged user cannot update fiscal years');
WITH changed AS (UPDATE public.budgets SET amount = 2000 WHERE id = 'f9830000-0000-4000-8000-000000000001' RETURNING 1) SELECT is((SELECT count(*) FROM changed), 0::bigint, 'flagged user cannot update budgets');
WITH changed AS (UPDATE public.roles SET name = 'Changed' WHERE id = 'f9810000-0000-4000-8000-000000000001' RETURNING 1) SELECT is((SELECT count(*) FROM changed), 0::bigint, 'flagged user cannot update roles');
WITH changed AS (UPDATE public.user_roles SET created_at = now() WHERE id = 'f9840000-0000-4000-8000-000000000001' RETURNING 1) SELECT is((SELECT count(*) FROM changed), 0::bigint, 'flagged user cannot update user roles');
WITH changed AS (UPDATE public.subsidy_items SET remarks = 'Changed' WHERE id = 'f9850000-0000-4000-8000-000000000001' RETURNING 1) SELECT is((SELECT count(*) FROM changed), 0::bigint, 'flagged user cannot update subsidy items');
WITH changed AS (UPDATE public.transactions SET remarks = 'Changed' WHERE id = 'f9870000-0000-4000-8000-000000000001' RETURNING 1) SELECT is((SELECT count(*) FROM changed), 0::bigint, 'flagged user cannot update transactions');
WITH changed AS (UPDATE public.financial_accounts SET display_order = 2 WHERE id = 'f9860000-0000-4000-8000-000000000001' RETURNING 1) SELECT is((SELECT count(*) FROM changed), 0::bigint, 'flagged user cannot update financial accounts');
WITH changed AS (UPDATE public.audit_logs SET new_data = '{}'::jsonb WHERE id = 'f9880000-0000-4000-8000-000000000001' RETURNING 1) SELECT is((SELECT count(*) FROM changed), 0::bigint, 'flagged user cannot update audit logs');
WITH changed AS (UPDATE public.system_config SET value = 'Changed' WHERE key = 'issue98_gate_test' RETURNING 1) SELECT is((SELECT count(*) FROM changed), 0::bigint, 'flagged user cannot update system config');

WITH removed AS (DELETE FROM public.profiles WHERE id = 'f9800000-0000-4000-8000-000000000001' RETURNING 1) SELECT is((SELECT count(*) FROM removed), 0::bigint, 'flagged user cannot delete profiles');
WITH removed AS (DELETE FROM public.accounting_groups WHERE id = 'f9820000-0000-4000-8000-000000000001' RETURNING 1) SELECT is((SELECT count(*) FROM removed), 0::bigint, 'flagged user cannot delete accounting groups');
WITH removed AS (DELETE FROM public.fiscal_years WHERE year = 2098 RETURNING 1) SELECT is((SELECT count(*) FROM removed), 0::bigint, 'flagged user cannot delete fiscal years');
WITH removed AS (DELETE FROM public.budgets WHERE id = 'f9830000-0000-4000-8000-000000000001' RETURNING 1) SELECT is((SELECT count(*) FROM removed), 0::bigint, 'flagged user cannot delete budgets');
WITH removed AS (DELETE FROM public.roles WHERE id = 'f9810000-0000-4000-8000-000000000001' RETURNING 1) SELECT is((SELECT count(*) FROM removed), 0::bigint, 'flagged user cannot delete roles');
WITH removed AS (DELETE FROM public.user_roles WHERE id = 'f9840000-0000-4000-8000-000000000001' RETURNING 1) SELECT is((SELECT count(*) FROM removed), 0::bigint, 'flagged user cannot delete user roles');
WITH removed AS (DELETE FROM public.subsidy_items WHERE id = 'f9850000-0000-4000-8000-000000000001' RETURNING 1) SELECT is((SELECT count(*) FROM removed), 0::bigint, 'flagged user cannot delete subsidy items');
WITH removed AS (DELETE FROM public.transactions WHERE id = 'f9870000-0000-4000-8000-000000000001' RETURNING 1) SELECT is((SELECT count(*) FROM removed), 0::bigint, 'flagged user cannot delete transactions');
WITH removed AS (DELETE FROM public.financial_accounts WHERE id = 'f9860000-0000-4000-8000-000000000001' RETURNING 1) SELECT is((SELECT count(*) FROM removed), 0::bigint, 'flagged user cannot delete financial accounts');
WITH removed AS (DELETE FROM public.audit_logs WHERE id = 'f9880000-0000-4000-8000-000000000001' RETURNING 1) SELECT is((SELECT count(*) FROM removed), 0::bigint, 'flagged user cannot delete audit logs');
WITH removed AS (DELETE FROM public.system_config WHERE key = 'issue98_gate_test' RETURNING 1) SELECT is((SELECT count(*) FROM removed), 0::bigint, 'flagged user cannot delete system config');

SELECT throws_ok(
  $$SELECT * FROM public.get_budget_usage(2098)$$,
  '42501', NULL, 'get_budget_usage refuses must-change JWT'
);
SELECT throws_ok(
  $$SELECT public.create_transfer(DATE '2098-05-01', 1, 'f9860000-0000-4000-8000-000000000001', 'f9860000-0000-4000-8000-000000000002', 'Gate test', NULL, NULL, 'f9800000-0000-4000-8000-000000000001')$$,
  '42501', NULL, 'create_transfer refuses must-change JWT'
);
SELECT throws_ok(
  $$SELECT public.soft_delete_member('f9800000-0000-4000-8000-000000000002')$$,
  '42501', NULL, 'soft_delete_member refuses must-change JWT'
);
SELECT throws_ok(
  $$SELECT public.soft_delete_subsidy_item('f9850000-0000-4000-8000-000000000001')$$,
  '42501', NULL, 'soft_delete_subsidy_item refuses must-change JWT'
);

RESET ROLE;
SELECT * FROM finish();
ROLLBACK;
