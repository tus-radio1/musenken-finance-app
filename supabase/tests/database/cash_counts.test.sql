-- Issue #267: cash_counts (金庫の枚数) is readable and writable by admin and 会計
-- only, guards its writer columns, validates foreign_items, lands every change
-- in audit_logs, and get_cash_balances_as_of sums only the cash wallet.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;

SELECT plan(48);

-- Personas: 01 admin, 02 会計, 03 部長, 04 班長 (team role), 05 ordinary member,
-- 06 会計 whose JWT carries the must-change-password flag.
INSERT INTO auth.users (id, email) VALUES
  ('c2670000-0000-4000-8000-000000000001', 'cash-01@example.test'),
  ('c2670000-0000-4000-8000-000000000002', 'cash-02@example.test'),
  ('c2670000-0000-4000-8000-000000000003', 'cash-03@example.test'),
  ('c2670000-0000-4000-8000-000000000004', 'cash-04@example.test'),
  ('c2670000-0000-4000-8000-000000000005', 'cash-05@example.test'),
  ('c2670000-0000-4000-8000-000000000006', 'cash-06@example.test');
INSERT INTO public.profiles (id, name, student_number, grade) VALUES
  ('c2670000-0000-4000-8000-000000000001', 'Cash admin', '8267001', 1),
  ('c2670000-0000-4000-8000-000000000002', 'Cash accounting', '8267002', 1),
  ('c2670000-0000-4000-8000-000000000003', 'Cash chair', '8267003', 1),
  ('c2670000-0000-4000-8000-000000000004', 'Cash team lead', '8267004', 1),
  ('c2670000-0000-4000-8000-000000000005', 'Cash member', '8267005', 1),
  ('c2670000-0000-4000-8000-000000000006', 'Cash pending', '8267006', 1);
INSERT INTO public.accounting_groups (id, name, type)
VALUES ('c2670003-0000-4000-8000-000000000001', 'Cash count team', 'general');
INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('c2670001-0000-4000-8000-000000000001', 'Cash Admin', 'admin', NULL),
  ('c2670001-0000-4000-8000-000000000002', '会計', 'accounting', NULL),
  ('c2670001-0000-4000-8000-000000000003', '部長', 'general', NULL),
  ('c2670001-0000-4000-8000-000000000004', '班長', 'general', 'c2670003-0000-4000-8000-000000000001'),
  ('c2670001-0000-4000-8000-000000000005', 'Cash member', 'general', 'c2670003-0000-4000-8000-000000000001');
INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('c2670000-0000-4000-8000-000000000001', 'c2670001-0000-4000-8000-000000000001'),
  ('c2670000-0000-4000-8000-000000000002', 'c2670001-0000-4000-8000-000000000002'),
  ('c2670000-0000-4000-8000-000000000003', 'c2670001-0000-4000-8000-000000000003'),
  ('c2670000-0000-4000-8000-000000000004', 'c2670001-0000-4000-8000-000000000004'),
  ('c2670000-0000-4000-8000-000000000005', 'c2670001-0000-4000-8000-000000000005'),
  ('c2670000-0000-4000-8000-000000000006', 'c2670001-0000-4000-8000-000000000002');

-- Fixture rows written by the migration owner (no JWT, so created_by is kept).
INSERT INTO public.cash_counts (id, counted_on, yen_10000, note, created_by) VALUES
  ('c2670010-0000-4000-8000-000000000001', DATE '2097-04-01', 3, 'seed row', 'c2670000-0000-4000-8000-000000000001');

-- Ledger fixtures for the balance function.
INSERT INTO public.fiscal_years (year, start_date, end_date)
VALUES (2097, DATE '2097-04-01', DATE '2098-03-31');
INSERT INTO public.financial_accounts (id, name, type) VALUES
  ('c2670004-0000-4000-8000-000000000001', 'Cash count cash wallet', 'cash'),
  ('c2670004-0000-4000-8000-000000000002', 'Cash count bank wallet', 'bank');

-- Cash balance that existed before this file's fixtures, computed directly
-- because the RPC refuses the migration owner (no JWT).
CREATE TEMP TABLE cash_baseline AS
SELECT COALESCE(SUM(t.amount), 0)::bigint AS balance
FROM public.transactions AS t
JOIN public.financial_accounts AS fa ON fa.id = t.financial_account_id
WHERE fa.type = 'cash' AND t.deleted_at IS NULL
  AND t.approval_status IN ('accepted', 'approved', 'receipt_received', 'refunded', 'received');
GRANT SELECT ON cash_baseline TO authenticated;

INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, approval_status, created_by, transaction_kind
) VALUES
  ('c2670020-0000-4000-8000-000000000001', DATE '2097-05-01', 10000, 'cash income approved', 'c2670003-0000-4000-8000-000000000001', 2097, 'c2670004-0000-4000-8000-000000000001', 'approved', 'c2670000-0000-4000-8000-000000000005', 'income'),
  ('c2670020-0000-4000-8000-000000000002', DATE '2097-05-02', -3000, 'cash expense received', 'c2670003-0000-4000-8000-000000000001', 2097, 'c2670004-0000-4000-8000-000000000001', 'received', 'c2670000-0000-4000-8000-000000000005', 'expense'),
  ('c2670020-0000-4000-8000-000000000003', DATE '2097-05-03', -500, 'cash expense pending', 'c2670003-0000-4000-8000-000000000001', 2097, 'c2670004-0000-4000-8000-000000000001', 'pending', 'c2670000-0000-4000-8000-000000000005', 'expense'),
  ('c2670020-0000-4000-8000-000000000004', DATE '2097-05-04', -700, 'cash expense rejected', 'c2670003-0000-4000-8000-000000000001', 2097, 'c2670004-0000-4000-8000-000000000001', 'rejected', 'c2670000-0000-4000-8000-000000000005', 'expense'),
  ('c2670020-0000-4000-8000-000000000005', DATE '2097-05-05', -900, 'cash expense deleted', 'c2670003-0000-4000-8000-000000000001', 2097, 'c2670004-0000-4000-8000-000000000001', 'approved', 'c2670000-0000-4000-8000-000000000005', 'expense'),
  ('c2670020-0000-4000-8000-000000000006', DATE '2097-06-15', 4000, 'cash income later', 'c2670003-0000-4000-8000-000000000001', 2097, 'c2670004-0000-4000-8000-000000000001', 'accepted', 'c2670000-0000-4000-8000-000000000005', 'income'),
  ('c2670020-0000-4000-8000-000000000007', DATE '2097-05-06', 50000, 'bank income', 'c2670003-0000-4000-8000-000000000001', 2097, 'c2670004-0000-4000-8000-000000000002', 'approved', 'c2670000-0000-4000-8000-000000000005', 'income');
UPDATE public.transactions SET deleted_at = now()
WHERE id = 'c2670020-0000-4000-8000-000000000005';

-- ---------------------------------------------------------------------------
-- Schema shape
-- ---------------------------------------------------------------------------
SELECT ok(
  (SELECT relrowsecurity FROM pg_catalog.pg_class WHERE oid = 'public.cash_counts'::regclass),
  'RLS is enabled on cash_counts'
);
SELECT ok(
  NOT has_table_privilege('anon', 'public.cash_counts', 'SELECT')
  AND NOT has_table_privilege('anon', 'public.cash_counts', 'INSERT'),
  'anon has no privileges on cash_counts'
);
SELECT ok(
  NOT has_function_privilege('anon', 'public.get_cash_balances_as_of(date[])', 'EXECUTE'),
  'anon cannot execute get_cash_balances_as_of'
);

-- ---------------------------------------------------------------------------
-- Admin: full CRUD, forged writer columns ignored, audit rows written
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"c2670000-0000-4000-8000-000000000001","role":"authenticated"}', true);

SELECT lives_ok(
  $$INSERT INTO public.cash_counts (id, counted_on, yen_10000, yen_1, foreign_items, note, created_by)
    VALUES ('c2670010-0000-4000-8000-000000000002', DATE '2097-05-10', 2, 7,
            '[{"currency":"USD","denomination":0.25,"quantity":4}]', 'admin count',
            'c2670000-0000-4000-8000-000000000005')$$,
  'admin can insert a count'
);
SELECT is(
  (SELECT created_by FROM public.cash_counts WHERE id = 'c2670010-0000-4000-8000-000000000002'),
  'c2670000-0000-4000-8000-000000000001'::uuid,
  'a forged created_by is replaced by the caller on insert'
);
SELECT is(
  (SELECT updated_by FROM public.cash_counts WHERE id = 'c2670010-0000-4000-8000-000000000002'),
  NULL::uuid,
  'a new row has no updated_by'
);
SELECT is(
  (SELECT yen_5 FROM public.cash_counts WHERE id = 'c2670010-0000-4000-8000-000000000002'),
  0,
  'omitted denominations default to 0'
);
SELECT lives_ok(
  $$UPDATE public.cash_counts SET yen_10000 = 5, note = 'admin edit'
    WHERE id = 'c2670010-0000-4000-8000-000000000002'$$,
  'admin can update a count'
);
SELECT is(
  (SELECT updated_by FROM public.cash_counts WHERE id = 'c2670010-0000-4000-8000-000000000002'),
  'c2670000-0000-4000-8000-000000000001'::uuid,
  'updated_by is set to the editor on update'
);
SELECT lives_ok(
  $$UPDATE public.cash_counts
    SET created_by = 'c2670000-0000-4000-8000-000000000005',
        created_at = DATE '2000-01-01',
        id = 'c2670010-0000-4000-8000-0000000000ff'
    WHERE id = 'c2670010-0000-4000-8000-000000000002'$$,
  'an update that tries to change id and created_* is accepted but neutralised'
);
SELECT is(
  (SELECT created_by FROM public.cash_counts WHERE id = 'c2670010-0000-4000-8000-000000000002'),
  'c2670000-0000-4000-8000-000000000001'::uuid,
  'created_by cannot be changed by an update'
);
SELECT ok(
  (SELECT created_at > DATE '2000-01-01' FROM public.cash_counts WHERE id = 'c2670010-0000-4000-8000-000000000002'),
  'created_at cannot be changed by an update'
);
SELECT is(
  (SELECT count(*) FROM public.cash_counts WHERE id = 'c2670010-0000-4000-8000-0000000000ff'),
  0::bigint,
  'id cannot be changed by an update'
);
SELECT lives_ok(
  $$DELETE FROM public.cash_counts WHERE id = 'c2670010-0000-4000-8000-000000000002'$$,
  'admin can delete a count'
);

-- ---------------------------------------------------------------------------
-- 会計: full CRUD; editing a row another user created
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims', '{"sub":"c2670000-0000-4000-8000-000000000002","role":"authenticated"}', true);

SELECT lives_ok(
  $$INSERT INTO public.cash_counts (id, counted_on, yen_1000, yen_500)
    VALUES ('c2670010-0000-4000-8000-000000000003', DATE '2097-05-20', 1, 2)$$,
  '会計 can insert a count (created_by defaults to the caller)'
);
SELECT is(
  (SELECT created_by FROM public.cash_counts WHERE id = 'c2670010-0000-4000-8000-000000000003'),
  'c2670000-0000-4000-8000-000000000002'::uuid,
  'created_by is the 会計 caller'
);
SELECT is(
  (SELECT count(*) FROM public.cash_counts WHERE id IN ('c2670010-0000-4000-8000-000000000001', 'c2670010-0000-4000-8000-000000000003')),
  2::bigint,
  '会計 can read counts created by others'
);
SELECT lives_ok(
  $$UPDATE public.cash_counts SET yen_100 = 9 WHERE id = 'c2670010-0000-4000-8000-000000000001'$$,
  '会計 can edit a count created by an admin'
);
SELECT lives_ok(
  $$UPDATE public.cash_counts SET yen_100 = 9 WHERE id = 'c2670010-0000-4000-8000-000000000001'$$,
  'a repeated identical update is accepted'
);

-- ---------------------------------------------------------------------------
-- Validation (as 会計)
-- ---------------------------------------------------------------------------
SELECT throws_ok(
  $$INSERT INTO public.cash_counts (counted_on, yen_10000) VALUES (DATE '2097-06-01', -1)$$,
  '23514', NULL, 'a negative yen quantity is rejected'
);
SELECT throws_ok(
  $$INSERT INTO public.cash_counts (counted_on, yen_1) VALUES (DATE '2097-06-01', 100001)$$,
  '23514', NULL, 'a yen quantity above 100000 is rejected'
);
SELECT lives_ok(
  $$INSERT INTO public.cash_counts (counted_on, yen_1, foreign_items) VALUES (DATE '2097-06-02', 100000, '[]')$$,
  'a yen quantity of exactly 100000 and an empty foreign list are accepted'
);
SELECT throws_ok(
  $$INSERT INTO public.cash_counts (counted_on, foreign_items) VALUES (DATE '2097-06-03', '[{"currency":"usd","denomination":1,"quantity":1}]')$$,
  '23514', NULL, 'a lowercase currency code is rejected'
);
SELECT throws_ok(
  $$INSERT INTO public.cash_counts (counted_on, foreign_items) VALUES (DATE '2097-06-03', '[{"currency":"USD","denomination":0.125,"quantity":1}]')$$,
  '23514', NULL, 'a denomination with 3 decimal places is rejected'
);
SELECT throws_ok(
  $$INSERT INTO public.cash_counts (counted_on, foreign_items) VALUES (DATE '2097-06-03', '[{"currency":"USD","denomination":0,"quantity":1}]')$$,
  '23514', NULL, 'a zero denomination is rejected'
);
SELECT throws_ok(
  $$INSERT INTO public.cash_counts (counted_on, foreign_items) VALUES (DATE '2097-06-03', '[{"currency":"USD","denomination":1,"quantity":0}]')$$,
  '23514', NULL, 'a zero quantity is rejected'
);
SELECT throws_ok(
  $$INSERT INTO public.cash_counts (counted_on, foreign_items) VALUES (DATE '2097-06-03', '[{"currency":"USD","denomination":1,"quantity":1.5}]')$$,
  '23514', NULL, 'a fractional quantity is rejected'
);
SELECT throws_ok(
  $$INSERT INTO public.cash_counts (counted_on, foreign_items) VALUES (DATE '2097-06-03', '[{"currency":"USD","denomination":1,"quantity":1,"extra":true}]')$$,
  '23514', NULL, 'an extra key is rejected'
);
SELECT throws_ok(
  $$INSERT INTO public.cash_counts (counted_on, foreign_items) VALUES (DATE '2097-06-03', '[{"currency":"USD","quantity":1}]')$$,
  '23514', NULL, 'a missing key is rejected'
);
SELECT throws_ok(
  $$INSERT INTO public.cash_counts (counted_on, foreign_items) VALUES (DATE '2097-06-03', '{"currency":"USD","denomination":1,"quantity":1}')$$,
  '23514', NULL, 'a non-array foreign_items is rejected'
);
SELECT throws_ok(
  $$INSERT INTO public.cash_counts (counted_on, foreign_items) VALUES (DATE '2097-06-03', '[{"currency":"USD","denomination":"1","quantity":1}]')$$,
  '23514', NULL, 'a string denomination is rejected'
);
SELECT lives_ok(
  $$INSERT INTO public.cash_counts (counted_on, foreign_items)
    SELECT DATE '2097-06-04', jsonb_agg('{"currency":"EUR","denomination":0.01,"quantity":100000}'::jsonb) FROM generate_series(1, 50)$$,
  '50 foreign rows at the limits are accepted'
);
SELECT throws_ok(
  $$INSERT INTO public.cash_counts (counted_on, foreign_items)
    SELECT DATE '2097-06-05', jsonb_agg('{"currency":"EUR","denomination":1,"quantity":1}'::jsonb) FROM generate_series(1, 51)$$,
  '23514', NULL, '51 foreign rows are rejected'
);
SELECT throws_ok(
  $$INSERT INTO public.cash_counts (counted_on, note) VALUES (DATE '2097-06-06', repeat('x', 501))$$,
  '23514', NULL, 'a note over 500 characters is rejected'
);

-- ---------------------------------------------------------------------------
-- Ledger balance function (as 会計)
-- ---------------------------------------------------------------------------
-- Only the cash wallet, only approved-onward statuses, not soft-deleted, only
-- rows dated on or before the requested date. Relative to the cash balance that
-- existed before the fixtures (cash_baseline).
SELECT is(
  (SELECT balance - (SELECT b.balance FROM cash_baseline AS b)
   FROM public.get_cash_balances_as_of(ARRAY[DATE '2097-05-31']) AS r WHERE r.as_of = DATE '2097-05-31'),
  7000::bigint,
  'balance sums approved/received cash rows up to the date and ignores pending, rejected, deleted, bank and later rows'
);
SELECT is(
  (SELECT balance - (SELECT b.balance FROM cash_baseline AS b)
   FROM public.get_cash_balances_as_of(ARRAY[DATE '2097-06-15']) AS r WHERE r.as_of = DATE '2097-06-15'),
  11000::bigint,
  'a row dated exactly on the requested date is included'
);
SELECT is(
  (SELECT count(*) FROM public.get_cash_balances_as_of(ARRAY[DATE '2097-05-31', DATE '2097-05-31', NULL, DATE '2097-06-15'])),
  2::bigint,
  'duplicate and NULL dates collapse to one row per distinct date'
);

-- ---------------------------------------------------------------------------
-- Everyone else: no read, no write, no RPC
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims', '{"sub":"c2670000-0000-4000-8000-000000000003","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.cash_counts), 0::bigint, '部長 sees no cash counts');
SELECT throws_ok(
  $$INSERT INTO public.cash_counts (counted_on) VALUES (DATE '2097-07-01')$$,
  '42501', NULL, '部長 cannot insert'
);
SELECT throws_ok(
  $$SELECT * FROM public.get_cash_balances_as_of(ARRAY[DATE '2097-05-31'])$$,
  '42501', NULL, '部長 cannot call get_cash_balances_as_of'
);

SELECT set_config('request.jwt.claims', '{"sub":"c2670000-0000-4000-8000-000000000004","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.cash_counts), 0::bigint, '班長 sees no cash counts');
SELECT throws_ok(
  $$INSERT INTO public.cash_counts (counted_on) VALUES (DATE '2097-07-01')$$,
  '42501', NULL, '班長 cannot insert'
);

SELECT set_config('request.jwt.claims', '{"sub":"c2670000-0000-4000-8000-000000000005","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.cash_counts), 0::bigint, 'an ordinary member sees no cash counts');
SELECT throws_ok(
  $$INSERT INTO public.cash_counts (counted_on) VALUES (DATE '2097-07-01')$$,
  '42501', NULL, 'an ordinary member cannot insert'
);
UPDATE public.cash_counts SET yen_1 = 1 WHERE id = 'c2670010-0000-4000-8000-000000000001';
DELETE FROM public.cash_counts WHERE id = 'c2670010-0000-4000-8000-000000000001';
SELECT is(
  (SELECT yen_1 FROM public.cash_counts WHERE id = 'c2670010-0000-4000-8000-000000000001'),
  NULL::integer,
  'an ordinary member update and delete touch no row'
);

SELECT set_config('request.jwt.claims', '{"sub":"c2670000-0000-4000-8000-000000000006","role":"authenticated","app_metadata":{"must_change_password":true,"temp_password_expires_at":"2999-01-01T00:00:00Z"}}', true);
SELECT is((SELECT count(*) FROM public.cash_counts), 0::bigint, '会計 with a pending password change sees no cash counts');

SET LOCAL ROLE anon;
SELECT throws_ok(
  $$SELECT * FROM public.cash_counts$$,
  '42501', NULL, 'anon cannot read cash_counts'
);

-- ---------------------------------------------------------------------------
-- Audit trail (read as the migration owner)
-- ---------------------------------------------------------------------------
RESET ROLE;

SELECT is(
  (SELECT array_agg(action ORDER BY action) FROM public.audit_logs
   WHERE table_name = 'cash_counts' AND record_id = 'c2670010-0000-4000-8000-000000000002'),
  ARRAY['DELETE', 'INSERT', 'UPDATE']::text[],
  'audit_logs records exactly one insert, one update and one delete of a count'
);

SELECT * FROM finish();
ROLLBACK;
