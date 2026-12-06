-- Issue #94: wallet choice is independent from wallet-master permissions.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT plan(34);

INSERT INTO auth.users (id, email) VALUES
  ('f9400000-0000-4000-8000-000000000001', 'issue94-member@example.test'),
  ('f9400000-0000-4000-8000-000000000002', 'issue94-accounting@example.test'),
  ('f9400000-0000-4000-8000-000000000003', 'issue94-admin@example.test'),
  ('f9400000-0000-4000-8000-000000000004', 'issue94-chair@example.test'),
  ('f9400000-0000-4000-8000-000000000005', 'issue94-leader@example.test'),
  ('f9400000-0000-4000-8000-000000000006', 'issue94-tier7@example.test');
INSERT INTO public.profiles (id, name, student_number, grade) VALUES
  ('f9400000-0000-4000-8000-000000000001', 'Issue94 member', '9940001', 1),
  ('f9400000-0000-4000-8000-000000000002', 'Issue94 accounting', '9940002', 2),
  ('f9400000-0000-4000-8000-000000000003', 'Issue94 admin', '9940003', 3),
  ('f9400000-0000-4000-8000-000000000004', 'Issue94 chair', '9940004', 4),
  ('f9400000-0000-4000-8000-000000000005', 'Issue94 leader', '9940005', 5),
  ('f9400000-0000-4000-8000-000000000006', 'Issue94 Tier 7', '9940006', 6)
ON CONFLICT (id) DO NOTHING;
INSERT INTO public.accounting_groups (id, name, type)
VALUES ('f9430000-0000-4000-8000-000000000001', 'Issue94 group', 'general')
ON CONFLICT (id) DO NOTHING;
INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('f9410000-0000-4000-8000-000000000001', 'Issue94 member', 'general', 'f9430000-0000-4000-8000-000000000001'),
  ('f9410000-0000-4000-8000-000000000002', '会計', 'accounting', NULL),
  ('f9410000-0000-4000-8000-000000000003', 'Issue94 admin', 'admin', NULL),
  ('f9410000-0000-4000-8000-000000000004', '部長', 'general', NULL),
  ('f9410000-0000-4000-8000-000000000005', 'Issue94 leader', 'leader', 'f9430000-0000-4000-8000-000000000001'),
  ('f9410000-0000-4000-8000-000000000006', '仮部員', 'general', NULL)
ON CONFLICT (id) DO NOTHING;
INSERT INTO public.user_roles (id, user_id, role_id) VALUES
  ('f9420000-0000-4000-8000-000000000001', 'f9400000-0000-4000-8000-000000000001', 'f9410000-0000-4000-8000-000000000001'),
  ('f9420000-0000-4000-8000-000000000002', 'f9400000-0000-4000-8000-000000000002', 'f9410000-0000-4000-8000-000000000002'),
  ('f9420000-0000-4000-8000-000000000003', 'f9400000-0000-4000-8000-000000000003', 'f9410000-0000-4000-8000-000000000003'),
  ('f9420000-0000-4000-8000-000000000004', 'f9400000-0000-4000-8000-000000000004', 'f9410000-0000-4000-8000-000000000004'),
  ('f9420000-0000-4000-8000-000000000005', 'f9400000-0000-4000-8000-000000000005', 'f9410000-0000-4000-8000-000000000005'),
  ('f9420000-0000-4000-8000-000000000006', 'f9400000-0000-4000-8000-000000000006', 'f9410000-0000-4000-8000-000000000006')
ON CONFLICT (id) DO NOTHING;
INSERT INTO public.fiscal_years (year, start_date, end_date, is_current) VALUES
  (2025, DATE '2025-04-01', DATE '2026-03-31', false),
  (2026, DATE '2026-04-01', DATE '2027-03-31', true)
ON CONFLICT (year) DO UPDATE SET is_current = EXCLUDED.is_current;
INSERT INTO public.financial_accounts (id, name, type, is_active, display_order) VALUES
  ('f9440000-0000-4000-8000-000000000001', 'Issue94 bank', 'bank', true, 90),
  ('f9440000-0000-4000-8000-000000000002', 'Issue94 inactive', 'other', false, 100)
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  approval_status, created_by, financial_account_id, transaction_kind
) VALUES
  ('f9450000-0000-4000-8000-000000000001', DATE '2026-05-01', -100, 'Issue94 member row',
   'f9430000-0000-4000-8000-000000000001', 2026, 'pending',
   'f9400000-0000-4000-8000-000000000001', (SELECT id FROM public.financial_accounts WHERE name = '金庫'), 'expense'),
  ('f9450000-0000-4000-8000-000000000002', DATE '2025-05-01', -200, 'Issue94 past row',
   'f9430000-0000-4000-8000-000000000001', 2025, 'pending',
   'f9400000-0000-4000-8000-000000000001', (SELECT id FROM public.financial_accounts WHERE name = '金庫'), 'expense'),
  ('f9450000-0000-4000-8000-000000000003', DATE '2026-05-02', -300, 'Issue94 approval row',
   'f9430000-0000-4000-8000-000000000001', 2026, 'pending',
   'f9400000-0000-4000-8000-000000000001', (SELECT id FROM public.financial_accounts WHERE name = '金庫'), 'expense'),
  ('f9450000-0000-4000-8000-000000000004', DATE '2026-05-03', -400, 'Issue94 audit rollback row',
   'f9430000-0000-4000-8000-000000000001', 2026, 'pending',
   'f9400000-0000-4000-8000-000000000001', (SELECT id FROM public.financial_accounts WHERE name = '金庫'), 'expense'),
  ('f9450000-0000-4000-8000-000000000005', DATE '2025-05-04', -500, 'Issue94 past to current',
   'f9430000-0000-4000-8000-000000000001', 2025, 'pending',
   'f9400000-0000-4000-8000-000000000001', (SELECT id FROM public.financial_accounts WHERE name = '金庫'), 'expense'),
  ('f9450000-0000-4000-8000-000000000006', DATE '2026-05-04', -600, 'Issue94 current to past',
   'f9430000-0000-4000-8000-000000000001', 2026, 'pending',
   'f9400000-0000-4000-8000-000000000001', (SELECT id FROM public.financial_accounts WHERE name = '金庫'), 'expense'),
  ('f9450000-0000-4000-8000-000000000007', DATE '2026-05-05', -700, 'Issue94 inactive approval',
   'f9430000-0000-4000-8000-000000000001', 2026, 'pending',
   'f9400000-0000-4000-8000-000000000001', 'f9440000-0000-4000-8000-000000000002', 'expense'),
  ('f9450000-0000-4000-8000-000000000008', DATE '2026-05-06', -800, 'Issue94 active approval',
   'f9430000-0000-4000-8000-000000000001', 2026, 'pending',
   'f9400000-0000-4000-8000-000000000001', 'f9440000-0000-4000-8000-000000000001', 'expense'),
  ('f9450000-0000-4000-8000-000000000009', DATE '2026-05-07', -900, 'Issue94 chair row',
   'f9430000-0000-4000-8000-000000000001', 2026, 'pending',
   'f9400000-0000-4000-8000-000000000004', (SELECT id FROM public.financial_accounts WHERE name = '金庫'), 'expense'),
  ('f9450000-0000-4000-8000-000000000010', DATE '2026-05-08', -1000, 'Issue94 leader row',
   'f9430000-0000-4000-8000-000000000001', 2026, 'pending',
   'f9400000-0000-4000-8000-000000000005', (SELECT id FROM public.financial_accounts WHERE name = '金庫'), 'expense'),
  ('f9450000-0000-4000-8000-000000000011', DATE '2026-05-09', -1100, 'Issue94 Tier 7 row',
   'f9430000-0000-4000-8000-000000000001', 2026, 'pending',
   'f9400000-0000-4000-8000-000000000006', (SELECT id FROM public.financial_accounts WHERE name = '金庫'), 'expense');

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9400000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT throws_ok($$INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id, approval_status,
  created_by, financial_account_id, transaction_kind
) VALUES ('f9450000-0000-4000-8000-000000000010', DATE '2026-05-04', -1, 'member bank denied',
  'f9430000-0000-4000-8000-000000000001', 2026, 'pending', auth.uid(),
  'f9440000-0000-4000-8000-000000000001', 'expense')$$,
  '42501', NULL, 'member insert bank denied');
SELECT lives_ok($$INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id, approval_status,
  created_by, financial_account_id, transaction_kind
) VALUES ('f9450000-0000-4000-8000-000000000013', DATE '2026-05-04', -1, 'member cash allowed',
  'f9430000-0000-4000-8000-000000000001', 2026, 'pending', auth.uid(),
  (SELECT id FROM public.financial_accounts WHERE name = '金庫'), 'expense')$$,
  'member insert default cash allowed');
SELECT is((SELECT financial_account_id FROM public.transactions WHERE id = 'f9450000-0000-4000-8000-000000000013'),
  (SELECT id FROM public.financial_accounts WHERE name = '金庫'), 'member insert default cash persisted');
SELECT throws_ok($$UPDATE public.transactions SET financial_account_id = 'f9440000-0000-4000-8000-000000000001' WHERE id = 'f9450000-0000-4000-8000-000000000001'$$,
  '42501', NULL, 'member update wallet denied');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'transactions' AND record_id = 'f9450000-0000-4000-8000-000000000001' AND action = 'UPDATE'),
  0::bigint, 'failed member wallet update produced no audit');
SELECT lives_ok($$UPDATE public.transactions SET description = 'member content edit' WHERE id = 'f9450000-0000-4000-8000-000000000001'$$,
  'member same-wallet content edit allowed');
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9400000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT lives_ok($$UPDATE public.transactions SET financial_account_id = 'f9440000-0000-4000-8000-000000000001' WHERE id = 'f9450000-0000-4000-8000-000000000001'$$,
  'accountant bank assignment allowed');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'transactions' AND record_id = 'f9450000-0000-4000-8000-000000000001' AND action = 'UPDATE'
  AND old_data ->> 'financial_account_id' = (SELECT id::text FROM public.financial_accounts WHERE name = '金庫')
  AND new_data ->> 'financial_account_id' = 'f9440000-0000-4000-8000-000000000001'
  AND changed_by = 'f9400000-0000-4000-8000-000000000002'), 1::bigint, 'wallet change audit records old, new and actor');
SELECT throws_ok($$UPDATE public.transactions SET financial_account_id = 'f9440000-0000-4000-8000-000000000002' WHERE id = 'f9450000-0000-4000-8000-000000000001'$$,
  '42501', NULL, 'inactive destination denied');
SELECT throws_ok($$UPDATE public.transactions SET financial_account_id = 'f9440000-0000-4000-8000-000000000001' WHERE id = 'f9450000-0000-4000-8000-000000000002'$$,
  '42501', NULL, 'past-year accountant correction denied');
SELECT throws_ok($$UPDATE public.transactions SET approval_status = 'rejected', approved_by = auth.uid(),
  approved_at = pg_catalog.now(), rejected_reason = 'issue94 test rejection',
  financial_account_id = 'f9440000-0000-4000-8000-000000000001'
  WHERE id = 'f9450000-0000-4000-8000-000000000003'$$,
  '42501', NULL, 'accountant cannot change wallet while rejecting');
SELECT throws_ok($$INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id, approval_status,
  created_by, financial_account_id, transaction_kind
) VALUES ('f9450000-0000-4000-8000-000000000012', DATE '2025-05-10', -12, 'accounting past-year bank denied',
  'f9430000-0000-4000-8000-000000000001', 2025, 'pending', auth.uid(),
  'f9440000-0000-4000-8000-000000000001', 'expense')$$,
  '42501', NULL, 'accountant past-year non-default insert denied');
SELECT throws_ok($$UPDATE public.transactions SET financial_account_id = 'f9440000-0000-4000-8000-000000000001', fiscal_year_id = 2026, date = DATE '2026-05-10'
  WHERE id = 'f9450000-0000-4000-8000-000000000005'$$,
  '42501', NULL, 'accountant past-year stored year to current wallet change denied');
SELECT throws_ok($$UPDATE public.transactions SET financial_account_id = 'f9440000-0000-4000-8000-000000000001', fiscal_year_id = 2025, date = DATE '2025-05-11'
  WHERE id = 'f9450000-0000-4000-8000-000000000006'$$,
  '42501', NULL, 'accountant current stored year to past wallet change denied');
SELECT lives_ok($$UPDATE public.transactions SET approval_status = 'approved', approved_by = auth.uid(), approved_at = pg_catalog.now(),
  financial_account_id = 'f9440000-0000-4000-8000-000000000001' WHERE id = 'f9450000-0000-4000-8000-000000000003'$$,
  'approval plus wallet is one allowed update');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'transactions' AND record_id = 'f9450000-0000-4000-8000-000000000003' AND action = 'UPDATE'
  AND new_data ->> 'approval_status' = 'approved' AND new_data ->> 'financial_account_id' = 'f9440000-0000-4000-8000-000000000001'),
  1::bigint, 'approval plus wallet produces one transaction audit');
SELECT throws_ok($$UPDATE public.transactions SET approval_status = 'approved', approved_by = auth.uid(), approved_at = pg_catalog.now()
  WHERE id = 'f9450000-0000-4000-8000-000000000007'$$,
  '42501', NULL, 'approval with unchanged inactive wallet denied');
SELECT lives_ok($$UPDATE public.transactions SET approval_status = 'rejected', approved_by = auth.uid(),
  approved_at = pg_catalog.now(), rejected_reason = 'issue94 test rejection'
  WHERE id = 'f9450000-0000-4000-8000-000000000007'$$,
  'accountant can reject with unchanged inactive wallet');
SELECT is((SELECT financial_account_id FROM public.transactions WHERE id = 'f9450000-0000-4000-8000-000000000007'),
  'f9440000-0000-4000-8000-000000000002'::uuid, 'rejection preserves unchanged inactive wallet');
SELECT lives_ok($$UPDATE public.transactions SET approval_status = 'approved', approved_by = auth.uid(), approved_at = pg_catalog.now()
  WHERE id = 'f9450000-0000-4000-8000-000000000008'$$,
  'approval with unchanged active wallet allowed');
SELECT ok((SELECT approval_status = 'approved' AND financial_account_id = 'f9440000-0000-4000-8000-000000000001'::uuid
  FROM public.transactions WHERE id = 'f9450000-0000-4000-8000-000000000008'),
  'unchanged active wallet approval persisted');
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9400000-0000-4000-8000-000000000004","role":"authenticated"}', true);
SELECT throws_ok($$INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id, approval_status,
  created_by, financial_account_id, transaction_kind
) VALUES ('f9460000-0000-4000-8000-000000000001', DATE '2026-05-12', -1, 'chair bank denied',
  'f9430000-0000-4000-8000-000000000001', 2026, 'pending', auth.uid(),
  'f9440000-0000-4000-8000-000000000001', 'expense')$$,
  '42501', NULL, '部長 non-default wallet insert denied');
SELECT throws_ok($$UPDATE public.transactions SET financial_account_id = 'f9440000-0000-4000-8000-000000000001'
  WHERE id = 'f9450000-0000-4000-8000-000000000009'$$,
  '42501', NULL, '部長 wallet update denied');
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9400000-0000-4000-8000-000000000005","role":"authenticated"}', true);
SELECT throws_ok($$INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id, approval_status,
  created_by, financial_account_id, transaction_kind
) VALUES ('f9460000-0000-4000-8000-000000000002', DATE '2026-05-13', -1, 'leader bank denied',
  'f9430000-0000-4000-8000-000000000001', 2026, 'pending', auth.uid(),
  'f9440000-0000-4000-8000-000000000001', 'expense')$$,
  '42501', NULL, '班長 non-default wallet insert denied');
SELECT throws_ok($$UPDATE public.transactions SET financial_account_id = 'f9440000-0000-4000-8000-000000000001'
  WHERE id = 'f9450000-0000-4000-8000-000000000010'$$,
  '42501', NULL, '班長 wallet update denied');
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9400000-0000-4000-8000-000000000006","role":"authenticated"}', true);
SELECT throws_ok($$INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id, approval_status,
  created_by, financial_account_id, transaction_kind
) VALUES ('f9460000-0000-4000-8000-000000000003', DATE '2026-05-14', -1, 'Tier 7 bank denied',
  'f9430000-0000-4000-8000-000000000001', 2026, 'pending', auth.uid(),
  'f9440000-0000-4000-8000-000000000001', 'expense')$$,
  '42501', NULL, 'Tier 7 non-default wallet insert denied');
WITH changed AS (
  UPDATE public.transactions
  SET financial_account_id = 'f9440000-0000-4000-8000-000000000001'
  WHERE id = 'f9450000-0000-4000-8000-000000000011'
  RETURNING id
)
SELECT is((SELECT count(*) FROM changed), 0::bigint, 'Tier 7 wallet update denied');
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9400000-0000-4000-8000-000000000003","role":"authenticated"}', true);
SELECT throws_ok($$UPDATE public.transactions SET approval_status = 'rejected', approved_by = auth.uid(),
  approved_at = pg_catalog.now(), rejected_reason = 'issue94 test rejection',
  financial_account_id = 'f9440000-0000-4000-8000-000000000001'
  WHERE id = 'f9450000-0000-4000-8000-000000000002'$$,
  '42501', NULL, 'admin cannot change wallet while rejecting');
SELECT lives_ok($$UPDATE public.transactions SET financial_account_id = 'f9440000-0000-4000-8000-000000000001' WHERE id = 'f9450000-0000-4000-8000-000000000002'$$,
  'admin past-year correction allowed');
SELECT is((SELECT financial_account_id FROM public.transactions WHERE id = 'f9450000-0000-4000-8000-000000000002'),
  'f9440000-0000-4000-8000-000000000001'::uuid, 'admin past-year correction persisted');
RESET ROLE;

CREATE FUNCTION pg_temp.reject_issue94_audit() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.record_id = 'f9450000-0000-4000-8000-000000000004' THEN
    RAISE EXCEPTION 'issue94 test audit rejection';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER reject_issue94_audit BEFORE INSERT ON public.audit_logs
FOR EACH ROW EXECUTE FUNCTION pg_temp.reject_issue94_audit();
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9400000-0000-4000-8000-000000000003","role":"authenticated"}', true);
SELECT throws_ok($$UPDATE public.transactions SET approval_status = 'approved', approved_by = auth.uid(), approved_at = pg_catalog.now(),
  financial_account_id = 'f9440000-0000-4000-8000-000000000001' WHERE id = 'f9450000-0000-4000-8000-000000000004'$$,
  'P0001', 'issue94 test audit rejection', 'audit failure rolls back approval and wallet');
SELECT ok((SELECT approval_status = 'pending' AND financial_account_id = (SELECT id FROM public.financial_accounts WHERE name = '金庫')
  FROM public.transactions WHERE id = 'f9450000-0000-4000-8000-000000000004'), 'failed audit left both approval and wallet unchanged');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'transactions' AND record_id = 'f9450000-0000-4000-8000-000000000004' AND action = 'UPDATE'),
  0::bigint, 'failed wallet write produces no audit');
RESET ROLE;
DROP TRIGGER reject_issue94_audit ON public.audit_logs;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9400000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT lives_ok($$SELECT public.create_transfer(DATE '2026-05-05', 100,
  (SELECT id FROM public.financial_accounts WHERE name = '金庫'),
  'f9440000-0000-4000-8000-000000000001', 'Issue94 transfer')$$,
  'trusted transfer still works');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
