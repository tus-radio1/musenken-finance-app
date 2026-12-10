-- Issue #66: every transaction belongs to a fiscal year.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT plan(10);

INSERT INTO auth.users (id, email) VALUES
('a6610000-0000-4000-8000-000000000001', 'i66-accounting@example.test');
INSERT INTO public.profiles (id, name, student_number, grade) VALUES
('a6610000-0000-4000-8000-000000000001', '会計', '9966001', 1) ON CONFLICT (id) DO NOTHING;
INSERT INTO public.roles (id, name, type) VALUES
('a6620000-0000-4000-8000-000000000001', '会計', 'accounting');
INSERT INTO public.user_roles (user_id, role_id) VALUES
('a6610000-0000-4000-8000-000000000001', 'a6620000-0000-4000-8000-000000000001');
-- Issue #71: 会計 may create transfers only in the current fiscal year, so the
-- fixture year becomes the current one for this test.
UPDATE public.fiscal_years SET is_current = false WHERE is_current IS TRUE;
INSERT INTO public.fiscal_years (year, start_date, end_date, is_current)
VALUES (2096, '2096-04-01', '2097-03-31', true) ON CONFLICT (year) DO UPDATE SET is_current = true;
INSERT INTO public.financial_accounts (id, name, type) VALUES
('a6630000-0000-4000-8000-000000000001', 'I66 cash', 'cash'),
('a6630000-0000-4000-8000-000000000002', 'I66 bank', 'bank');
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  created_by, approval_status, financial_account_id, transaction_kind
)
SELECT 'a6640000-0000-4000-8000-000000000001', '2096-05-01', -100, 'I66 fixture', id, 2096,
  'a6610000-0000-4000-8000-000000000001', 'pending', 'a6630000-0000-4000-8000-000000000001', 'expense'
FROM public.accounting_groups WHERE type = 'club' LIMIT 1;

-- Schema: the column itself refuses NULL.
SELECT col_not_null('public', 'transactions', 'fiscal_year_id', 'transactions.fiscal_year_id is NOT NULL');
SELECT is((SELECT count(*) FROM public.fiscal_years WHERE DATE '2199-05-01' BETWEEN start_date AND end_date),
  0::bigint, 'fixture date 2199-05-01 is covered by no fiscal year');

SELECT throws_ok($$INSERT INTO public.transactions (
    id, date, amount, description, accounting_group_id, fiscal_year_id,
    approval_status, financial_account_id, transaction_kind
  )
  SELECT 'a6640000-0000-4000-8000-000000000002', '2199-05-01', -1, 'I66 null year', id, NULL,
    'pending', 'a6630000-0000-4000-8000-000000000001', 'expense'
  FROM public.accounting_groups WHERE type = 'club' LIMIT 1$$,
  '23502', NULL, 'inserting a NULL fiscal_year_id fails');
SELECT throws_ok($$UPDATE public.transactions SET fiscal_year_id = NULL
  WHERE id = 'a6640000-0000-4000-8000-000000000001'$$,
  '23502', NULL, 'clearing fiscal_year_id fails');
SELECT is((SELECT fiscal_year_id FROM public.transactions WHERE id = 'a6640000-0000-4000-8000-000000000001'),
  2096, 'fixture keeps its fiscal year');

-- create_transfer: a date no fiscal year covers is refused, not inserted.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"a6610000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT throws_ok($$SELECT public.create_transfer('2199-05-01', 500, 'a6630000-0000-4000-8000-000000000001',
    'a6630000-0000-4000-8000-000000000002', 'I66 uncovered transfer', NULL, NULL, NULL)$$,
  '22023', 'No fiscal year covers the transfer date', 'create_transfer refuses an uncovered date');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.transactions WHERE description = 'I66 uncovered transfer'),
  0::bigint, 'refused transfer leaves no legs');

-- A covered date still creates both legs in that fiscal year.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"a6610000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT lives_ok($$SELECT public.create_transfer('2096-05-01', 500, 'a6630000-0000-4000-8000-000000000001',
    'a6630000-0000-4000-8000-000000000002', 'I66 covered transfer', NULL, NULL, NULL)$$,
  'create_transfer accepts a covered date');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.transactions
  WHERE description = 'I66 covered transfer' AND fiscal_year_id = 2096),
  2::bigint, 'both legs carry the covering fiscal year');

-- The definer contract is unchanged by the redefinition.
SELECT ok((SELECT p.prosecdef AND p.proconfig = ARRAY['search_path=""']
    AND NOT pg_catalog.has_function_privilege('anon', p.oid, 'EXECUTE')
    AND pg_catalog.has_function_privilege('authenticated', p.oid, 'EXECUTE')
    AND pg_catalog.has_function_privilege('service_role', p.oid, 'EXECUTE')
  FROM pg_catalog.pg_proc p
  WHERE p.oid = 'public.create_transfer(date,integer,uuid,uuid,text,text,text,uuid)'::regprocedure),
  'create_transfer keeps SECURITY DEFINER, empty search_path and its grants');

SELECT * FROM finish();
ROLLBACK;
