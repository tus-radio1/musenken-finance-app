-- Issue #72: admin self-row approval changes (break-glass) stay allowed by policy
-- and are marked in audit_logs by private.audit_row_change() so they can be
-- reviewed on the 変更履歴 screen.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;

INSERT INTO auth.users (id, email) VALUES
  ('ea720000-0000-4000-8000-000000000001', 'bg-member@example.test'),
  ('ea720000-0000-4000-8000-000000000002', 'bg-admin@example.test'),
  ('ea720000-0000-4000-8000-000000000003', 'bg-accounting@example.test');
INSERT INTO public.profiles (id, name, student_number, grade) VALUES
  ('ea720000-0000-4000-8000-000000000001', 'BG member', '8720001', 1),
  ('ea720000-0000-4000-8000-000000000002', 'BG admin', '8720002', 2),
  ('ea720000-0000-4000-8000-000000000003', 'BG accounting', '8720003', 3);
INSERT INTO public.roles (id, name, type) VALUES
  ('ea720001-0000-4000-8000-000000000001', 'BG member', 'general'),
  ('ea720001-0000-4000-8000-000000000002', 'BG admin', 'admin'),
  ('ea720001-0000-4000-8000-000000000003', '会計', 'accounting');
INSERT INTO public.user_roles (id, user_id, role_id) VALUES
  ('ea720002-0000-4000-8000-000000000001', 'ea720000-0000-4000-8000-000000000001', 'ea720001-0000-4000-8000-000000000001'),
  ('ea720002-0000-4000-8000-000000000002', 'ea720000-0000-4000-8000-000000000002', 'ea720001-0000-4000-8000-000000000002'),
  ('ea720002-0000-4000-8000-000000000003', 'ea720000-0000-4000-8000-000000000003', 'ea720001-0000-4000-8000-000000000003');
INSERT INTO public.accounting_groups (id, name, type)
VALUES ('ea720003-0000-4000-8000-000000000001', 'BG group', 'general');
INSERT INTO public.fiscal_years (year, start_date, end_date)
VALUES (2097, DATE '2097-04-01', DATE '2098-03-31');
INSERT INTO public.financial_accounts (id, name, type)
VALUES ('ea720004-0000-4000-8000-000000000001', 'BG cash', 'cash');

-- Fixtures are created as postgres (no JWT), so none of them is marked.
--   ...01 admin pending (case 1/2)         ...02 admin pending (case 3)
--   ...03 member pending (case 4)          ...04 member approved (case 5)
--   ...05 member pending (case 6)          ...06 member pending (case 7)
--   ...07 admin approved, fresh (case 8)   ...08 accounting pending (case 11)
--   ...09 member pending (case 12)         ...0a admin pending (case 13)
--   ...0b admin pending (case 15)
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  created_by, financial_account_id, transaction_kind,
  approval_status, approved_by, approved_at
) VALUES
  ('ea720010-0000-4000-8000-000000000001', DATE '2097-05-01', -100, 'Admin own pending', 'ea720003-0000-4000-8000-000000000001', 2097, 'ea720000-0000-4000-8000-000000000002', 'ea720004-0000-4000-8000-000000000001', 'expense', 'pending', NULL, NULL),
  ('ea720010-0000-4000-8000-000000000002', DATE '2097-05-02', -100, 'Admin own pending reject', 'ea720003-0000-4000-8000-000000000001', 2097, 'ea720000-0000-4000-8000-000000000002', 'ea720004-0000-4000-8000-000000000001', 'expense', 'pending', NULL, NULL),
  ('ea720010-0000-4000-8000-000000000003', DATE '2097-05-03', -100, 'Member pending reassign', 'ea720003-0000-4000-8000-000000000001', 2097, 'ea720000-0000-4000-8000-000000000001', 'ea720004-0000-4000-8000-000000000001', 'expense', 'pending', NULL, NULL),
  ('ea720010-0000-4000-8000-000000000004', DATE '2097-05-04', -100, 'Member approved take-over', 'ea720003-0000-4000-8000-000000000001', 2097, 'ea720000-0000-4000-8000-000000000001', 'ea720004-0000-4000-8000-000000000001', 'expense', 'approved', 'ea720000-0000-4000-8000-000000000003', now()),
  ('ea720010-0000-4000-8000-000000000005', DATE '2097-05-05', -100, 'Member pending take-over', 'ea720003-0000-4000-8000-000000000001', 2097, 'ea720000-0000-4000-8000-000000000001', 'ea720004-0000-4000-8000-000000000001', 'expense', 'pending', NULL, NULL),
  ('ea720010-0000-4000-8000-000000000006', DATE '2097-05-06', -100, 'Member pending other', 'ea720003-0000-4000-8000-000000000001', 2097, 'ea720000-0000-4000-8000-000000000001', 'ea720004-0000-4000-8000-000000000001', 'expense', 'pending', NULL, NULL),
  ('ea720010-0000-4000-8000-000000000007', DATE '2097-05-07', -100, 'Admin own approved fresh', 'ea720003-0000-4000-8000-000000000001', 2097, 'ea720000-0000-4000-8000-000000000002', 'ea720004-0000-4000-8000-000000000001', 'expense', 'approved', 'ea720000-0000-4000-8000-000000000003', now()),
  ('ea720010-0000-4000-8000-000000000008', DATE '2097-05-08', -100, 'Accounting own pending', 'ea720003-0000-4000-8000-000000000001', 2097, 'ea720000-0000-4000-8000-000000000003', 'ea720004-0000-4000-8000-000000000001', 'expense', 'pending', NULL, NULL),
  ('ea720010-0000-4000-8000-000000000009', DATE '2097-05-09', -100, 'Member pending accounting', 'ea720003-0000-4000-8000-000000000001', 2097, 'ea720000-0000-4000-8000-000000000001', 'ea720004-0000-4000-8000-000000000001', 'expense', 'pending', NULL, NULL),
  ('ea720010-0000-4000-8000-00000000000a', DATE '2097-05-10', -100, 'Admin own pending service', 'ea720003-0000-4000-8000-000000000001', 2097, 'ea720000-0000-4000-8000-000000000002', 'ea720004-0000-4000-8000-000000000001', 'expense', 'pending', NULL, NULL),
  ('ea720010-0000-4000-8000-00000000000b', DATE '2097-05-11', -100, 'Admin own pending audit failure', 'ea720003-0000-4000-8000-000000000001', 2097, 'ea720000-0000-4000-8000-000000000002', 'ea720004-0000-4000-8000-000000000001', 'expense', 'pending', NULL, NULL);

CREATE FUNCTION pg_temp.break_glass_count(p_record_id text) RETURNS bigint
LANGUAGE sql AS $$
  SELECT count(*) FROM public.audit_logs
  WHERE table_name = 'transactions'
    AND record_id = p_record_id
    AND new_data ->> 'break_glass' = 'admin_self_row_correction'
$$;

SELECT plan(16);

-- ---------------------------------------------------------------------------
-- Admin acting on rows
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"ea720000-0000-4000-8000-000000000002","role":"authenticated"}', true);

-- 1
SELECT lives_ok(
  $$UPDATE public.transactions SET approval_status = 'approved', approved_by = 'ea720000-0000-4000-8000-000000000002', approved_at = pg_catalog.now() WHERE id = 'ea720010-0000-4000-8000-000000000001'$$,
  'admin can approve own pending row directly (break-glass kept)'
);

-- 3 (executed here, asserted below with the other counts)
UPDATE public.transactions
SET approval_status = 'rejected', rejected_reason = 'self reject'
WHERE id = 'ea720010-0000-4000-8000-000000000002';

-- 4
UPDATE public.transactions
SET created_by = 'ea720000-0000-4000-8000-000000000002',
    approval_status = 'approved',
    approved_by = 'ea720000-0000-4000-8000-000000000002',
    approved_at = pg_catalog.now()
WHERE id = 'ea720010-0000-4000-8000-000000000003';

-- 5
UPDATE public.transactions
SET created_by = 'ea720000-0000-4000-8000-000000000002'
WHERE id = 'ea720010-0000-4000-8000-000000000004';

-- 6
UPDATE public.transactions
SET created_by = 'ea720000-0000-4000-8000-000000000002'
WHERE id = 'ea720010-0000-4000-8000-000000000005';

-- 7
UPDATE public.transactions
SET approval_status = 'approved', approved_by = 'ea720000-0000-4000-8000-000000000002', approved_at = pg_catalog.now()
WHERE id = 'ea720010-0000-4000-8000-000000000006';

-- 8
UPDATE public.transactions SET description = 'Admin content correction'
WHERE id = 'ea720010-0000-4000-8000-000000000007';

-- 9
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  created_by, financial_account_id, transaction_kind,
  approval_status, approved_by, approved_at
) VALUES (
  'ea720010-0000-4000-8000-000000000011', DATE '2097-06-01', -100, 'Admin API approved insert',
  'ea720003-0000-4000-8000-000000000001', 2097, 'ea720000-0000-4000-8000-000000000002',
  'ea720004-0000-4000-8000-000000000001', 'expense',
  'approved', 'ea720000-0000-4000-8000-000000000002', pg_catalog.now()
);

-- 10
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  created_by, financial_account_id, transaction_kind
) VALUES (
  'ea720010-0000-4000-8000-000000000012', DATE '2097-06-02', -100, 'Admin API pending insert',
  'ea720003-0000-4000-8000-000000000001', 2097, 'ea720000-0000-4000-8000-000000000002',
  'ea720004-0000-4000-8000-000000000001', 'expense'
);

RESET ROLE;

SELECT ok(
  (SELECT count(*) = 1
     AND bool_and(changed_by = 'ea720000-0000-4000-8000-000000000002'
       AND actor_kind = 'user'
       AND old_data ->> 'approval_status' = 'pending'
       AND new_data ->> 'approval_status' = 'approved')
   FROM public.audit_logs
   WHERE table_name = 'transactions'
     AND record_id = 'ea720010-0000-4000-8000-000000000001'
     AND new_data ->> 'break_glass' = 'admin_self_row_correction'),
  'admin own-row approval is marked once with actor and before/after status'
);
SELECT is(pg_temp.break_glass_count('ea720010-0000-4000-8000-000000000002'), 1::bigint,
  'admin own-row rejection is marked');
SELECT is(pg_temp.break_glass_count('ea720010-0000-4000-8000-000000000003'), 1::bigint,
  'admin reassigning a member row to self while approving is marked');
SELECT is(pg_temp.break_glass_count('ea720010-0000-4000-8000-000000000004'), 1::bigint,
  'admin taking over an already approved member row is marked');
SELECT is(pg_temp.break_glass_count('ea720010-0000-4000-8000-000000000005'), 0::bigint,
  'admin taking over a pending member row is not marked');
SELECT is(pg_temp.break_glass_count('ea720010-0000-4000-8000-000000000006'), 0::bigint,
  'admin approving another member row is not marked');
SELECT ok(
  (SELECT count(*) = 1 FROM public.audit_logs
   WHERE table_name = 'transactions' AND record_id = 'ea720010-0000-4000-8000-000000000007'
     AND new_data ->> 'description' = 'Admin content correction')
  AND pg_temp.break_glass_count('ea720010-0000-4000-8000-000000000007') = 0,
  'admin content-only edit of own approved row is not marked'
);
SELECT is(pg_temp.break_glass_count('ea720010-0000-4000-8000-000000000011'), 1::bigint,
  'admin inserting own approved row through the API is marked');
SELECT is(pg_temp.break_glass_count('ea720010-0000-4000-8000-000000000012'), 0::bigint,
  'admin inserting own pending row is not marked');

-- ---------------------------------------------------------------------------
-- Accounting acting on rows
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"ea720000-0000-4000-8000-000000000003","role":"authenticated"}', true);

-- 11
SELECT throws_ok(
  $$UPDATE public.transactions SET approval_status = 'approved', approved_by = 'ea720000-0000-4000-8000-000000000003', approved_at = pg_catalog.now() WHERE id = 'ea720010-0000-4000-8000-000000000008'$$,
  '42501', NULL,
  'accounting cannot change approval on own row'
);
UPDATE public.transactions
SET approval_status = 'approved', approved_by = 'ea720000-0000-4000-8000-000000000003', approved_at = pg_catalog.now()
WHERE id = 'ea720010-0000-4000-8000-000000000009';

RESET ROLE;
SELECT is(
  (SELECT count(*) FROM public.audit_logs
   WHERE table_name = 'transactions' AND record_id = 'ea720010-0000-4000-8000-000000000008'
     AND action = 'UPDATE'),
  0::bigint,
  'rejected accounting own-row approval leaves no audit row'
);
-- 12
SELECT ok(
  pg_temp.break_glass_count('ea720010-0000-4000-8000-000000000009') = 0
  AND (SELECT approval_status = 'approved' FROM public.transactions
       WHERE id = 'ea720010-0000-4000-8000-000000000009'),
  'accounting approving another member row is not marked'
);

-- 13
SET LOCAL ROLE service_role;
SELECT set_config('request.jwt.claims', '{"sub":"ea720000-0000-4000-8000-000000000002","role":"service_role"}', true);
UPDATE public.transactions
SET approval_status = 'approved', approved_by = 'ea720000-0000-4000-8000-000000000002', approved_at = pg_catalog.now()
WHERE id = 'ea720010-0000-4000-8000-00000000000a';
RESET ROLE;
SELECT ok(
  pg_temp.break_glass_count('ea720010-0000-4000-8000-00000000000a') = 0
  AND (SELECT count(*) = 1 AND bool_and(actor_kind = 'service') FROM public.audit_logs
       WHERE table_name = 'transactions' AND record_id = 'ea720010-0000-4000-8000-00000000000a'
         AND action = 'UPDATE'),
  'service role approval write is never marked'
);

-- 14: accounting reviewer filters marked rows through RLS (cases 2, 3, 4, 5, 9)
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"ea720000-0000-4000-8000-000000000003","role":"authenticated"}', true);
SELECT is(
  (SELECT count(*) FROM public.audit_logs
   WHERE table_name = 'transactions'
     AND record_id LIKE 'ea720010-%'
     AND new_data ->> 'break_glass' = 'admin_self_row_correction'),
  5::bigint,
  'accounting reviewer can filter marked rows through RLS'
);
RESET ROLE;

-- 15
CREATE FUNCTION pg_temp.reject_bg_audit() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.record_id = 'ea720010-0000-4000-8000-00000000000b' THEN
    RAISE EXCEPTION 'test audit rejection';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER reject_bg_audit BEFORE INSERT ON public.audit_logs
FOR EACH ROW EXECUTE FUNCTION pg_temp.reject_bg_audit();
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"ea720000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT throws_ok(
  $$UPDATE public.transactions SET approval_status = 'approved', approved_by = 'ea720000-0000-4000-8000-000000000002', approved_at = pg_catalog.now() WHERE id = 'ea720010-0000-4000-8000-00000000000b'$$,
  'P0001', 'test audit rejection',
  'audit failure aborts an admin self-row approval'
);
RESET ROLE;
DROP TRIGGER reject_bg_audit ON public.audit_logs;

SELECT * FROM finish();
ROLLBACK;
