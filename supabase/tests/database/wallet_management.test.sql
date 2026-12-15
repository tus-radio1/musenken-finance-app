-- Issue #81: wallet (財布) management. Admin-only writes to financial_accounts,
-- appended display order, immutable columns, deactivation guards (last active
-- cash wallet, nonzero balance), no delete, name CHECK, audit trail, and the
-- trusted-path escape hatch.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;

SELECT plan(62);

-- Personas: 01 admin, 02 会計, 03 ordinary member.
INSERT INTO auth.users (id, email) VALUES
  ('81810000-0000-4000-8000-000000000001', 'wallet-01@example.test'),
  ('81810000-0000-4000-8000-000000000002', 'wallet-02@example.test'),
  ('81810000-0000-4000-8000-000000000003', 'wallet-03@example.test');
INSERT INTO public.profiles (id, name, student_number, grade) VALUES
  ('81810000-0000-4000-8000-000000000001', 'Wallet admin', '8181001', 1),
  ('81810000-0000-4000-8000-000000000002', 'Wallet accounting', '8181002', 1),
  ('81810000-0000-4000-8000-000000000003', 'Wallet member', '8181003', 1);
INSERT INTO public.accounting_groups (id, name, type)
VALUES ('81810003-0000-4000-8000-000000000001', 'Wallet team', 'general');
INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('81810001-0000-4000-8000-000000000001', 'Wallet Admin', 'admin', NULL),
  ('81810001-0000-4000-8000-000000000002', '会計', 'accounting', NULL),
  ('81810001-0000-4000-8000-000000000003', 'Wallet member', 'general', '81810003-0000-4000-8000-000000000001');
INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('81810000-0000-4000-8000-000000000001', '81810001-0000-4000-8000-000000000001'),
  ('81810000-0000-4000-8000-000000000002', '81810001-0000-4000-8000-000000000002'),
  ('81810000-0000-4000-8000-000000000003', '81810001-0000-4000-8000-000000000003');

-- Fixtures written by the migration owner (the guard trusts this path). The
-- seeded wallets are retired so this file controls which cash wallets are active.
UPDATE public.financial_accounts SET is_active = false WHERE type = 'cash';
INSERT INTO public.financial_accounts (id, name, type, display_order) VALUES
  ('81810004-0000-4000-8000-000000000001', 'W81 cash A', 'cash', 1001),
  ('81810004-0000-4000-8000-000000000002', 'W81 cash B', 'cash', 1002),
  ('81810004-0000-4000-8000-000000000003', 'W81 cash C', 'cash', 1003),
  ('81810004-0000-4000-8000-000000000004', 'W81 bank zero', 'bank', 1004),
  ('81810004-0000-4000-8000-000000000005', 'W81 bank balance', 'bank', 1005),
  ('81810004-0000-4000-8000-000000000006', 'W81 bank statuses', 'bank', 1006);

INSERT INTO public.fiscal_years (year, start_date, end_date)
VALUES (2081, DATE '2081-04-01', DATE '2082-03-31');
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, approval_status, created_by, transaction_kind
) VALUES
  -- cash C and bank balance carry a real balance
  ('81810020-0000-4000-8000-000000000001', DATE '2081-05-01', 300, 'cash C income', '81810003-0000-4000-8000-000000000001', 2081, '81810004-0000-4000-8000-000000000003', 'received', '81810000-0000-4000-8000-000000000003', 'income'),
  ('81810020-0000-4000-8000-000000000002', DATE '2081-05-02', 5000, 'bank income', '81810003-0000-4000-8000-000000000001', 2081, '81810004-0000-4000-8000-000000000005', 'approved', '81810000-0000-4000-8000-000000000003', 'income'),
  -- bank statuses: pending, rejected and soft-deleted rows do not count
  ('81810020-0000-4000-8000-000000000003', DATE '2081-05-03', -700, 'pending', '81810003-0000-4000-8000-000000000001', 2081, '81810004-0000-4000-8000-000000000006', 'pending', '81810000-0000-4000-8000-000000000003', 'expense'),
  ('81810020-0000-4000-8000-000000000004', DATE '2081-05-04', -800, 'rejected', '81810003-0000-4000-8000-000000000001', 2081, '81810004-0000-4000-8000-000000000006', 'rejected', '81810000-0000-4000-8000-000000000003', 'expense'),
  ('81810020-0000-4000-8000-000000000005', DATE '2081-05-05', -900, 'deleted', '81810003-0000-4000-8000-000000000001', 2081, '81810004-0000-4000-8000-000000000006', 'approved', '81810000-0000-4000-8000-000000000003', 'expense');
UPDATE public.transactions SET deleted_at = now()
WHERE id = '81810020-0000-4000-8000-000000000005';

-- ---------------------------------------------------------------------------
-- Schema shape
-- ---------------------------------------------------------------------------
SELECT ok(
  EXISTS (
    SELECT 1 FROM pg_catalog.pg_trigger
    WHERE tgrelid = 'public.financial_accounts'::regclass
      AND tgname = 'guard_financial_accounts_write' AND NOT tgisinternal
  ),
  'the write guard trigger is attached to financial_accounts'
);
SELECT ok(
  NOT has_function_privilege('anon', 'private.financial_account_balance(uuid)', 'EXECUTE')
  AND has_function_privilege('authenticated', 'private.financial_account_balance(uuid)', 'EXECUTE')
  AND NOT has_function_privilege('authenticated', 'private.guard_financial_accounts_write()', 'EXECUTE'),
  'the balance helper is callable by authenticated only and the trigger function by nobody'
);

-- ---------------------------------------------------------------------------
-- Admin: insert is appended, forged columns are ignored
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"81810000-0000-4000-8000-000000000001","role":"authenticated"}', true);

SELECT lives_ok(
  $$INSERT INTO public.financial_accounts (id, name, type, display_order, is_active, created_at, updated_at)
    VALUES ('81810004-0000-4000-8000-000000000011', 'W81 new other', 'other', 1, false, DATE '2000-01-01', DATE '2000-01-01')$$,
  'admin can insert a wallet'
);
SELECT is(
  (SELECT display_order FROM public.financial_accounts WHERE id = '81810004-0000-4000-8000-000000000011'),
  1016,
  'the first new wallet follows the fixture with display order 1006'
);
SELECT is(
  (SELECT is_active FROM public.financial_accounts WHERE id = '81810004-0000-4000-8000-000000000011'),
  true,
  'a wallet inserted as inactive starts active'
);
SELECT ok(
  (SELECT created_at > DATE '2000-01-01' AND updated_at > DATE '2000-01-01'
   FROM public.financial_accounts WHERE id = '81810004-0000-4000-8000-000000000011'),
  'created_at and updated_at cannot be forged on insert'
);
SELECT lives_ok(
  $$INSERT INTO public.financial_accounts (id, name, type)
    VALUES ('81810004-0000-4000-8000-000000000012', 'W81 new bank', 'bank')$$,
  'admin can insert a second wallet'
);
SELECT is(
  (SELECT display_order FROM public.financial_accounts WHERE id = '81810004-0000-4000-8000-000000000012'),
  1026,
  'the second new wallet is appended after the first'
);
SELECT lives_ok(
  $$INSERT INTO public.financial_accounts (id, name, type)
    VALUES ('81810004-0000-4000-8000-000000000013', 'W81 batch 1', 'other'),
           ('81810004-0000-4000-8000-000000000014', 'W81 batch 2', 'other')$$,
  'admin can insert several wallets in one statement'
);
SELECT is(
  (SELECT array_agg(display_order ORDER BY display_order) FROM public.financial_accounts
   WHERE id IN ('81810004-0000-4000-8000-000000000013', '81810004-0000-4000-8000-000000000014')),
  ARRAY[1036, 1046],
  'rows of one multi-row insert get consecutive appended orders'
);

-- The default cash wallet (lowest display order among active cash wallets) is
-- not changed by adding a cash wallet.
SELECT lives_ok(
  $$INSERT INTO public.financial_accounts (id, name, type)
    VALUES ('81810004-0000-4000-8000-000000000015', 'W81 new cash', 'cash')$$,
  'admin can add another cash wallet'
);
SELECT is(
  (SELECT id FROM public.financial_accounts WHERE type = 'cash' AND is_active ORDER BY display_order, id LIMIT 1),
  '81810004-0000-4000-8000-000000000001'::uuid,
  'adding a cash wallet does not change the default cash wallet'
);

-- ---------------------------------------------------------------------------
-- Admin: name constraint
-- ---------------------------------------------------------------------------
SELECT throws_ok(
  $$INSERT INTO public.financial_accounts (name, type) VALUES (' padded', 'other')$$,
  '23514', NULL, 'a name with a leading space is rejected'
);
SELECT throws_ok(
  $$INSERT INTO public.financial_accounts (name, type) VALUES ('padded ', 'other')$$,
  '23514', NULL, 'a name with a trailing space is rejected'
);
SELECT throws_ok(
  $$INSERT INTO public.financial_accounts (name, type) VALUES ('', 'other')$$,
  '23514', NULL, 'an empty name is rejected'
);
SELECT throws_ok(
  $$INSERT INTO public.financial_accounts (name, type) VALUES (repeat('x', 51), 'other')$$,
  '23514', NULL, 'a 51-character name is rejected'
);
SELECT lives_ok(
  $$INSERT INTO public.financial_accounts (id, name, type) VALUES ('81810004-0000-4000-8000-000000000016', repeat('x', 50), 'other')$$,
  'a 50-character name is accepted'
);
SELECT throws_ok(
  $$INSERT INTO public.financial_accounts (name, type) VALUES ('W81 new bank', 'bank')$$,
  '23505', NULL, 'a duplicate name is rejected'
);
SELECT throws_ok(
  $$INSERT INTO public.financial_accounts (name, type) VALUES ('W81 odd type', 'crypto')$$,
  '23514', NULL, 'an unknown type is rejected'
);
SELECT throws_ok(
  $$UPDATE public.financial_accounts SET name = 'W81 padded ' WHERE id = '81810004-0000-4000-8000-000000000012'$$,
  '23514', NULL, 'a rename to a padded name is rejected'
);

-- ---------------------------------------------------------------------------
-- Admin: rename and immutable columns
-- ---------------------------------------------------------------------------
SELECT lives_ok(
  $$UPDATE public.financial_accounts SET name = 'W81 renamed bank', updated_at = DATE '2000-01-01'
    WHERE id = '81810004-0000-4000-8000-000000000012'$$,
  'admin can rename a wallet'
);
SELECT is(
  (SELECT name FROM public.financial_accounts WHERE id = '81810004-0000-4000-8000-000000000012'),
  'W81 renamed bank',
  'the new name is stored'
);
SELECT ok(
  (SELECT updated_at > DATE '2000-01-01' FROM public.financial_accounts WHERE id = '81810004-0000-4000-8000-000000000012'),
  'updated_at is maintained by the database, not the caller'
);
SELECT throws_ok(
  $$UPDATE public.financial_accounts SET type = 'cash' WHERE id = '81810004-0000-4000-8000-000000000012'$$,
  '23514', 'financial_accounts: immutable column', 'the type cannot be changed'
);
SELECT throws_ok(
  $$UPDATE public.financial_accounts SET display_order = 5 WHERE id = '81810004-0000-4000-8000-000000000012'$$,
  '23514', 'financial_accounts: immutable column', 'the display order cannot be changed'
);
SELECT throws_ok(
  $$UPDATE public.financial_accounts SET id = '81810004-0000-4000-8000-0000000000ff' WHERE id = '81810004-0000-4000-8000-000000000012'$$,
  '23514', 'financial_accounts: immutable column', 'the id cannot be changed'
);
SELECT throws_ok(
  $$UPDATE public.financial_accounts SET created_at = DATE '2000-01-01' WHERE id = '81810004-0000-4000-8000-000000000012'$$,
  '23514', 'financial_accounts: immutable column', 'created_at cannot be changed'
);
SELECT lives_ok(
  $$UPDATE public.financial_accounts SET type = type, display_order = display_order WHERE id = '81810004-0000-4000-8000-000000000012'$$,
  'an update that restates the immutable columns is accepted'
);

-- ---------------------------------------------------------------------------
-- Admin: deactivate and reactivate (non-cash wallets)
-- ---------------------------------------------------------------------------
SELECT lives_ok(
  $$UPDATE public.financial_accounts SET is_active = false WHERE id = '81810004-0000-4000-8000-000000000004'$$,
  'a wallet with no transactions can be deactivated'
);
SELECT is(
  (SELECT is_active FROM public.financial_accounts WHERE id = '81810004-0000-4000-8000-000000000004'),
  false,
  'the wallet is now inactive'
);
SELECT lives_ok(
  $$UPDATE public.financial_accounts SET is_active = true WHERE id = '81810004-0000-4000-8000-000000000004'$$,
  'an inactive wallet can be reactivated'
);
SELECT throws_ok(
  $$UPDATE public.financial_accounts SET is_active = false WHERE id = '81810004-0000-4000-8000-000000000005'$$,
  '23514', 'financial_accounts: nonzero balance', 'a wallet with a nonzero balance cannot be deactivated'
);
SELECT lives_ok(
  $$UPDATE public.financial_accounts SET is_active = false WHERE id = '81810004-0000-4000-8000-000000000006'$$,
  'only pending, rejected and deleted rows do not block deactivation'
);

-- ---------------------------------------------------------------------------
-- Admin: cash wallets (A, B zero balance; C balance 300; new cash zero)
-- ---------------------------------------------------------------------------
SELECT lives_ok(
  $$UPDATE public.financial_accounts SET is_active = false WHERE id = '81810004-0000-4000-8000-000000000015'$$,
  'a cash wallet can be deactivated while other cash wallets are active'
);
SELECT lives_ok(
  $$UPDATE public.financial_accounts SET is_active = false WHERE id = '81810004-0000-4000-8000-000000000001'$$,
  'the default cash wallet can be deactivated when another cash wallet is active'
);
SELECT lives_ok(
  $$UPDATE public.financial_accounts SET is_active = false WHERE id = '81810004-0000-4000-8000-000000000002'$$,
  'a second cash wallet can be deactivated while cash C is still active'
);
SELECT throws_ok(
  $$UPDATE public.financial_accounts SET is_active = false WHERE id = '81810004-0000-4000-8000-000000000003'$$,
  '23514', 'financial_accounts: last active cash wallet', 'the last active cash wallet cannot be deactivated'
);
SELECT is(
  (SELECT count(*) FROM public.financial_accounts WHERE type = 'cash' AND is_active),
  1::bigint,
  'one active cash wallet remains after the refusals'
);
SELECT lives_ok(
  $$UPDATE public.financial_accounts SET is_active = true WHERE id = '81810004-0000-4000-8000-000000000001'$$,
  'a cash wallet can be reactivated'
);
SELECT throws_ok(
  $$UPDATE public.financial_accounts SET is_active = false WHERE id = '81810004-0000-4000-8000-000000000003'$$,
  '23514', 'financial_accounts: nonzero balance', 'a cash wallet with a balance cannot be deactivated even when another cash wallet is active'
);
SELECT lives_ok(
  $$UPDATE public.financial_accounts SET name = 'W81 cash C renamed' WHERE id = '81810004-0000-4000-8000-000000000003'$$,
  'renaming a wallet with a balance is allowed'
);

-- ---------------------------------------------------------------------------
-- Admin: no physical delete
-- ---------------------------------------------------------------------------
SELECT throws_ok(
  $$DELETE FROM public.financial_accounts WHERE id = '81810004-0000-4000-8000-000000000014'$$,
  '23514', 'financial_accounts: delete not allowed', 'a wallet cannot be deleted through the API'
);
SELECT is(
  (SELECT count(*) FROM public.financial_accounts WHERE id = '81810004-0000-4000-8000-000000000014'),
  1::bigint,
  'the wallet is still there'
);

-- ---------------------------------------------------------------------------
-- 会計 and ordinary members: no write
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims', '{"sub":"81810000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT throws_ok(
  $$INSERT INTO public.financial_accounts (name, type) VALUES ('W81 by accounting', 'other')$$,
  '42501', NULL, '会計 cannot insert a wallet'
);
WITH changed AS (
  UPDATE public.financial_accounts SET name = 'W81 hijacked' WHERE id = '81810004-0000-4000-8000-000000000001' RETURNING 1
) SELECT is((SELECT count(*) FROM changed), 0::bigint, '会計 cannot rename a wallet');
WITH changed AS (
  UPDATE public.financial_accounts SET is_active = false WHERE id = '81810004-0000-4000-8000-000000000001' RETURNING 1
) SELECT is((SELECT count(*) FROM changed), 0::bigint, '会計 cannot deactivate a wallet');
WITH removed AS (
  DELETE FROM public.financial_accounts WHERE id = '81810004-0000-4000-8000-000000000014' RETURNING 1
) SELECT is((SELECT count(*) FROM removed), 0::bigint, '会計 cannot delete a wallet');
SELECT ok(
  (SELECT count(*) FROM public.financial_accounts WHERE id = '81810004-0000-4000-8000-000000000001') = 1,
  '会計 can still read wallets'
);
SELECT throws_ok(
  $$SELECT private.financial_account_balance('81810004-0000-4000-8000-000000000003')$$,
  '42501', NULL, '会計 cannot read a balance through the helper'
);

SELECT set_config('request.jwt.claims', '{"sub":"81810000-0000-4000-8000-000000000003","role":"authenticated"}', true);
SELECT throws_ok(
  $$INSERT INTO public.financial_accounts (name, type) VALUES ('W81 by member', 'other')$$,
  '42501', NULL, 'an ordinary member cannot insert a wallet'
);
WITH changed AS (
  UPDATE public.financial_accounts SET name = 'W81 hijacked' WHERE id = '81810004-0000-4000-8000-000000000001' RETURNING 1
) SELECT is((SELECT count(*) FROM changed), 0::bigint, 'an ordinary member cannot rename a wallet');
WITH removed AS (
  DELETE FROM public.financial_accounts WHERE id = '81810004-0000-4000-8000-000000000014' RETURNING 1
) SELECT is((SELECT count(*) FROM removed), 0::bigint, 'an ordinary member cannot delete a wallet');

SET LOCAL ROLE anon;
SELECT throws_ok(
  $$INSERT INTO public.financial_accounts (name, type) VALUES ('W81 by anon', 'other')$$,
  '42501', NULL, 'anon cannot insert a wallet'
);

-- ---------------------------------------------------------------------------
-- Trusted path (migration owner): the guard does not apply
-- ---------------------------------------------------------------------------
RESET ROLE;
SELECT lives_ok(
  $$UPDATE public.financial_accounts SET display_order = 7, type = 'other' WHERE id = '81810004-0000-4000-8000-000000000016'$$,
  'the migration owner can change type and display order'
);
SELECT lives_ok(
  $$DELETE FROM public.financial_accounts WHERE id = '81810004-0000-4000-8000-000000000016'$$,
  'the migration owner can delete a wallet'
);
SELECT lives_ok(
  $$INSERT INTO public.financial_accounts (id, name, type, display_order) VALUES ('81810004-0000-4000-8000-000000000017', 'W81 owner wallet', 'other', 3)$$,
  'the migration owner keeps a supplied display order'
);
SELECT is(
  (SELECT display_order FROM public.financial_accounts WHERE id = '81810004-0000-4000-8000-000000000017'),
  3,
  'the supplied display order is stored for a trusted insert'
);

-- ---------------------------------------------------------------------------
-- Audit trail
-- ---------------------------------------------------------------------------
SELECT is(
  (SELECT array_agg(action ORDER BY changed_at, id) FROM public.audit_logs
   WHERE table_name = 'financial_accounts' AND record_id = '81810004-0000-4000-8000-000000000004'
     AND changed_by IS NOT NULL),
  ARRAY['UPDATE', 'UPDATE']::text[],
  'deactivating and reactivating a wallet are two audit rows by the admin'
);
SELECT is(
  (SELECT count(*) FROM public.audit_logs
   WHERE table_name = 'financial_accounts' AND record_id = '81810004-0000-4000-8000-000000000012'
     AND changed_by = '81810000-0000-4000-8000-000000000001'),
  2::bigint,
  'an insert and a rename of a wallet are audited with the admin as actor (restating columns writes none)'
);
SELECT ok(
  EXISTS (
    SELECT 1 FROM public.audit_logs
    WHERE table_name = 'financial_accounts' AND record_id = '81810004-0000-4000-8000-000000000004'
      AND old_data ->> 'is_active' = 'true' AND new_data ->> 'is_active' = 'false'
      AND changed_by = '81810000-0000-4000-8000-000000000001'
  ),
  'the deactivation audit row records the old and new is_active'
);
SELECT ok(
  EXISTS (
    SELECT 1 FROM public.audit_logs
    WHERE table_name = 'financial_accounts' AND record_id = '81810004-0000-4000-8000-000000000012'
      AND old_data ->> 'name' = 'W81 new bank' AND new_data ->> 'name' = 'W81 renamed bank'
  ),
  'the rename audit row records the old and new name'
);
SELECT is(
  (SELECT count(*) FROM public.audit_logs
   WHERE table_name = 'financial_accounts' AND record_id = '81810004-0000-4000-8000-000000000003'
     AND action = 'UPDATE' AND new_data ->> 'is_active' = 'false'),
  0::bigint,
  'refused deactivations write no audit row'
);

SELECT * FROM finish();
ROLLBACK;
