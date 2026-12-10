-- Issue #71: edit and delete a transfer (both legs) through the transfer RPCs,
-- 会計 attribution, and the guard that blocks single-leg writes.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT no_plan();

-- Actors: member, accountant (会計 role), admin, Tier 7 (仮部員), 部長.
INSERT INTO auth.users (id, email) VALUES
  ('a7100000-0000-4000-8000-000000000001', 'i71-member@example.test'),
  ('a7100000-0000-4000-8000-000000000002', 'i71-accountant@example.test'),
  ('a7100000-0000-4000-8000-000000000003', 'i71-admin@example.test'),
  ('a7100000-0000-4000-8000-000000000004', 'i71-tier7@example.test'),
  ('a7100000-0000-4000-8000-000000000005', 'i71-chair@example.test');
INSERT INTO public.profiles (id, name, student_number, grade) VALUES
  ('a7100000-0000-4000-8000-000000000001', 'I71 member', '9971001', 1),
  ('a7100000-0000-4000-8000-000000000002', 'I71 accountant', '9971002', 1),
  ('a7100000-0000-4000-8000-000000000003', 'I71 admin', '9971003', 1),
  ('a7100000-0000-4000-8000-000000000004', 'I71 tier7', '9971004', 1),
  ('a7100000-0000-4000-8000-000000000005', 'I71 chair', '9971005', 1) ON CONFLICT (id) DO NOTHING;
INSERT INTO public.roles (id, name, type) VALUES
  ('a7200000-0000-4000-8000-000000000001', 'I71 member', 'general'),
  ('a7200000-0000-4000-8000-000000000002', '会計', 'accounting'),
  ('a7200000-0000-4000-8000-000000000003', 'I71 admin', 'admin'),
  ('a7200000-0000-4000-8000-000000000004', '仮部員', 'general'),
  ('a7200000-0000-4000-8000-000000000005', '部長', 'general');
INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('a7100000-0000-4000-8000-000000000001', 'a7200000-0000-4000-8000-000000000001'),
  ('a7100000-0000-4000-8000-000000000002', 'a7200000-0000-4000-8000-000000000002'),
  ('a7100000-0000-4000-8000-000000000003', 'a7200000-0000-4000-8000-000000000003'),
  ('a7100000-0000-4000-8000-000000000004', 'a7200000-0000-4000-8000-000000000004'),
  ('a7100000-0000-4000-8000-000000000005', 'a7200000-0000-4000-8000-000000000005');

-- Fiscal years: 2095 is current; 2094 and 2093 are past years.
UPDATE public.fiscal_years SET is_current = false WHERE is_current IS TRUE;
INSERT INTO public.fiscal_years (year, start_date, end_date, is_current) VALUES
  (2093, '2093-04-01', '2094-03-31', false),
  (2094, '2094-04-01', '2095-03-31', false),
  (2095, '2095-04-01', '2096-03-31', true);

-- Wallets: two active, one inactive.
INSERT INTO public.financial_accounts (id, name, type, is_active) VALUES
  ('a7300000-0000-4000-8000-000000000001', 'I71 cash', 'cash', true),
  ('a7300000-0000-4000-8000-000000000002', 'I71 bank', 'bank', true),
  ('a7300000-0000-4000-8000-000000000003', 'I71 closed', 'other', false);

-- Context for the JWT-scoped assertions (temp objects are owned by postgres).
CREATE TEMP TABLE i71 (k text PRIMARY KEY, tid uuid);
CREATE TEMP TABLE i71_before (k text PRIMARY KEY, v_out integer, v_in integer);
CREATE TEMP VIEW i71_ver AS
  SELECT c.k, c.tid, o.version AS v_out, i.version AS v_in
  FROM i71 AS c
  JOIN public.transactions AS o ON o.transfer_id = c.tid AND o.amount < 0
  JOIN public.transactions AS i ON i.transfer_id = c.tid AND i.amount > 0;
GRANT SELECT ON i71, i71_before, i71_ver TO authenticated;

-- ---------------------------------------------------------------------------
-- create_transfer: 会計 attribution, real actor in the audit log
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"a7100000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT lives_ok($$SELECT public.create_transfer('2095-05-01', 700,
  'a7300000-0000-4000-8000-000000000001', 'a7300000-0000-4000-8000-000000000002',
  'I71 base', NULL, NULL, 'a7100000-0000-4000-8000-000000000001')$$,
  'accountant creates a transfer in the current fiscal year');
RESET ROLE;

SELECT is((SELECT count(*) FROM public.transactions WHERE description = 'I71 base'
    AND created_by = '9701edd2-bd9d-4d57-9dd6-7235686103bf'
    AND approved_by = '9701edd2-bd9d-4d57-9dd6-7235686103bf'
    AND approval_status = 'approved'),
  2::bigint, 'create_transfer stores the 会計 system user as applicant and approver');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'transactions' AND action = 'INSERT'
    AND new_data->>'description' = 'I71 base'
    AND changed_by = 'a7100000-0000-4000-8000-000000000002' AND actor_kind = 'user'),
  2::bigint, 'the audit INSERT rows keep the real actor');

INSERT INTO i71 SELECT 'base', transfer_id FROM public.transactions WHERE description = 'I71 base' LIMIT 1;
INSERT INTO i71_before SELECT k, v_out, v_in FROM i71_ver WHERE k = 'base';

-- create_transfer: wallet and fiscal-year rules
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"a7100000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT throws_ok($$SELECT public.create_transfer('2095-05-01', 10,
  'a7300000-0000-4000-8000-000000000001', 'a7300000-0000-4000-8000-000000000003',
  'I71 inactive create')$$, '22023', 'Transfer wallet must be active',
  'create_transfer refuses an inactive wallet');
SELECT throws_ok($$SELECT public.create_transfer('2094-05-01', 10,
  'a7300000-0000-4000-8000-000000000001', 'a7300000-0000-4000-8000-000000000002',
  'I71 accountant past create')$$, '42501', 'transfer_past_fiscal_year',
  'accountant cannot create a transfer in a past fiscal year');
SELECT set_config('request.jwt.claims', '{"sub":"a7100000-0000-4000-8000-000000000003","role":"authenticated"}', true);
SELECT lives_ok($$SELECT public.create_transfer('2094-05-01', 300,
  'a7300000-0000-4000-8000-000000000001', 'a7300000-0000-4000-8000-000000000002',
  'I71 past', NULL, NULL, NULL)$$, 'admin creates a transfer in a past fiscal year');
RESET ROLE;
INSERT INTO i71 SELECT 'past', transfer_id FROM public.transactions WHERE description = 'I71 past' LIMIT 1;

-- ---------------------------------------------------------------------------
-- update_transfer: happy path
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"a7100000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT lives_ok($$SELECT public.update_transfer(
  (SELECT tid FROM i71 WHERE k = 'base'),
  (SELECT v_out FROM i71_before WHERE k = 'base'), (SELECT v_in FROM i71_before WHERE k = 'base'),
  '2095-06-15', 900,
  'a7300000-0000-4000-8000-000000000002', 'a7300000-0000-4000-8000-000000000001',
  '  I71 edited  ', 'I71 note')$$,
  'accountant edits both legs of a current-year transfer');
RESET ROLE;

SELECT is((SELECT count(*) FROM public.transactions WHERE transfer_id = (SELECT tid FROM i71 WHERE k = 'base')),
  2::bigint, 'the edited transfer still has exactly two legs');
SELECT ok((SELECT bool_and(date = DATE '2095-06-15' AND fiscal_year_id = 2095
    AND description = 'I71 edited' AND remarks = 'I71 note'
    AND approval_status = 'approved'
    AND created_by = '9701edd2-bd9d-4d57-9dd6-7235686103bf'
    AND approved_by = '9701edd2-bd9d-4d57-9dd6-7235686103bf'
    AND ((amount = -900 AND financial_account_id = 'a7300000-0000-4000-8000-000000000002')
      OR (amount = 900 AND financial_account_id = 'a7300000-0000-4000-8000-000000000001')))
  FROM public.transactions WHERE transfer_id = (SELECT tid FROM i71 WHERE k = 'base')),
  'both legs carry the new date, amount, wallets, description and remarks; attribution unchanged');
SELECT ok((SELECT v.v_out > b.v_out AND v.v_in > b.v_in
  FROM i71_ver AS v JOIN i71_before AS b USING (k) WHERE k = 'base'),
  'both legs got a new version');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'transactions' AND action = 'UPDATE'
    AND new_data->>'transfer_id' = (SELECT tid::text FROM i71 WHERE k = 'base')
    AND changed_by = 'a7100000-0000-4000-8000-000000000002' AND actor_kind = 'user'),
  2::bigint, 'two audit UPDATE rows (one per leg) attributed to the real actor');

-- ---------------------------------------------------------------------------
-- update_transfer: conflicts, validation, consistency
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"a7100000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT throws_ok($$SELECT public.update_transfer(
  (SELECT tid FROM i71 WHERE k = 'base'),
  (SELECT v_out FROM i71_before WHERE k = 'base'), (SELECT v_in FROM i71_before WHERE k = 'base'),
  '2095-06-15', 1000,
  'a7300000-0000-4000-8000-000000000002', 'a7300000-0000-4000-8000-000000000001', 'stale', NULL)$$,
  '55000', 'transfer_conflict', 'stale versions on both legs are rejected');
SELECT throws_ok($$SELECT public.update_transfer(
  (SELECT tid FROM i71 WHERE k = 'base'),
  (SELECT v_out FROM i71_ver WHERE k = 'base'), (SELECT v_in FROM i71_before WHERE k = 'base'),
  '2095-06-15', 1000,
  'a7300000-0000-4000-8000-000000000002', 'a7300000-0000-4000-8000-000000000001', 'stale', NULL)$$,
  '55000', 'transfer_conflict', 'a stale version on one leg alone is rejected');
SELECT is((SELECT count(*) FROM public.transactions
    WHERE transfer_id = (SELECT tid FROM i71 WHERE k = 'base') AND amount IN (-900, 900) AND description = 'I71 edited'),
  2::bigint, 'a rejected edit changes neither leg');
SELECT throws_ok($$SELECT public.update_transfer(
  (SELECT tid FROM i71 WHERE k = 'base'),
  (SELECT v_out FROM i71_ver WHERE k = 'base'), (SELECT v_in FROM i71_ver WHERE k = 'base'),
  '2095-06-15', 0,
  'a7300000-0000-4000-8000-000000000002', 'a7300000-0000-4000-8000-000000000001', 'x', NULL)$$,
  '22023', 'Transfer amount must be positive', 'a zero amount is rejected');
SELECT throws_ok($$SELECT public.update_transfer(
  (SELECT tid FROM i71 WHERE k = 'base'),
  (SELECT v_out FROM i71_ver WHERE k = 'base'), (SELECT v_in FROM i71_ver WHERE k = 'base'),
  '2095-06-15', 10,
  'a7300000-0000-4000-8000-000000000002', 'a7300000-0000-4000-8000-000000000002', 'x', NULL)$$,
  '22023', 'Source and destination accounts must be different', 'identical wallets are rejected');
SELECT throws_ok($$SELECT public.update_transfer(
  (SELECT tid FROM i71 WHERE k = 'base'),
  (SELECT v_out FROM i71_ver WHERE k = 'base'), (SELECT v_in FROM i71_ver WHERE k = 'base'),
  '2095-06-15', 10,
  'a7300000-0000-4000-8000-000000000002', 'a7300000-0000-4000-8000-000000000001', '   ', NULL)$$,
  '22023', 'Transfer description is required', 'a blank description is rejected');
SELECT throws_ok($$SELECT public.update_transfer(
  (SELECT tid FROM i71 WHERE k = 'base'),
  (SELECT v_out FROM i71_ver WHERE k = 'base'), (SELECT v_in FROM i71_ver WHERE k = 'base'),
  '2199-06-15', 10,
  'a7300000-0000-4000-8000-000000000002', 'a7300000-0000-4000-8000-000000000001', 'x', NULL)$$,
  '22023', 'No fiscal year covers the transfer date', 'a date outside every fiscal year is rejected');
SELECT throws_ok($$SELECT public.update_transfer(
  (SELECT tid FROM i71 WHERE k = 'base'),
  (SELECT v_out FROM i71_ver WHERE k = 'base'), (SELECT v_in FROM i71_ver WHERE k = 'base'),
  '2095-06-15', 10,
  'a7300000-0000-4000-8000-000000000002', 'a7300000-0000-4000-8000-000000000003', 'x', NULL)$$,
  '22023', 'Transfer wallet must be active', 'a newly chosen inactive wallet is rejected');
SELECT throws_ok($$SELECT public.update_transfer(
  'a7900000-0000-4000-8000-000000000001', 1, 1,
  '2095-06-15', 10,
  'a7300000-0000-4000-8000-000000000002', 'a7300000-0000-4000-8000-000000000001', 'x', NULL)$$,
  'P0002', 'transfer_not_found', 'an unknown transfer id is reported as not found');

-- An unchanged wallet that has since been deactivated stays valid.
RESET ROLE;
UPDATE public.financial_accounts SET is_active = false WHERE id = 'a7300000-0000-4000-8000-000000000002';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"a7100000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT lives_ok($$SELECT public.update_transfer(
  (SELECT tid FROM i71 WHERE k = 'base'),
  (SELECT v_out FROM i71_ver WHERE k = 'base'), (SELECT v_in FROM i71_ver WHERE k = 'base'),
  '2095-06-15', 950,
  'a7300000-0000-4000-8000-000000000002', 'a7300000-0000-4000-8000-000000000001', 'I71 edited', 'I71 note')$$,
  'an unchanged inactive wallet does not block an edit');
RESET ROLE;
UPDATE public.financial_accounts SET is_active = true WHERE id = 'a7300000-0000-4000-8000-000000000002';

-- Inconsistent groups (built as postgres, which the guard trusts).
INSERT INTO public.transactions (id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, transaction_kind, transfer_id, created_by, approval_status, approved_by, approved_at)
SELECT v.id::uuid, '2095-07-01', v.amount, 'I71 broken', g.id, 2095,
  'a7300000-0000-4000-8000-000000000001', 'transfer', v.tid::uuid,
  '9701edd2-bd9d-4d57-9dd6-7235686103bf', 'approved', '9701edd2-bd9d-4d57-9dd6-7235686103bf', now()
FROM public.accounting_groups AS g,
  (VALUES
    ('a7400000-0000-4000-8000-000000000001', -100, 'a7500000-0000-4000-8000-000000000001'),
    ('a7400000-0000-4000-8000-000000000002', -100, 'a7500000-0000-4000-8000-000000000002'),
    ('a7400000-0000-4000-8000-000000000003', 250, 'a7500000-0000-4000-8000-000000000002')
  ) AS v(id, amount, tid)
WHERE g.type = 'club';
INSERT INTO i71 VALUES ('orphan', 'a7500000-0000-4000-8000-000000000001'), ('mismatch', 'a7500000-0000-4000-8000-000000000002');

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"a7100000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT throws_ok($$SELECT public.update_transfer((SELECT tid FROM i71 WHERE k = 'orphan'), 1, 1,
  '2095-07-01', 10, 'a7300000-0000-4000-8000-000000000002', 'a7300000-0000-4000-8000-000000000001', 'x', NULL)$$,
  '55000', 'transfer_inconsistent', 'update refuses a transfer with a single leg');
SELECT throws_ok($$SELECT public.update_transfer((SELECT tid FROM i71 WHERE k = 'mismatch'), 1, 1,
  '2095-07-01', 10, 'a7300000-0000-4000-8000-000000000002', 'a7300000-0000-4000-8000-000000000001', 'x', NULL)$$,
  '55000', 'transfer_inconsistent', 'update refuses legs whose amounts do not cancel');
SELECT throws_ok($$SELECT public.delete_transfer((SELECT tid FROM i71 WHERE k = 'orphan'), 1, 1)$$,
  '55000', 'transfer_inconsistent', 'delete refuses a transfer with a single leg');
SELECT throws_ok($$SELECT public.delete_transfer((SELECT tid FROM i71 WHERE k = 'mismatch'), 1, 1)$$,
  '55000', 'transfer_inconsistent', 'delete refuses legs whose amounts do not cancel');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.transactions WHERE description = 'I71 broken'), 3::bigint,
  'inconsistent groups are left untouched');

-- ---------------------------------------------------------------------------
-- Permissions
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"a7100000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT throws_ok($$SELECT public.update_transfer((SELECT tid FROM i71 WHERE k = 'base'),
  (SELECT v_out FROM i71_ver WHERE k = 'base'), (SELECT v_in FROM i71_ver WHERE k = 'base'),
  '2095-06-15', 10, 'a7300000-0000-4000-8000-000000000002', 'a7300000-0000-4000-8000-000000000001', 'x', NULL)$$,
  '42501', NULL, 'a member cannot update a transfer');
SELECT throws_ok($$SELECT public.delete_transfer((SELECT tid FROM i71 WHERE k = 'base'),
  (SELECT v_out FROM i71_ver WHERE k = 'base'), (SELECT v_in FROM i71_ver WHERE k = 'base'))$$,
  '42501', NULL, 'a member cannot delete a transfer');
SELECT set_config('request.jwt.claims', '{"sub":"a7100000-0000-4000-8000-000000000005","role":"authenticated"}', true);
SELECT throws_ok($$SELECT public.update_transfer((SELECT tid FROM i71 WHERE k = 'base'), 1, 1,
  '2095-06-15', 10, 'a7300000-0000-4000-8000-000000000002', 'a7300000-0000-4000-8000-000000000001', 'x', NULL)$$,
  '42501', NULL, '部長 cannot update a transfer');
SELECT throws_ok($$SELECT public.delete_transfer((SELECT tid FROM i71 WHERE k = 'base'), 1, 1)$$,
  '42501', NULL, '部長 cannot delete a transfer');
SELECT set_config('request.jwt.claims', '{"sub":"a7100000-0000-4000-8000-000000000004","role":"authenticated"}', true);
SELECT throws_ok($$SELECT public.update_transfer((SELECT tid FROM i71 WHERE k = 'base'), 1, 1,
  '2095-06-15', 10, 'a7300000-0000-4000-8000-000000000002', 'a7300000-0000-4000-8000-000000000001', 'x', NULL)$$,
  '42501', NULL, 'a Tier 7 user cannot update a transfer');
SELECT throws_ok($$SELECT public.delete_transfer((SELECT tid FROM i71 WHERE k = 'base'), 1, 1)$$,
  '42501', NULL, 'a Tier 7 user cannot delete a transfer');
SELECT set_config('request.jwt.claims', '{"sub":"a7100000-0000-4000-8000-000000000002","role":"authenticated","app_metadata":{"must_change_password":true}}', true);
SELECT throws_ok($$SELECT public.update_transfer((SELECT tid FROM i71 WHERE k = 'base'), 1, 1,
  '2095-06-15', 10, 'a7300000-0000-4000-8000-000000000002', 'a7300000-0000-4000-8000-000000000001', 'x', NULL)$$,
  '42501', 'Password change required', 'a must-change-password session cannot update a transfer');
SELECT throws_ok($$SELECT public.delete_transfer((SELECT tid FROM i71 WHERE k = 'base'), 1, 1)$$,
  '42501', 'Password change required', 'a must-change-password session cannot delete a transfer');
RESET ROLE;
SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claims', '{"role":"anon"}', true);
SELECT throws_ok($$SELECT public.update_transfer('a7900000-0000-4000-8000-000000000001', 1, 1,
  '2095-06-15', 10, 'a7300000-0000-4000-8000-000000000002', 'a7300000-0000-4000-8000-000000000001', 'x', NULL)$$,
  '42501', NULL, 'anon has no EXECUTE on update_transfer');
SELECT throws_ok($$SELECT public.delete_transfer('a7900000-0000-4000-8000-000000000001', 1, 1)$$,
  '42501', NULL, 'anon has no EXECUTE on delete_transfer');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.transactions WHERE transfer_id = (SELECT tid FROM i71 WHERE k = 'base')),
  2::bigint, 'refused callers left the transfer intact');

-- ---------------------------------------------------------------------------
-- Fiscal-year rule: accountant current year only, admin any year
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"a7100000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT throws_ok($$SELECT public.update_transfer((SELECT tid FROM i71 WHERE k = 'past'),
  (SELECT v_out FROM i71_ver WHERE k = 'past'), (SELECT v_in FROM i71_ver WHERE k = 'past'),
  '2094-06-01', 10, 'a7300000-0000-4000-8000-000000000001', 'a7300000-0000-4000-8000-000000000002', 'x', NULL)$$,
  '42501', 'transfer_past_fiscal_year', 'accountant cannot edit a past-year transfer');
SELECT throws_ok($$SELECT public.update_transfer((SELECT tid FROM i71 WHERE k = 'base'),
  (SELECT v_out FROM i71_ver WHERE k = 'base'), (SELECT v_in FROM i71_ver WHERE k = 'base'),
  '2094-06-01', 10, 'a7300000-0000-4000-8000-000000000002', 'a7300000-0000-4000-8000-000000000001', 'x', NULL)$$,
  '42501', 'transfer_past_fiscal_year', 'accountant cannot move a transfer into a past year');
SELECT throws_ok($$SELECT public.delete_transfer((SELECT tid FROM i71 WHERE k = 'past'),
  (SELECT v_out FROM i71_ver WHERE k = 'past'), (SELECT v_in FROM i71_ver WHERE k = 'past'))$$,
  '42501', 'transfer_past_fiscal_year', 'accountant cannot delete a past-year transfer');
SELECT set_config('request.jwt.claims', '{"sub":"a7100000-0000-4000-8000-000000000003","role":"authenticated"}', true);
SELECT lives_ok($$SELECT public.update_transfer((SELECT tid FROM i71 WHERE k = 'past'),
  (SELECT v_out FROM i71_ver WHERE k = 'past'), (SELECT v_in FROM i71_ver WHERE k = 'past'),
  '2094-06-01', 350, 'a7300000-0000-4000-8000-000000000001', 'a7300000-0000-4000-8000-000000000002', 'I71 past edited', NULL)$$,
  'admin edits a past-year transfer');
SELECT lives_ok($$SELECT public.update_transfer((SELECT tid FROM i71 WHERE k = 'base'),
  (SELECT v_out FROM i71_ver WHERE k = 'base'), (SELECT v_in FROM i71_ver WHERE k = 'base'),
  '2094-06-01', 960, 'a7300000-0000-4000-8000-000000000002', 'a7300000-0000-4000-8000-000000000001', 'I71 edited', NULL)$$,
  'admin moves a transfer into a past year');
SELECT lives_ok($$SELECT public.update_transfer((SELECT tid FROM i71 WHERE k = 'base'),
  (SELECT v_out FROM i71_ver WHERE k = 'base'), (SELECT v_in FROM i71_ver WHERE k = 'base'),
  '2095-06-15', 960, 'a7300000-0000-4000-8000-000000000002', 'a7300000-0000-4000-8000-000000000001', 'I71 edited', NULL)$$,
  'admin moves it back to the current year');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Guard trigger: no single-leg writes by API roles
-- ---------------------------------------------------------------------------
INSERT INTO public.transactions (id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, transaction_kind, created_by, approval_status)
SELECT 'a7400000-0000-4000-8000-000000000009', '2095-06-01', -5, 'I71 plain expense', id, 2095,
  'a7300000-0000-4000-8000-000000000001', 'expense', 'a7100000-0000-4000-8000-000000000003', 'pending'
FROM public.accounting_groups WHERE type = 'club' LIMIT 1;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"a7100000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT throws_ok($$UPDATE public.transactions SET description = 'direct'
  WHERE transfer_id = (SELECT tid FROM i71 WHERE k = 'base') AND amount < 0$$,
  '42501', 'transactions: transfer legs change only through transfer RPCs', 'accountant cannot UPDATE a single leg');
SELECT throws_ok($$DELETE FROM public.transactions
  WHERE transfer_id = (SELECT tid FROM i71 WHERE k = 'base') AND amount < 0$$,
  '42501', 'transactions: transfer legs change only through transfer RPCs', 'accountant cannot DELETE a single leg');
SELECT set_config('request.jwt.claims', '{"sub":"a7100000-0000-4000-8000-000000000003","role":"authenticated"}', true);
SELECT throws_ok($$UPDATE public.transactions SET description = 'direct'
  WHERE transfer_id = (SELECT tid FROM i71 WHERE k = 'base') AND amount > 0$$,
  '42501', 'transactions: transfer legs change only through transfer RPCs', 'admin cannot UPDATE a single leg');
SELECT throws_ok($$DELETE FROM public.transactions
  WHERE transfer_id = (SELECT tid FROM i71 WHERE k = 'base') AND amount > 0$$,
  '42501', 'transactions: transfer legs change only through transfer RPCs', 'admin cannot DELETE a single leg');
SELECT throws_ok($$INSERT INTO public.transactions (date, amount, description, accounting_group_id, fiscal_year_id,
    financial_account_id, transaction_kind, transfer_id, created_by, approval_status)
  SELECT '2095-06-01', -5, 'direct leg', id, 2095, 'a7300000-0000-4000-8000-000000000001', 'transfer',
    pg_catalog.gen_random_uuid(), 'a7100000-0000-4000-8000-000000000003', 'pending'
  FROM public.accounting_groups WHERE type = 'club' LIMIT 1$$,
  '42501', 'transactions: transfer legs change only through transfer RPCs', 'admin cannot INSERT a transfer leg');
SELECT throws_ok($$UPDATE public.transactions SET transaction_kind = 'transfer'
  WHERE id = 'a7400000-0000-4000-8000-000000000009'$$,
  '42501', 'transactions: transfer legs change only through transfer RPCs', 'admin cannot relabel an expense as a transfer');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.transactions WHERE transfer_id = (SELECT tid FROM i71 WHERE k = 'base')),
  2::bigint, 'the transfer is still whole after the direct write attempts');
SELECT is((SELECT count(*) FROM public.transactions WHERE description IN ('direct', 'direct leg')),
  0::bigint, 'no direct write took effect');

-- ---------------------------------------------------------------------------
-- delete_transfer
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"a7100000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT throws_ok($$SELECT public.delete_transfer((SELECT tid FROM i71 WHERE k = 'base'),
  (SELECT v_out FROM i71_before WHERE k = 'base'), (SELECT v_in FROM i71_before WHERE k = 'base'))$$,
  '55000', 'transfer_conflict', 'delete with stale versions is rejected');
SELECT is((SELECT count(*) FROM public.transactions WHERE transfer_id = (SELECT tid FROM i71 WHERE k = 'base')),
  2::bigint, 'a rejected delete removes nothing');
SELECT is((SELECT public.delete_transfer((SELECT tid FROM i71 WHERE k = 'base'),
  (SELECT v_out FROM i71_ver WHERE k = 'base'), (SELECT v_in FROM i71_ver WHERE k = 'base'))),
  2, 'accountant deletes both legs of a current-year transfer');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.transactions WHERE description = 'I71 edited'),
  0::bigint, 'both legs are physically gone');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'transactions' AND action = 'DELETE'
    AND old_data->>'description' = 'I71 edited'
    AND changed_by = 'a7100000-0000-4000-8000-000000000002' AND actor_kind = 'user'),
  2::bigint, 'two audit DELETE rows (one per leg) attributed to the real actor');

-- ---------------------------------------------------------------------------
-- delete_group_year_data still removes transfer legs (it runs as its owner)
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"a7100000-0000-4000-8000-000000000003","role":"authenticated"}', true);
SELECT lives_ok($$SELECT public.create_transfer('2093-05-01', 40,
  'a7300000-0000-4000-8000-000000000001', 'a7300000-0000-4000-8000-000000000002', 'I71 bulk', NULL, NULL, NULL)$$,
  'admin creates a transfer for the bulk-delete check');
SELECT lives_ok($$SELECT public.delete_group_year_data((SELECT id FROM public.accounting_groups WHERE type = 'club' LIMIT 1), 2093)$$,
  'delete_group_year_data runs on a year holding transfer legs');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.transactions WHERE description = 'I71 bulk'), 0::bigint,
  'delete_group_year_data removed the transfer legs despite the guard');

-- ---------------------------------------------------------------------------
-- Backfill and the accounting user resolver
-- ---------------------------------------------------------------------------
INSERT INTO public.transactions (id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, transaction_kind, transfer_id, created_by, approval_status, approved_by, approved_at)
SELECT v.id::uuid, '2095-08-01', v.amount, 'I71 legacy', g.id, 2095,
  'a7300000-0000-4000-8000-000000000001', 'transfer', v.tid::uuid,
  'a7100000-0000-4000-8000-000000000002', v.status::public.approval_status,
  CASE WHEN v.status = 'approved' THEN 'a7100000-0000-4000-8000-000000000002'::uuid END,
  CASE WHEN v.status = 'approved' THEN now() END
FROM public.accounting_groups AS g,
  (VALUES
    ('a7600000-0000-4000-8000-000000000001', -30, 'a7700000-0000-4000-8000-000000000001', 'approved'),
    ('a7600000-0000-4000-8000-000000000002', 30, 'a7700000-0000-4000-8000-000000000001', 'approved'),
    ('a7600000-0000-4000-8000-000000000003', -20, 'a7700000-0000-4000-8000-000000000002', 'pending'),
    ('a7600000-0000-4000-8000-000000000004', 20, 'a7700000-0000-4000-8000-000000000002', 'pending')
  ) AS v(id, amount, tid, status)
WHERE g.type = 'club';
-- The migration runs without a JWT; drop the claims left by earlier cases.
SELECT set_config('request.jwt.claims', '', true);
SELECT is(private.attribute_transfer_legs_to_accounting(), 4::bigint,
  'the backfill rewrites the four legacy legs');
SELECT is((SELECT count(*) FROM public.transactions WHERE description = 'I71 legacy' AND approval_status = 'approved'
    AND created_by = '9701edd2-bd9d-4d57-9dd6-7235686103bf'
    AND approved_by = '9701edd2-bd9d-4d57-9dd6-7235686103bf'),
  2::bigint, 'approved legacy legs get 会計 as applicant and approver');
SELECT is((SELECT count(*) FROM public.transactions WHERE description = 'I71 legacy' AND approval_status = 'pending'
    AND created_by = '9701edd2-bd9d-4d57-9dd6-7235686103bf' AND approved_by IS NULL AND approved_at IS NULL),
  2::bigint, 'pending legacy legs keep their status and get no approver');
SELECT is(private.attribute_transfer_legs_to_accounting(), 0::bigint, 'the backfill is idempotent');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'transactions' AND action = 'UPDATE'
    AND new_data->>'description' = 'I71 legacy' AND actor_kind = 'unknown'),
  4::bigint, 'backfill audit rows are attributed to no user');

SELECT is(private.accounting_system_user_id(), '9701edd2-bd9d-4d57-9dd6-7235686103bf'::uuid,
  'the resolver returns the seeded 会計 system user');
UPDATE public.system_config SET value = 'a7800000-0000-4000-8000-000000000001' WHERE key = 'accounting_user_id';
SELECT throws_ok($$SELECT private.accounting_system_user_id()$$, 'P0002', 'Accounting system user not configured',
  'the resolver fails closed when the configured profile is missing');
UPDATE public.system_config SET value = 'a7100000-0000-4000-8000-000000000003' WHERE key = 'accounting_user_id';
SELECT is(private.accounting_system_user_id(), 'a7100000-0000-4000-8000-000000000003'::uuid,
  'the resolver follows system_config');
UPDATE public.system_config SET value = '9701edd2-bd9d-4d57-9dd6-7235686103bf' WHERE key = 'accounting_user_id';

-- ---------------------------------------------------------------------------
-- Function attributes and grants
-- ---------------------------------------------------------------------------
SELECT ok((SELECT pg_catalog.bool_and(p.prosecdef AND p.proconfig = ARRAY['search_path=""']
      AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
      AND NOT pg_catalog.has_function_privilege('anon', p.oid, 'EXECUTE')
      AND pg_catalog.has_function_privilege('authenticated', p.oid, 'EXECUTE'))
  FROM pg_catalog.pg_proc AS p
  WHERE p.oid IN (
    'public.update_transfer(uuid,integer,integer,date,integer,uuid,uuid,text,text)'::regprocedure,
    'public.delete_transfer(uuid,integer,integer)'::regprocedure)),
  'update_transfer and delete_transfer are postgres-owned definers, authenticated-only');
SELECT ok((SELECT pg_catalog.bool_and(NOT pg_catalog.has_function_privilege(r, p.oid, 'EXECUTE'))
  FROM pg_catalog.pg_proc AS p, unnest(ARRAY['anon', 'authenticated', 'service_role']) AS r
  WHERE p.oid IN (
    'private.accounting_system_user_id()'::regprocedure,
    'private.guard_transfer_legs()'::regprocedure,
    'private.attribute_transfer_legs_to_accounting()'::regprocedure)),
  'the private helpers are not executable by API roles');

SELECT * FROM finish();
ROLLBACK;
