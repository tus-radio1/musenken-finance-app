-- Issue #67: get_wallet_balances sums every group's real transactions per
-- wallet, from approval onward, through the end of the selected fiscal year.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT plan(27);

INSERT INTO auth.users (id, email) VALUES
  ('e6710000-0000-4000-8000-000000000001', 'wallet-accounting@example.test'),
  ('e6710000-0000-4000-8000-000000000002', 'wallet-chair@example.test'),
  ('e6710000-0000-4000-8000-000000000003', 'wallet-leader@example.test'),
  ('e6710000-0000-4000-8000-000000000004', 'wallet-general@example.test'),
  ('e6710000-0000-4000-8000-000000000005', 'wallet-provisional@example.test'),
  ('e6710000-0000-4000-8000-000000000006', 'wallet-admin@example.test');
INSERT INTO public.profiles (id, name, student_number, grade)
SELECT u.id, 'Wallet ' || right(u.id::text, 1), '99671' || right(u.id::text, 2), 1
FROM auth.users AS u
WHERE u.id::text LIKE 'e6710000-0000-4000-8000-%'
ON CONFLICT (id) DO NOTHING;

-- accounting_groups_single_club allows one club row: park the seeded club group
-- so this fixture owns the slot (rolled back with the rest of the test).
UPDATE public.accounting_groups SET type = 'general' WHERE type = 'club';
INSERT INTO public.accounting_groups (id, name, type) VALUES
  ('e6720000-0000-4000-8000-000000000001', 'pgtap wallet club', 'club'),
  ('e6720000-0000-4000-8000-000000000002', 'pgtap wallet team', 'team'),
  ('e6720000-0000-4000-8000-000000000003', 'pgtap wallet general', 'general');
INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('e6730000-0000-4000-8000-000000000001', '会計', 'accounting', NULL),
  ('e6730000-0000-4000-8000-000000000002', '部長', 'general', NULL),
  ('e6730000-0000-4000-8000-000000000003', '班長', 'leader', 'e6720000-0000-4000-8000-000000000002'),
  ('e6730000-0000-4000-8000-000000000004', 'pgtap wallet member', 'general', 'e6720000-0000-4000-8000-000000000002'),
  ('e6730000-0000-4000-8000-000000000005', '仮部員', 'general', NULL),
  ('e6730000-0000-4000-8000-000000000006', 'pgtap wallet admin', 'admin', NULL);
INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('e6710000-0000-4000-8000-000000000001', 'e6730000-0000-4000-8000-000000000001'),
  ('e6710000-0000-4000-8000-000000000002', 'e6730000-0000-4000-8000-000000000002'),
  ('e6710000-0000-4000-8000-000000000003', 'e6730000-0000-4000-8000-000000000003'),
  ('e6710000-0000-4000-8000-000000000004', 'e6730000-0000-4000-8000-000000000004'),
  ('e6710000-0000-4000-8000-000000000005', 'e6730000-0000-4000-8000-000000000005'),
  ('e6710000-0000-4000-8000-000000000006', 'e6730000-0000-4000-8000-000000000006');

-- Three fiscal years so the cut-off can be checked on both sides.
INSERT INTO public.fiscal_years (year, start_date, end_date) VALUES
  (2093, DATE '2093-04-01', DATE '2094-03-31'),
  (2094, DATE '2094-04-01', DATE '2095-03-31'),
  (2095, DATE '2095-04-01', DATE '2096-03-31');

-- Test-owned wallets, so pre-existing local data in 金庫/銀行口座 never
-- changes the expected sums. W3 is deactivated after its rows are inserted.
INSERT INTO public.financial_accounts (id, name, type, display_order, is_active) VALUES
  ('e6740000-0000-4000-8000-000000000001', 'pgtap wallet A', 'cash', 9001, true),
  ('e6740000-0000-4000-8000-000000000002', 'pgtap wallet B', 'bank', 9002, true),
  ('e6740000-0000-4000-8000-000000000003', 'pgtap wallet retired', 'other', 9003, true),
  ('e6740000-0000-4000-8000-000000000004', 'pgtap wallet empty', 'other', 9004, false);

INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  approval_status, created_by, financial_account_id, transaction_kind,
  transfer_id, deleted_at
)
SELECT v.id::uuid, v.tx_date::date, v.amount, 'Wallet balance fixture',
  v.group_id::uuid, v.fy, v.status::public.approval_status,
  'e6710000-0000-4000-8000-000000000004', v.wallet::uuid, v.kind,
  v.transfer_id::uuid, v.deleted_at::timestamptz
FROM (VALUES
  -- Wallet A, 2093: club opening balance (繰越) plus a team expense.
  ('e6750000-0000-4000-8000-000000000001', '2093-04-01', 100000, 'e6720000-0000-4000-8000-000000000001', 2093, 'approved', 'e6740000-0000-4000-8000-000000000001', 'income', NULL, NULL),
  ('e6750000-0000-4000-8000-000000000002', '2093-06-01', -1000, 'e6720000-0000-4000-8000-000000000002', 2093, 'refunded', 'e6740000-0000-4000-8000-000000000001', 'expense', NULL, NULL),
  -- Wallet A, 2094: each counted status in a different group.
  ('e6750000-0000-4000-8000-000000000003', '2094-05-01', -200, 'e6720000-0000-4000-8000-000000000002', 2094, 'accepted', 'e6740000-0000-4000-8000-000000000001', 'expense', NULL, NULL),
  ('e6750000-0000-4000-8000-000000000004', '2094-05-02', -300, 'e6720000-0000-4000-8000-000000000003', 2094, 'receipt_received', 'e6740000-0000-4000-8000-000000000001', 'expense', NULL, NULL),
  ('e6750000-0000-4000-8000-000000000005', '2094-05-03', 400, 'e6720000-0000-4000-8000-000000000003', 2094, 'received', 'e6740000-0000-4000-8000-000000000001', 'income', NULL, NULL),
  -- Excluded: pending, rejected, soft-deleted (approved but deleted).
  ('e6750000-0000-4000-8000-000000000006', '2094-05-04', -7000, 'e6720000-0000-4000-8000-000000000001', 2094, 'pending', 'e6740000-0000-4000-8000-000000000001', 'expense', NULL, NULL),
  ('e6750000-0000-4000-8000-000000000007', '2094-05-05', -8000, 'e6720000-0000-4000-8000-000000000002', 2094, 'rejected', 'e6740000-0000-4000-8000-000000000001', 'expense', NULL, NULL),
  ('e6750000-0000-4000-8000-000000000008', '2094-05-06', -9000, 'e6720000-0000-4000-8000-000000000003', 2094, 'approved', 'e6740000-0000-4000-8000-000000000001', 'expense', NULL, '2094-05-07'),
  -- Transfer A -> B in 2094: both legs count.
  ('e6750000-0000-4000-8000-000000000009', '2094-06-01', -5000, 'e6720000-0000-4000-8000-000000000001', 2094, 'approved', 'e6740000-0000-4000-8000-000000000001', 'transfer', 'e6760000-0000-4000-8000-000000000001', NULL),
  ('e6750000-0000-4000-8000-000000000010', '2094-06-01', 5000, 'e6720000-0000-4000-8000-000000000001', 2094, 'approved', 'e6740000-0000-4000-8000-000000000002', 'transfer', 'e6760000-0000-4000-8000-000000000001', NULL),
  -- Wallet B income, one in 2094 and one in 2095. These were NULL-year rows
  -- until Issue #66 made transactions.fiscal_year_id NOT NULL.
  ('e6750000-0000-4000-8000-000000000011', '2094-12-01', 50, 'e6720000-0000-4000-8000-000000000003', 2094, 'approved', 'e6740000-0000-4000-8000-000000000002', 'income', NULL, NULL),
  ('e6750000-0000-4000-8000-000000000012', '2095-12-01', 70, 'e6720000-0000-4000-8000-000000000003', 2095, 'approved', 'e6740000-0000-4000-8000-000000000002', 'income', NULL, NULL),
  -- Wallet A, 2095: later than the 2094 cut-off.
  ('e6750000-0000-4000-8000-000000000013', '2095-04-10', -600, 'e6720000-0000-4000-8000-000000000002', 2095, 'approved', 'e6740000-0000-4000-8000-000000000001', 'expense', NULL, NULL),
  -- Retired wallet keeps a balance after deactivation.
  ('e6750000-0000-4000-8000-000000000014', '2093-05-01', 3000, 'e6720000-0000-4000-8000-000000000001', 2093, 'approved', 'e6740000-0000-4000-8000-000000000003', 'income', NULL, NULL)
) AS v(id, tx_date, amount, group_id, fy, status, wallet, kind, transfer_id, deleted_at);

UPDATE public.financial_accounts SET is_active = false
WHERE id = 'e6740000-0000-4000-8000-000000000003';

CREATE TEMP TABLE wallet_expect (id uuid, fy integer, balance bigint) ON COMMIT DROP;
INSERT INTO wallet_expect VALUES
  -- A: 2093 = 100000 - 1000; 2094 adds -200 -300 +400 -5000; 2095 adds -600.
  ('e6740000-0000-4000-8000-000000000001', 2093, 99000),
  ('e6740000-0000-4000-8000-000000000001', 2094, 93900),
  ('e6740000-0000-4000-8000-000000000001', 2095, 93300),
  -- B: transfer leg 5000 in 2094, income 50 in 2094 and 70 in 2095.
  ('e6740000-0000-4000-8000-000000000002', 2093, 0),
  ('e6740000-0000-4000-8000-000000000002', 2094, 5050),
  ('e6740000-0000-4000-8000-000000000002', 2095, 5120);
GRANT SELECT ON wallet_expect TO authenticated;

-- Schema, privileges, and the SECURITY INVOKER contract.
SELECT ok(
  NOT (SELECT p.prosecdef FROM pg_catalog.pg_proc AS p
       WHERE p.oid = 'public.get_wallet_balances(integer)'::regprocedure),
  'get_wallet_balances is SECURITY INVOKER'
);
SELECT is(
  (SELECT p.proconfig FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'public.get_wallet_balances(integer)'::regprocedure),
  ARRAY['search_path=""']::text[],
  'get_wallet_balances pins an empty search_path'
);
SELECT ok(has_function_privilege('authenticated', 'public.get_wallet_balances(integer)', 'EXECUTE'),
  'authenticated can execute get_wallet_balances');
SELECT ok(NOT has_function_privilege('anon', 'public.get_wallet_balances(integer)', 'EXECUTE'),
  'anon cannot execute get_wallet_balances');

SET LOCAL ROLE authenticated;

-- 会計: past-year cut-off, cross-group sums, status and soft-delete filters.
SELECT set_config('request.jwt.claims', '{"sub":"e6710000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT is(
  (SELECT b.balance FROM public.get_wallet_balances(2093) AS b WHERE b.id = 'e6740000-0000-4000-8000-000000000001'),
  99000::bigint, '2093 balance of A excludes every later year');
SELECT is(
  (SELECT b.balance FROM public.get_wallet_balances(2094) AS b WHERE b.id = 'e6740000-0000-4000-8000-000000000001'),
  93900::bigint, '2094 balance of A sums all groups, counted statuses and the transfer leg; excludes pending, rejected, deleted and 2095');
SELECT is(
  (SELECT b.balance FROM public.get_wallet_balances(2095) AS b WHERE b.id = 'e6740000-0000-4000-8000-000000000001'),
  93300::bigint, '2095 balance of A is cumulative over every year');
SELECT is(
  (SELECT b.balance FROM public.get_wallet_balances(2093) AS b WHERE b.id = 'e6740000-0000-4000-8000-000000000002'),
  0::bigint, 'B has a zero row before its first transaction');
SELECT is(
  (SELECT b.balance FROM public.get_wallet_balances(2094) AS b WHERE b.id = 'e6740000-0000-4000-8000-000000000002'),
  5050::bigint, '2094 balance of B: transfer leg plus the 2094 income');
SELECT is(
  (SELECT b.balance FROM public.get_wallet_balances(2095) AS b WHERE b.id = 'e6740000-0000-4000-8000-000000000002'),
  5120::bigint, '2095 balance of B adds the 2095 income');
SELECT is(
  (SELECT count(*) FROM public.get_wallet_balances(2095) AS b
   JOIN wallet_expect AS e ON e.id = b.id AND e.fy = 2095 AND e.balance = b.balance),
  2::bigint, 'every expected 2095 balance matches');
SELECT is(
  (SELECT sum(b.balance)::bigint FROM public.get_wallet_balances(2094) AS b
   WHERE b.id::text LIKE 'e6740000-0000-4000-8000-%'),
  (93900 + 5050 + 3000)::bigint, 'the transfer moves money between wallets without changing the total');
SELECT is(
  (SELECT b.balance FROM public.get_wallet_balances(NULL) AS b WHERE b.id = 'e6740000-0000-4000-8000-000000000001'),
  93300::bigint, 'NULL fiscal year means no cut-off');
SELECT is(
  (SELECT b.balance FROM public.get_wallet_balances() AS b WHERE b.id = 'e6740000-0000-4000-8000-000000000002'),
  5120::bigint, 'the fiscal year argument defaults to no cut-off');
SELECT row_eq(
  $$SELECT b.name, b.is_active, b.balance FROM public.get_wallet_balances(2094) AS b
    WHERE b.id = 'e6740000-0000-4000-8000-000000000003'$$,
  ROW('pgtap wallet retired'::text, false, 3000::bigint),
  'an inactive wallet is returned with its balance');
SELECT row_eq(
  $$SELECT b.name, b.is_active, b.balance FROM public.get_wallet_balances(2094) AS b
    WHERE b.id = 'e6740000-0000-4000-8000-000000000004'$$,
  ROW('pgtap wallet empty'::text, false, 0::bigint),
  'an inactive wallet without transactions is returned with zero');
SELECT is(
  (SELECT count(*) FROM public.get_wallet_balances(2094)),
  (SELECT count(*) FROM public.financial_accounts),
  'one row per wallet');
SELECT throws_ok($$SELECT * FROM public.get_wallet_balances(1900)$$,
  'P0002', 'Fiscal year not found', 'an unknown fiscal year is rejected');

-- 部長 (read-only officer) gets the same balances.
SELECT set_config('request.jwt.claims', '{"sub":"e6710000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT is(
  (SELECT b.balance FROM public.get_wallet_balances(2094) AS b WHERE b.id = 'e6740000-0000-4000-8000-000000000001'),
  93900::bigint, '部長 reads the same cross-group balance');

-- Admin also reads deleted rows through RLS; the function still excludes them.
SELECT set_config('request.jwt.claims', '{"sub":"e6710000-0000-4000-8000-000000000006","role":"authenticated"}', true);
SELECT is(
  (SELECT count(*) FROM public.transactions WHERE id = 'e6750000-0000-4000-8000-000000000008'),
  1::bigint, 'admin can read the soft-deleted fixture row');
SELECT is(
  (SELECT b.balance FROM public.get_wallet_balances(2094) AS b WHERE b.id = 'e6740000-0000-4000-8000-000000000001'),
  93900::bigint, 'admin balance still excludes the soft-deleted row');

-- Non-viewers are rejected instead of receiving a partial sum.
SELECT set_config('request.jwt.claims', '{"sub":"e6710000-0000-4000-8000-000000000003","role":"authenticated"}', true);
SELECT ok(NOT public.can_view_club_ledger(), '班長 cannot view the club ledger');
SELECT throws_ok($$SELECT * FROM public.get_wallet_balances(2094)$$,
  '42501', 'Club ledger permission required', '班長 is rejected');
SELECT set_config('request.jwt.claims', '{"sub":"e6710000-0000-4000-8000-000000000004","role":"authenticated"}', true);
SELECT throws_ok($$SELECT * FROM public.get_wallet_balances(2094)$$,
  '42501', 'Club ledger permission required', 'a general member is rejected');
SELECT set_config('request.jwt.claims', '{"sub":"e6710000-0000-4000-8000-000000000005","role":"authenticated"}', true);
SELECT throws_ok($$SELECT * FROM public.get_wallet_balances(2094)$$,
  '42501', 'Club ledger permission required', 'a Tier 7 member is rejected');
SELECT set_config('request.jwt.claims', '{"role":"authenticated"}', true);
SELECT throws_ok($$SELECT * FROM public.get_wallet_balances(2094)$$,
  '42501', 'Club ledger permission required', 'a caller without a user id is rejected');

RESET ROLE;
SET LOCAL ROLE anon;
SELECT throws_ok($$SELECT * FROM public.get_wallet_balances(2094)$$,
  '42501', NULL, 'anon cannot call get_wallet_balances');

SELECT * FROM finish();
ROLLBACK;
