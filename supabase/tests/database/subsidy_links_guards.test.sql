-- pgTAP: Issue #90 PR4a. Guards on subsidy_items and transactions, deferred
-- link invariants, and delete_group_year_data with linked data.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT no_plan();

-- ---------------------------------------------------------------------------
-- Fixtures (migration owner; RLS does not apply to setup writes)
-- ---------------------------------------------------------------------------
-- Actors: 01 member/applicant, 02 会計, 03 admin, 04 Tier 7 (仮部員)
INSERT INTO auth.users (id, email) VALUES
  ('f9040000-0000-4000-8000-000000000001', 'pr4-guard-member@example.test'),
  ('f9040000-0000-4000-8000-000000000002', 'pr4-guard-accounting@example.test'),
  ('f9040000-0000-4000-8000-000000000003', 'pr4-guard-admin@example.test'),
  ('f9040000-0000-4000-8000-000000000004', 'pr4-guard-tier7@example.test');
INSERT INTO public.profiles (id, name, student_number, grade)
SELECT u.id, 'PR4 guard ' || right(u.id::text, 2), '99042' || right(u.id::text, 2), 1
FROM auth.users AS u
WHERE u.id::text LIKE 'f9040000-0000-4000-8000-%'
ON CONFLICT (id) DO NOTHING;
INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('f9040100-0000-4000-8000-000000000001', 'PR4 guard general', 'general', NULL),
  ('f9040100-0000-4000-8000-000000000002', '会計', 'accounting', NULL),
  ('f9040100-0000-4000-8000-000000000003', 'PR4 guard admin', 'admin', NULL),
  ('f9040100-0000-4000-8000-000000000004', '仮部員', 'general', NULL)
ON CONFLICT (id) DO NOTHING;
INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('f9040000-0000-4000-8000-000000000001', 'f9040100-0000-4000-8000-000000000001'),
  ('f9040000-0000-4000-8000-000000000002', 'f9040100-0000-4000-8000-000000000002'),
  ('f9040000-0000-4000-8000-000000000003', 'f9040100-0000-4000-8000-000000000003'),
  ('f9040000-0000-4000-8000-000000000004', 'f9040100-0000-4000-8000-000000000004');

-- FY 2091 is the current year inside this test transaction, 2090 is past.
UPDATE public.fiscal_years SET is_current = false WHERE is_current;
INSERT INTO public.fiscal_years (year, start_date, end_date, is_current) VALUES
  (2090, DATE '2090-04-01', DATE '2091-03-31', false),
  (2091, DATE '2091-04-01', DATE '2092-03-31', true);

INSERT INTO public.accounting_groups (id, name, type) VALUES
  ('f9040200-0000-4000-8000-000000000001', 'PR4 guard group', 'general'),
  ('f9040200-0000-4000-8000-000000000002', 'PR4 guard other group', 'general'),
  ('f9040200-0000-4000-8000-000000000003', 'PR4 guard unlinked group', 'general');

-- Items (G = ...0200...01 unless noted)
--   11 linked approved      12 linked approved      13 linked grant target
--   14 linked filing_locked 15 linked paid          16 linked with received grant
--   17 linked in group H    18 linked soft-deleted  19 linked FY 2090
--   21 legacy approved      22 legacy approved (S6) 23 linked for S4
--   24 legacy for S4
INSERT INTO public.subsidy_items (
  id, category, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, approved_amount, actual_amount, justification, status,
  ledger_mode, filing_locked, deleted_at
) VALUES
  ('f9040400-0000-4000-8000-000000000011', 'activity', 'equipment', 'f9040200-0000-4000-8000-000000000001', 'f9040000-0000-4000-8000-000000000001', 2091, 'linked 11', 2000, 1500, 0, 'r', 'approved', 'linked', false, NULL),
  ('f9040400-0000-4000-8000-000000000012', 'activity', 'equipment', 'f9040200-0000-4000-8000-000000000001', 'f9040000-0000-4000-8000-000000000001', 2091, 'linked 12', 2000, 1500, 0, 'r', 'approved', 'linked', false, NULL),
  ('f9040400-0000-4000-8000-000000000013', 'activity', 'equipment', 'f9040200-0000-4000-8000-000000000001', 'f9040000-0000-4000-8000-000000000001', 2091, 'linked 13', 2000, 1500, 0, 'r', 'approved', 'linked', false, NULL),
  ('f9040400-0000-4000-8000-000000000014', 'activity', 'equipment', 'f9040200-0000-4000-8000-000000000001', 'f9040000-0000-4000-8000-000000000001', 2091, 'locked 14', 2000, 1500, 0, 'r', 'receipt_submitted', 'linked', true, NULL),
  ('f9040400-0000-4000-8000-000000000015', 'activity', 'equipment', 'f9040200-0000-4000-8000-000000000001', 'f9040000-0000-4000-8000-000000000001', 2091, 'paid 15', 2000, 1500, 0, 'r', 'paid', 'linked', false, NULL),
  ('f9040400-0000-4000-8000-000000000016', 'activity', 'equipment', 'f9040200-0000-4000-8000-000000000001', 'f9040000-0000-4000-8000-000000000001', 2091, 'received grant 16', 2000, 1500, 0, 'r', 'approved', 'linked', false, NULL),
  ('f9040400-0000-4000-8000-000000000017', 'activity', 'equipment', 'f9040200-0000-4000-8000-000000000002', 'f9040000-0000-4000-8000-000000000001', 2091, 'other group 17', 2000, 1500, 0, 'r', 'approved', 'linked', false, NULL),
  ('f9040400-0000-4000-8000-000000000018', 'activity', 'equipment', 'f9040200-0000-4000-8000-000000000001', 'f9040000-0000-4000-8000-000000000001', 2091, 'deleted 18', 2000, 1500, 0, 'r', 'approved', 'linked', false, now()),
  ('f9040400-0000-4000-8000-000000000019', 'activity', 'equipment', 'f9040200-0000-4000-8000-000000000001', 'f9040000-0000-4000-8000-000000000001', 2090, 'past 19', 2000, 1500, 0, 'r', 'approved', 'linked', false, NULL),
  ('f9040400-0000-4000-8000-000000000021', 'activity', 'equipment', 'f9040200-0000-4000-8000-000000000001', 'f9040000-0000-4000-8000-000000000001', 2091, 'legacy 21', 2000, 1500, 0, 'r', 'approved', 'legacy_virtual', false, NULL),
  ('f9040400-0000-4000-8000-000000000022', 'activity', 'equipment', 'f9040200-0000-4000-8000-000000000001', 'f9040000-0000-4000-8000-000000000001', 2091, 'legacy 22', 2000, 1500, 0, 'r', 'approved', 'legacy_virtual', false, NULL),
  ('f9040400-0000-4000-8000-000000000023', 'activity', 'equipment', 'f9040200-0000-4000-8000-000000000001', 'f9040000-0000-4000-8000-000000000001', 2091, 'linked S4 23', 2000, 1500, 100, 'r', 'approved', 'linked', false, NULL),
  ('f9040400-0000-4000-8000-000000000024', 'activity', 'equipment', 'f9040200-0000-4000-8000-000000000001', 'f9040000-0000-4000-8000-000000000001', 2091, 'legacy S4 24', 2000, 1500, 100, 'r', 'approved', 'legacy_virtual', false, NULL);

-- Transactions (group G, FY 2091 unless noted)
--   31 purchase pending by member, link 11 (1000 of 1000)
--   32 purchase pending by 会計 (own row), link 12
--   33 grant pending by admin, link 13 (500 = 500)
--   34/35 approved purchases on locked item 14
--   36/37 approved purchases on paid item 15
--   38 received grant on item 16, 39/40 approved purchases on item 16
--   41/42/43/44 unlinked rows by member
--   45 purchase FY 2090, link 19
--   46 unlinked row in the unlinked group
--   47 split purchase (boundary) linked to 11 and 12
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, approval_status, approved_by, created_by, transaction_kind
)
SELECT v.id::uuid, v.date::date, v.amount, v.description, v.group_id::uuid, v.fy,
  (SELECT id FROM public.financial_accounts WHERE name = '金庫' LIMIT 1),
  v.status::public.approval_status, v.approved_by::uuid, v.created_by::uuid, v.kind
FROM (VALUES
  ('f9040500-0000-4000-8000-000000000031', '2091-05-01', -1000, 'purchase 31', 'f9040200-0000-4000-8000-000000000001', 2091, 'pending', NULL, 'f9040000-0000-4000-8000-000000000001', 'expense'),
  ('f9040500-0000-4000-8000-000000000032', '2091-05-02', -1000, 'purchase 32', 'f9040200-0000-4000-8000-000000000001', 2091, 'pending', NULL, 'f9040000-0000-4000-8000-000000000002', 'expense'),
  ('f9040500-0000-4000-8000-000000000033', '2091-05-03', 500, 'grant 33', 'f9040200-0000-4000-8000-000000000001', 2091, 'pending', NULL, 'f9040000-0000-4000-8000-000000000003', 'income'),
  ('f9040500-0000-4000-8000-000000000034', '2091-05-04', -800, 'locked 34', 'f9040200-0000-4000-8000-000000000001', 2091, 'approved', 'f9040000-0000-4000-8000-000000000002', 'f9040000-0000-4000-8000-000000000001', 'expense'),
  ('f9040500-0000-4000-8000-000000000035', '2091-05-05', -800, 'locked 35', 'f9040200-0000-4000-8000-000000000001', 2091, 'approved', 'f9040000-0000-4000-8000-000000000002', 'f9040000-0000-4000-8000-000000000001', 'expense'),
  ('f9040500-0000-4000-8000-000000000036', '2091-05-06', -800, 'paid 36', 'f9040200-0000-4000-8000-000000000001', 2091, 'approved', 'f9040000-0000-4000-8000-000000000002', 'f9040000-0000-4000-8000-000000000001', 'expense'),
  ('f9040500-0000-4000-8000-000000000037', '2091-05-07', -800, 'paid 37', 'f9040200-0000-4000-8000-000000000001', 2091, 'approved', 'f9040000-0000-4000-8000-000000000002', 'f9040000-0000-4000-8000-000000000001', 'expense'),
  ('f9040500-0000-4000-8000-000000000038', '2091-05-08', 300, 'received grant 38', 'f9040200-0000-4000-8000-000000000001', 2091, 'received', 'f9040000-0000-4000-8000-000000000003', 'f9040000-0000-4000-8000-000000000003', 'income'),
  ('f9040500-0000-4000-8000-000000000039', '2091-05-09', -800, 'received 39', 'f9040200-0000-4000-8000-000000000001', 2091, 'approved', 'f9040000-0000-4000-8000-000000000002', 'f9040000-0000-4000-8000-000000000001', 'expense'),
  ('f9040500-0000-4000-8000-000000000040', '2091-05-10', -800, 'received 40', 'f9040200-0000-4000-8000-000000000001', 2091, 'approved', 'f9040000-0000-4000-8000-000000000002', 'f9040000-0000-4000-8000-000000000001', 'expense'),
  ('f9040500-0000-4000-8000-000000000041', '2091-05-11', -100, 'unlinked 41', 'f9040200-0000-4000-8000-000000000001', 2091, 'pending', NULL, 'f9040000-0000-4000-8000-000000000001', 'expense'),
  ('f9040500-0000-4000-8000-000000000042', '2091-05-12', -100, 'unlinked 42', 'f9040200-0000-4000-8000-000000000001', 2091, 'pending', NULL, 'f9040000-0000-4000-8000-000000000001', 'expense'),
  ('f9040500-0000-4000-8000-000000000043', '2091-05-13', -100, 'unlinked 43', 'f9040200-0000-4000-8000-000000000001', 2091, 'pending', NULL, 'f9040000-0000-4000-8000-000000000001', 'expense'),
  ('f9040500-0000-4000-8000-000000000044', '2091-05-14', -100, 'unlinked 44', 'f9040200-0000-4000-8000-000000000001', 2091, 'pending', NULL, 'f9040000-0000-4000-8000-000000000001', 'expense'),
  ('f9040500-0000-4000-8000-000000000045', '2090-05-15', -700, 'past 45', 'f9040200-0000-4000-8000-000000000001', 2090, 'pending', NULL, 'f9040000-0000-4000-8000-000000000001', 'expense'),
  ('f9040500-0000-4000-8000-000000000046', '2091-05-16', -100, 'unlinked group 46', 'f9040200-0000-4000-8000-000000000003', 2091, 'pending', NULL, 'f9040000-0000-4000-8000-000000000001', 'expense'),
  ('f9040500-0000-4000-8000-000000000047', '2091-05-17', -1000, 'split 47', 'f9040200-0000-4000-8000-000000000001', 2091, 'pending', NULL, 'f9040000-0000-4000-8000-000000000001', 'expense')
) AS v(id, date, amount, description, group_id, fy, status, approved_by, created_by, kind);

INSERT INTO public.subsidy_item_links (id, subsidy_item_id, transaction_id, role, allocated_amount, created_by) VALUES
  ('f9040600-0000-4000-8000-000000000031', 'f9040400-0000-4000-8000-000000000011', 'f9040500-0000-4000-8000-000000000031', 'purchase', 1000, 'f9040000-0000-4000-8000-000000000002'),
  ('f9040600-0000-4000-8000-000000000032', 'f9040400-0000-4000-8000-000000000012', 'f9040500-0000-4000-8000-000000000032', 'purchase', 1000, 'f9040000-0000-4000-8000-000000000002'),
  ('f9040600-0000-4000-8000-000000000033', 'f9040400-0000-4000-8000-000000000013', 'f9040500-0000-4000-8000-000000000033', 'grant', 500, 'f9040000-0000-4000-8000-000000000002'),
  ('f9040600-0000-4000-8000-000000000034', 'f9040400-0000-4000-8000-000000000014', 'f9040500-0000-4000-8000-000000000034', 'purchase', 800, 'f9040000-0000-4000-8000-000000000002'),
  ('f9040600-0000-4000-8000-000000000035', 'f9040400-0000-4000-8000-000000000014', 'f9040500-0000-4000-8000-000000000035', 'purchase', 800, 'f9040000-0000-4000-8000-000000000002'),
  ('f9040600-0000-4000-8000-000000000036', 'f9040400-0000-4000-8000-000000000015', 'f9040500-0000-4000-8000-000000000036', 'purchase', 800, 'f9040000-0000-4000-8000-000000000002'),
  ('f9040600-0000-4000-8000-000000000037', 'f9040400-0000-4000-8000-000000000015', 'f9040500-0000-4000-8000-000000000037', 'purchase', 800, 'f9040000-0000-4000-8000-000000000002'),
  ('f9040600-0000-4000-8000-000000000038', 'f9040400-0000-4000-8000-000000000016', 'f9040500-0000-4000-8000-000000000038', 'grant', 300, 'f9040000-0000-4000-8000-000000000002'),
  ('f9040600-0000-4000-8000-000000000039', 'f9040400-0000-4000-8000-000000000016', 'f9040500-0000-4000-8000-000000000039', 'purchase', 800, 'f9040000-0000-4000-8000-000000000002'),
  ('f9040600-0000-4000-8000-000000000040', 'f9040400-0000-4000-8000-000000000016', 'f9040500-0000-4000-8000-000000000040', 'purchase', 800, 'f9040000-0000-4000-8000-000000000002'),
  ('f9040600-0000-4000-8000-000000000045', 'f9040400-0000-4000-8000-000000000019', 'f9040500-0000-4000-8000-000000000045', 'purchase', 700, 'f9040000-0000-4000-8000-000000000002'),
  ('f9040600-0000-4000-8000-000000000047', 'f9040400-0000-4000-8000-000000000011', 'f9040500-0000-4000-8000-000000000047', 'purchase', 600, 'f9040000-0000-4000-8000-000000000002'),
  ('f9040600-0000-4000-8000-000000000048', 'f9040400-0000-4000-8000-000000000012', 'f9040500-0000-4000-8000-000000000047', 'purchase', 400, 'f9040000-0000-4000-8000-000000000002');

-- Boundary: purchase sum = |amount| (31, 47) and grant sum = amount (33, 38).
SELECT lives_ok($$SET CONSTRAINTS ALL IMMEDIATE$$, 'boundary allocations (sum = |amount|, grant = amount) pass the invariants');
SET CONSTRAINTS ALL DEFERRED;

-- ---------------------------------------------------------------------------
-- S1: Data API insert mode follows the flag; the client value is ignored.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.pr4_insert_item(p_name text, p_mode text, p_locked boolean)
RETURNS text
LANGUAGE plpgsql
AS $$
DECLARE
  v_mode text;
BEGIN
  INSERT INTO public.subsidy_items (
    category, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
    name, requested_amount, justification, ledger_mode, filing_locked
  ) VALUES (
    'activity', 'equipment', 'f9040200-0000-4000-8000-000000000001', auth.uid(), 2091,
    p_name, 100, 'reason', COALESCE(p_mode, 'legacy_virtual'), p_locked
  ) RETURNING ledger_mode INTO v_mode;
  RETURN v_mode;
END;
$$;
GRANT EXECUTE ON FUNCTION pg_temp.pr4_insert_item(text, text, boolean) TO authenticated;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT is(pg_temp.pr4_insert_item('S1 flag off', NULL, false), 'legacy_virtual', 'S1: flag false gives legacy_virtual');
SELECT is(pg_temp.pr4_insert_item('S1 client linked', 'linked', false), 'legacy_virtual', 'S1: client-supplied linked is ignored while the flag is off');
SELECT throws_ok(
  $$SELECT pg_temp.pr4_insert_item('S1 locked', NULL, true)$$,
  '42501', 'subsidy_items: filing lock cannot be set on insert',
  'S1: filing_locked = true on insert is refused'
);
RESET ROLE;

UPDATE public.system_config SET value = 'true' WHERE key = 'subsidy_linked_ledger_enabled';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT is(pg_temp.pr4_insert_item('S1 flag on', NULL, false), 'linked', 'S1: flag true gives linked');
SELECT is(pg_temp.pr4_insert_item('S1 flag on client legacy', 'legacy_virtual', false), 'linked', 'S1: client-supplied legacy is ignored while the flag is on');
RESET ROLE;

UPDATE public.system_config SET value = 'TRUE' WHERE key = 'subsidy_linked_ledger_enabled';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT is(pg_temp.pr4_insert_item('S1 TRUE', NULL, false), 'legacy_virtual', 'S1: flag TRUE (not exactly true) is off');
RESET ROLE;

UPDATE public.system_config SET value = 'yes' WHERE key = 'subsidy_linked_ledger_enabled';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT is(pg_temp.pr4_insert_item('S1 yes', NULL, false), 'legacy_virtual', 'S1: flag yes is off');
RESET ROLE;

UPDATE public.system_config SET value = '' WHERE key = 'subsidy_linked_ledger_enabled';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT is(pg_temp.pr4_insert_item('S1 empty', NULL, false), 'legacy_virtual', 'S1: empty flag is off');
RESET ROLE;

DELETE FROM public.system_config WHERE key = 'subsidy_linked_ledger_enabled';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT is(pg_temp.pr4_insert_item('S1 missing', NULL, false), 'legacy_virtual', 'S1: a missing flag row is off');
RESET ROLE;
INSERT INTO public.system_config (key, value, description)
VALUES ('subsidy_linked_ledger_enabled', 'false', 'restored by test');

INSERT INTO public.subsidy_items (
  id, category, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, justification, ledger_mode, filing_locked
) VALUES (
  'f9040400-0000-4000-8000-000000000031', 'activity', 'equipment', 'f9040200-0000-4000-8000-000000000001',
  'f9040000-0000-4000-8000-000000000001', 2091, 'S2 trusted', 100, 'reason', 'linked', true
);
SELECT is(
  (SELECT ledger_mode || '/' || filing_locked::text FROM public.subsidy_items WHERE id = 'f9040400-0000-4000-8000-000000000031'),
  'linked/true',
  'S2: trusted inserts keep the given values'
);

-- ---------------------------------------------------------------------------
-- S3 / S4: Data API updates by 会計 and admin
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT throws_ok($$UPDATE public.subsidy_items SET ledger_mode = 'linked' WHERE id = 'f9040400-0000-4000-8000-000000000024'$$,
  '42501', 'subsidy_items: ledger mode and filing lock are managed by RPCs', 'S3: 会計 cannot change ledger_mode');
SELECT throws_ok($$UPDATE public.subsidy_items SET filing_locked = true WHERE id = 'f9040400-0000-4000-8000-000000000024'$$,
  '42501', 'subsidy_items: ledger mode and filing lock are managed by RPCs', 'S3: 会計 cannot change filing_locked');
SELECT throws_ok($$UPDATE public.subsidy_items SET status = 'receipt_submitted' WHERE id = 'f9040400-0000-4000-8000-000000000023'$$,
  '42501', 'subsidy_status_rpc_required', 'PR2c: 会計 cannot change a linked item status through the Data API');
SELECT throws_ok($$UPDATE public.subsidy_items SET approved_amount = 1400 WHERE id = 'f9040400-0000-4000-8000-000000000023'$$,
  '42501', 'subsidy_items: linked item must be changed through its RPC', 'S4: 会計 cannot change a linked item approved_amount');
SELECT throws_ok($$UPDATE public.subsidy_items SET actual_amount = 200 WHERE id = 'f9040400-0000-4000-8000-000000000023'$$,
  '42501', 'subsidy_items: linked item must be changed through its RPC', 'S4: 会計 cannot change a linked item actual_amount');
SELECT throws_ok($$UPDATE public.subsidy_items SET receipt_url = 'pr4/receipt.pdf' WHERE id = 'f9040400-0000-4000-8000-000000000023'$$,
  '42501', 'subsidy_items: linked item must be changed through its RPC', 'S4: 会計 cannot change a linked item receipt_url');
SELECT lives_ok(
  $$UPDATE public.subsidy_items
    SET status = 'approved', approved_amount = 1500, actual_amount = 100, receipt_url = NULL,
        ledger_mode = 'linked', filing_locked = false, remarks = 'S4 resend'
    WHERE id = 'f9040400-0000-4000-8000-000000000023'$$,
  'S4: 会計 may resend unchanged values and edit remarks on a linked item'
);
SELECT throws_ok(
  $$UPDATE public.subsidy_items
    SET status = 'receipt_submitted', approved_amount = 1400, actual_amount = 200, receipt_url = 'pr4/receipt.pdf'
    WHERE id = 'f9040400-0000-4000-8000-000000000024'$$,
  '42501', 'subsidy_status_rpc_required',
  'PR2c: legacy status changes also use the status RPC'
);
SELECT is(
  (SELECT status::text || '/' || approved_amount || '/' || actual_amount FROM public.subsidy_items WHERE id = 'f9040400-0000-4000-8000-000000000024'),
  'approved/1500/100',
  'PR2c: denied legacy status change leaves all values unchanged'
);

SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000003","role":"authenticated"}', true);
SELECT throws_ok($$UPDATE public.subsidy_items SET ledger_mode = 'linked' WHERE id = 'f9040400-0000-4000-8000-000000000022'$$,
  '42501', 'subsidy_items: ledger mode and filing lock are managed by RPCs', 'S3: admin cannot change ledger_mode');
SELECT throws_ok($$UPDATE public.subsidy_items SET filing_locked = true WHERE id = 'f9040400-0000-4000-8000-000000000022'$$,
  '42501', 'subsidy_items: ledger mode and filing lock are managed by RPCs', 'S3: admin cannot change filing_locked');
SELECT throws_ok($$UPDATE public.subsidy_items SET status = 'receipt_submitted' WHERE id = 'f9040400-0000-4000-8000-000000000023'$$,
  '42501', 'subsidy_status_rpc_required', 'PR2c: admin cannot change a linked item status through the Data API');
SELECT throws_ok($$UPDATE public.subsidy_items SET approved_amount = 1400 WHERE id = 'f9040400-0000-4000-8000-000000000023'$$,
  '42501', 'subsidy_items: linked item must be changed through its RPC', 'S4: admin cannot change a linked item approved_amount');
SELECT throws_ok($$UPDATE public.subsidy_items SET actual_amount = 200 WHERE id = 'f9040400-0000-4000-8000-000000000023'$$,
  '42501', 'subsidy_items: linked item must be changed through its RPC', 'S4: admin cannot change a linked item actual_amount');
SELECT throws_ok($$UPDATE public.subsidy_items SET receipt_url = 'pr4/receipt.pdf' WHERE id = 'f9040400-0000-4000-8000-000000000023'$$,
  '42501', 'subsidy_items: linked item must be changed through its RPC', 'S4: admin cannot change a linked item receipt_url');
SELECT lives_ok(
  $$UPDATE public.subsidy_items SET status = 'approved', remarks = 'S4 admin resend'
    WHERE id = 'f9040400-0000-4000-8000-000000000023'$$,
  'S4: admin may resend an unchanged status on a linked item'
);
SELECT throws_ok(
  $$UPDATE public.subsidy_items SET status = 'paid' WHERE id = 'f9040400-0000-4000-8000-000000000024'$$,
  '42501', 'subsidy_status_rpc_required',
  'PR2c: admin must also use the status RPC for a legacy item'
);
RESET ROLE;

-- ---------------------------------------------------------------------------
-- S5 / S6: every caller, including the trusted owner
-- ---------------------------------------------------------------------------
SELECT throws_ok($$UPDATE public.subsidy_items SET filing_locked = false WHERE id = 'f9040400-0000-4000-8000-000000000014'$$,
  '42501', 'subsidy_items: filing lock cannot be cleared', 'S5: owner cannot clear a filing lock');
SELECT throws_ok($$UPDATE public.subsidy_items SET ledger_mode = 'legacy_virtual' WHERE id = 'f9040400-0000-4000-8000-000000000011'$$,
  '42501', 'subsidy_items: linked item with links cannot return to legacy mode', 'S6: owner cannot move a linked item with links back to legacy');
SELECT lives_ok($$UPDATE public.subsidy_items SET ledger_mode = 'linked' WHERE id = 'f9040400-0000-4000-8000-000000000022'$$,
  'S6: owner may convert a legacy item to linked');
SELECT lives_ok($$UPDATE public.subsidy_items SET ledger_mode = 'legacy_virtual' WHERE id = 'f9040400-0000-4000-8000-000000000022'$$,
  'S6: owner may move a linked item without links back to legacy');
SELECT lives_ok($$SET CONSTRAINTS ALL IMMEDIATE$$, 'mode conversions without links pass the invariants');
SET CONSTRAINTS ALL DEFERRED;

-- ---------------------------------------------------------------------------
-- T1: legacy FK to a linked item
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT throws_ok($$UPDATE public.transactions SET subsidy_item_id = 'f9040400-0000-4000-8000-000000000012' WHERE id = 'f9040500-0000-4000-8000-000000000044'$$,
  '42501', 'transactions: legacy subsidy link not allowed for linked item', 'T1: 会計 cannot point the legacy FK at a linked item');
SELECT lives_ok($$UPDATE public.transactions SET subsidy_item_id = 'f9040400-0000-4000-8000-000000000021' WHERE id = 'f9040500-0000-4000-8000-000000000044'$$,
  'T1: 会計 may still point the legacy FK at a legacy item');
RESET ROLE;
SELECT throws_ok(
  $$INSERT INTO public.transactions (date, amount, description, accounting_group_id, fiscal_year_id, financial_account_id, created_by, transaction_kind, subsidy_item_id)
    VALUES (DATE '2091-06-01', -10, 'T1 owner', 'f9040200-0000-4000-8000-000000000001', 2091,
      (SELECT id FROM public.financial_accounts WHERE name = '金庫' LIMIT 1), 'f9040000-0000-4000-8000-000000000001', 'expense',
      'f9040400-0000-4000-8000-000000000012')$$,
  '42501', 'transactions: legacy subsidy link not allowed for linked item', 'T1: even the owner cannot insert a legacy FK to a linked item'
);

-- ---------------------------------------------------------------------------
-- T3 / T4: linked purchase 31 (pending, created by the member)
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT throws_ok($$DELETE FROM public.transactions WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'transactions: linked subsidy transaction cannot be deleted', 'T3: member owner cannot delete a linked pending purchase');
SELECT throws_ok($$UPDATE public.transactions SET amount = -900 WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'transactions: linked subsidy transaction must be changed through its RPC', 'T4: member owner cannot change amount');
SELECT throws_ok($$UPDATE public.transactions SET transaction_kind = 'income' WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'transactions: linked subsidy transaction must be changed through its RPC', 'T4: member owner cannot change kind');
SELECT throws_ok($$UPDATE public.transactions SET date = DATE '2091-06-01' WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'transactions: linked subsidy transaction must be changed through its RPC', 'T4: member owner cannot change date');
SELECT throws_ok($$UPDATE public.transactions SET receipt_url = 'f9040000-0000-4000-8000-000000000001/r.jpg' WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'transactions: linked subsidy transaction must be changed through its RPC', 'T4: member owner cannot change receipt_url');
-- PR5c: description/remarks of a linked purchase now go through update_linked_purchase.
SELECT throws_ok($$UPDATE public.transactions SET description = 'purchase 31 renamed', remarks = 'note' WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'subsidy_purchase_rpc_required', 'T4 + PR5c: member owner cannot edit description and remarks directly');
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT throws_ok($$DELETE FROM public.transactions WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'transactions: linked subsidy transaction cannot be deleted', 'T3: 会計 cannot delete a linked purchase');
SELECT throws_ok($$UPDATE public.transactions SET amount = -900 WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'transactions: linked subsidy transaction must be changed through its RPC', 'T4: 会計 cannot change amount');
SELECT throws_ok($$UPDATE public.transactions SET transaction_kind = 'income' WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'transactions: linked subsidy transaction must be changed through its RPC', 'T4: 会計 cannot change kind');
SELECT throws_ok($$UPDATE public.transactions SET accounting_group_id = 'f9040200-0000-4000-8000-000000000002' WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'transactions: linked subsidy transaction must be changed through its RPC', 'T4: 会計 cannot change group');
SELECT throws_ok($$UPDATE public.transactions SET fiscal_year_id = 2090 WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'transactions: linked subsidy transaction must be changed through its RPC', 'T4: 会計 cannot change fiscal_year_id');
SELECT throws_ok($$UPDATE public.transactions SET date = DATE '2091-06-01' WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'transactions: linked subsidy transaction must be changed through its RPC', 'T4: 会計 cannot change date');
SELECT throws_ok($$UPDATE public.transactions SET receipt_url = 'x/r.jpg' WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'transactions: linked subsidy transaction must be changed through its RPC', 'T4: 会計 cannot change receipt_url');
SELECT throws_ok($$UPDATE public.transactions SET deleted_at = now() WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'transactions: linked subsidy transaction must be changed through its RPC', 'T4: 会計 cannot soft-delete');
-- PR5c: description/remarks of a linked purchase now go through update_linked_purchase.
SELECT throws_ok($$UPDATE public.transactions SET description = 'purchase 31 by accounting', remarks = 'accounting note' WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'subsidy_purchase_rpc_required', 'T4 + PR5c: 会計 cannot edit description and remarks directly');
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000003","role":"authenticated"}', true);
SELECT throws_ok($$DELETE FROM public.transactions WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'transactions: linked subsidy transaction cannot be deleted', 'T3: admin cannot delete a linked purchase');
SELECT throws_ok($$UPDATE public.transactions SET amount = -900 WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'transactions: linked subsidy transaction must be changed through its RPC', 'T4: admin cannot change amount');
SELECT throws_ok($$UPDATE public.transactions SET transaction_kind = 'income' WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'transactions: linked subsidy transaction must be changed through its RPC', 'T4: admin cannot change kind');
SELECT throws_ok($$UPDATE public.transactions SET accounting_group_id = 'f9040200-0000-4000-8000-000000000002' WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'transactions: linked subsidy transaction must be changed through its RPC', 'T4: admin cannot change group');
SELECT throws_ok($$UPDATE public.transactions SET fiscal_year_id = 2090 WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'transactions: linked subsidy transaction must be changed through its RPC', 'T4: admin cannot change fiscal_year_id');
SELECT throws_ok($$UPDATE public.transactions SET date = DATE '2091-06-01' WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'transactions: linked subsidy transaction must be changed through its RPC', 'T4: admin cannot change date');
SELECT throws_ok($$UPDATE public.transactions SET receipt_url = 'x/r.jpg' WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'transactions: linked subsidy transaction must be changed through its RPC', 'T4: admin cannot change receipt_url');
SELECT throws_ok($$UPDATE public.transactions SET deleted_at = now() WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'transactions: linked subsidy transaction must be changed through its RPC', 'T4: admin cannot soft-delete');
-- PR5c: description/remarks of a linked purchase now go through update_linked_purchase.
SELECT throws_ok($$UPDATE public.transactions SET description = 'purchase 31 by admin', remarks = 'admin note' WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'subsidy_purchase_rpc_required', 'T4 + PR5c: admin cannot edit description and remarks directly');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Approval on linked rows (unlocked), and T5 for grants
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000002","role":"authenticated"}', true);
-- PR5c: linked purchase decisions go through decide_linked_purchase
-- (covered by subsidy_purchase_rpc.test.sql); the direct path is closed.
SELECT throws_ok(
  $$UPDATE public.transactions SET approval_status = 'approved', approved_by = auth.uid(), approved_at = now()
    WHERE id = 'f9040500-0000-4000-8000-000000000031'$$,
  '42501', 'subsidy_purchase_rpc_required',
  'PR5c: 会計 cannot approve another user''s linked purchase directly'
);
SELECT is((SELECT approval_status::text FROM public.transactions WHERE id = 'f9040500-0000-4000-8000-000000000031'), 'pending', 'the refused direct approval leaves the purchase pending');
SELECT throws_ok(
  $$UPDATE public.transactions SET approval_status = 'approved', approved_by = auth.uid(), approved_at = now()
    WHERE id = 'f9040500-0000-4000-8000-000000000032'$$,
  '42501', 'transactions: protected column changed',
  '会計 still cannot approve their own linked purchase (existing guard)'
);
-- PR7c: the earlier grant guard now raises its stable key first. T5 itself
-- is retained and re-checked behind that guard in
-- subsidy_grant_write_guards.test.sql.
SELECT throws_ok(
  $$UPDATE public.transactions SET approval_status = 'received', approved_by = auth.uid(), approved_at = now()
    WHERE id = 'f9040500-0000-4000-8000-000000000033'$$,
  '42501', 'subsidy_grant_rpc_required_for_write',
  'T5 + PR7c: 会計 cannot change the approval status of a grant'
);
SELECT lives_ok($$UPDATE public.transactions SET remarks = 'grant note' WHERE id = 'f9040500-0000-4000-8000-000000000033'$$,
  'T5: 会計 may still edit grant remarks');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- T6 / T7: locked items (filing_locked, paid, received grant)
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000003","role":"authenticated"}', true);
SELECT throws_ok($$UPDATE public.transactions SET amount = -700 WHERE id = 'f9040500-0000-4000-8000-000000000034'$$,
  '42501', NULL, 'T6: admin cannot change the amount of a purchase on a filed item');
SELECT throws_ok($$DELETE FROM public.transactions WHERE id = 'f9040500-0000-4000-8000-000000000034'$$,
  '42501', NULL, 'T6: admin cannot delete a purchase on a filed item');
RESET ROLE;
SELECT throws_ok($$UPDATE public.transactions SET amount = -700 WHERE id = 'f9040500-0000-4000-8000-000000000034'$$,
  '42501', 'transactions: linked subsidy transaction is locked', 'T6: owner cannot change the amount on a filed item');
SELECT throws_ok($$DELETE FROM public.transactions WHERE id = 'f9040500-0000-4000-8000-000000000034'$$,
  '42501', 'transactions: linked subsidy transaction is locked', 'T6: owner cannot delete on a filed item');
SELECT throws_ok($$UPDATE public.transactions SET approval_status = 'rejected' WHERE id = 'f9040500-0000-4000-8000-000000000035'$$,
  '42501', 'transactions: linked subsidy transaction is locked', 'T7: owner cannot reject a purchase on a filed item');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000002","role":"authenticated"}', true);
-- PR5c: reimbursement is decide_linked_purchase(refund); the direct API path
-- is closed. T7's exception itself is retained and is re-checked below
-- through a trusted (owner) write.
SELECT throws_ok($$UPDATE public.transactions SET approval_status = 'refunded' WHERE id = 'f9040500-0000-4000-8000-000000000034'$$,
  '42501', 'subsidy_purchase_rpc_required', 'PR5c: 会計 cannot reimburse a purchase on a filed item directly');
SELECT throws_ok(
  $$UPDATE public.transactions SET approval_status = 'rejected', approved_by = auth.uid(), approved_at = now()
    WHERE id = 'f9040500-0000-4000-8000-000000000035'$$,
  '42501', 'transactions: linked subsidy transaction is locked', 'T7: 会計 cannot reject a purchase on a filed item'
);
-- PR5c: remarks of a linked purchase are no longer a direct write.
SELECT throws_ok($$UPDATE public.transactions SET remarks = 'filed note' WHERE id = 'f9040500-0000-4000-8000-000000000035'$$,
  '42501', 'subsidy_purchase_rpc_required', 'PR5c: remarks of a purchase on a filed item cannot be changed directly');

SELECT throws_ok($$UPDATE public.transactions SET amount = -700 WHERE id = 'f9040500-0000-4000-8000-000000000036'$$,
  '42501', NULL, 'T6: 会計 cannot change the amount on a paid item');
-- PR5c: reimbursement is decide_linked_purchase(refund); the direct API path
-- is closed. T7's exception itself is retained and is re-checked below
-- through a trusted (owner) write.
SELECT throws_ok($$UPDATE public.transactions SET approval_status = 'refunded' WHERE id = 'f9040500-0000-4000-8000-000000000036'$$,
  '42501', 'subsidy_purchase_rpc_required', 'PR5c: 会計 cannot reimburse a purchase on a paid item directly');
SELECT throws_ok(
  $$UPDATE public.transactions SET approval_status = 'rejected', approved_by = auth.uid(), approved_at = now()
    WHERE id = 'f9040500-0000-4000-8000-000000000037'$$,
  '42501', 'transactions: linked subsidy transaction is locked', 'T7: 会計 cannot reject a purchase on a paid item'
);

-- PR5c: reimbursement is decide_linked_purchase(refund); the direct API path
-- is closed. T7's exception itself is retained and is re-checked below
-- through a trusted (owner) write.
SELECT throws_ok($$UPDATE public.transactions SET approval_status = 'refunded' WHERE id = 'f9040500-0000-4000-8000-000000000039'$$,
  '42501', 'subsidy_purchase_rpc_required', 'PR5c: 会計 cannot reimburse a purchase on an item with a received grant directly');
SELECT throws_ok(
  $$UPDATE public.transactions SET approval_status = 'rejected', approved_by = auth.uid(), approved_at = now()
    WHERE id = 'f9040500-0000-4000-8000-000000000040'$$,
  '42501', 'transactions: linked subsidy transaction is locked', 'T7: 会計 cannot reject a purchase on an item with a received grant'
);
RESET ROLE;
-- T7 reimbursement exception, retained for trusted writers (the refund RPC
-- runs as the owner): approved -> refunded still passes on locked items.
SELECT lives_ok($$UPDATE public.transactions SET approval_status = 'refunded' WHERE id = 'f9040500-0000-4000-8000-000000000034'$$,
  'T7: a trusted writer may still reimburse a purchase on a filed item');
SELECT lives_ok($$UPDATE public.transactions SET approval_status = 'refunded' WHERE id = 'f9040500-0000-4000-8000-000000000036'$$,
  'T7: a trusted writer may still reimburse a purchase on a paid item');
SELECT lives_ok($$UPDATE public.transactions SET approval_status = 'refunded' WHERE id = 'f9040500-0000-4000-8000-000000000039'$$,
  'T7: a trusted writer may still reimburse a purchase on an item with a received grant');
SELECT throws_ok($$UPDATE public.transactions SET amount = -700 WHERE id = 'f9040500-0000-4000-8000-000000000036'$$,
  '42501', 'transactions: linked subsidy transaction is locked', 'T6: owner cannot change the amount on a paid item');
SELECT throws_ok($$DELETE FROM public.transactions WHERE id = 'f9040500-0000-4000-8000-000000000037'$$,
  '42501', 'transactions: linked subsidy transaction is locked', 'T6: owner cannot delete on a paid item');
SELECT throws_ok($$UPDATE public.transactions SET amount = -700 WHERE id = 'f9040500-0000-4000-8000-000000000040'$$,
  '42501', 'transactions: linked subsidy transaction is locked', 'T6: owner cannot change the amount on an item with a received grant');
SELECT throws_ok($$UPDATE public.transactions SET amount = 400 WHERE id = 'f9040500-0000-4000-8000-000000000038'$$,
  '42501', 'subsidy_grant_received_immutable', 'T6: owner cannot change the amount of a received grant');

-- ---------------------------------------------------------------------------
-- Unlinked transactions keep their behaviour
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT lives_ok($$UPDATE public.transactions SET amount = -150, description = 'edited 41' WHERE id = 'f9040500-0000-4000-8000-000000000041'$$,
  'unlinked: member may edit their own pending transaction');
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT lives_ok(
  $$UPDATE public.transactions SET approval_status = 'approved', approved_by = auth.uid(), approved_at = now()
    WHERE id = 'f9040500-0000-4000-8000-000000000042'$$,
  'unlinked: 会計 may approve another user''s transaction'
);
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000003","role":"authenticated"}', true);
SELECT lives_ok($$DELETE FROM public.transactions WHERE id = 'f9040500-0000-4000-8000-000000000043'$$,
  'unlinked: admin may hard-delete a transaction');
RESET ROLE;
SELECT is(
  (SELECT count(*) FROM public.transactions WHERE id = 'f9040500-0000-4000-8000-000000000043'),
  0::bigint,
  'unlinked: the admin delete is persisted'
);

-- ---------------------------------------------------------------------------
-- Deferred invariants (owner writes, checked at SET CONSTRAINTS IMMEDIATE)
-- ---------------------------------------------------------------------------
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, approval_status, created_by, transaction_kind, transfer_id, subsidy_item_id
)
SELECT v.id::uuid, DATE '2091-07-01', v.amount, v.description, v.group_id::uuid, 2091,
  (SELECT id FROM public.financial_accounts WHERE name = '金庫' LIMIT 1),
  'pending', 'f9040000-0000-4000-8000-000000000001', v.kind, v.transfer_id::uuid, v.subsidy_item_id::uuid
FROM (VALUES
  ('f9040500-0000-4000-8000-000000000061', 1000, 'income 61', 'f9040200-0000-4000-8000-000000000001', 'income', NULL, NULL),
  ('f9040500-0000-4000-8000-000000000062', -1000, 'transfer 62', 'f9040200-0000-4000-8000-000000000001', 'transfer', 'f9040500-0000-4000-8000-000000000062', NULL),
  ('f9040500-0000-4000-8000-000000000063', -1000, 'expense 63', 'f9040200-0000-4000-8000-000000000001', 'expense', NULL, NULL),
  ('f9040500-0000-4000-8000-000000000064', 500, 'income 64', 'f9040200-0000-4000-8000-000000000001', 'income', NULL, NULL),
  ('f9040500-0000-4000-8000-000000000065', -1000, 'legacy fk 65', 'f9040200-0000-4000-8000-000000000001', 'expense', NULL, 'f9040400-0000-4000-8000-000000000021')
) AS v(id, amount, description, group_id, kind, transfer_id, subsidy_item_id);

SELECT throws_ok(
  $$INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
    VALUES ('f9040400-0000-4000-8000-000000000012', 'f9040500-0000-4000-8000-000000000061', 'purchase', 500, 'f9040000-0000-4000-8000-000000000002');
    SET CONSTRAINTS ALL IMMEDIATE$$,
  '23514', 'subsidy_item_links: link role does not match the transaction', 'I2: purchase link on an income transaction'
);
SELECT throws_ok(
  $$INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
    VALUES ('f9040400-0000-4000-8000-000000000012', 'f9040500-0000-4000-8000-000000000062', 'purchase', 500, 'f9040000-0000-4000-8000-000000000002');
    SET CONSTRAINTS ALL IMMEDIATE$$,
  '23514', 'subsidy_item_links: transfers cannot be linked', 'I1: link on a transfer'
);
SELECT throws_ok(
  $$INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
    VALUES ('f9040400-0000-4000-8000-000000000012', 'f9040500-0000-4000-8000-000000000063', 'purchase', 1001, 'f9040000-0000-4000-8000-000000000002');
    SET CONSTRAINTS ALL IMMEDIATE$$,
  '23514', 'subsidy_item_links: allocations do not match the transaction amount', 'I3: purchase allocations above |amount|'
);
SELECT throws_ok(
  $$INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
    VALUES ('f9040400-0000-4000-8000-000000000012', 'f9040500-0000-4000-8000-000000000064', 'grant', 400, 'f9040000-0000-4000-8000-000000000002');
    SET CONSTRAINTS ALL IMMEDIATE$$,
  '23514', 'subsidy_item_links: allocations do not match the transaction amount', 'I3: grant allocation different from amount'
);
SELECT throws_ok(
  $$INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
    VALUES ('f9040400-0000-4000-8000-000000000017', 'f9040500-0000-4000-8000-000000000063', 'purchase', 500, 'f9040000-0000-4000-8000-000000000002');
    SET CONSTRAINTS ALL IMMEDIATE$$,
  '23514', 'subsidy_item_links: item and transaction groups differ', 'I4: item in another group'
);
SELECT throws_ok(
  $$INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
    VALUES ('f9040400-0000-4000-8000-000000000012', 'f9040500-0000-4000-8000-000000000065', 'purchase', 500, 'f9040000-0000-4000-8000-000000000002');
    SET CONSTRAINTS ALL IMMEDIATE$$,
  '23514', 'subsidy_item_links: linked transaction has a legacy subsidy reference', 'I5: transaction with a legacy subsidy_item_id'
);
SELECT throws_ok(
  $$INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
    VALUES ('f9040400-0000-4000-8000-000000000021', 'f9040500-0000-4000-8000-000000000063', 'purchase', 500, 'f9040000-0000-4000-8000-000000000002');
    SET CONSTRAINTS ALL IMMEDIATE$$,
  '23514', 'subsidy_item_links: item is not in linked ledger mode', 'I6: link to a legacy item'
);
SELECT throws_ok(
  $$INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
    VALUES ('f9040400-0000-4000-8000-000000000018', 'f9040500-0000-4000-8000-000000000063', 'purchase', 500, 'f9040000-0000-4000-8000-000000000002');
    SET CONSTRAINTS ALL IMMEDIATE$$,
  '23514', 'subsidy_item_links: item must be live and in linked ledger mode', 'link to a soft-deleted item'
);
SELECT throws_ok(
  $$INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by) VALUES
      ('f9040400-0000-4000-8000-000000000011', 'f9040500-0000-4000-8000-000000000063', 'purchase', 500, 'f9040000-0000-4000-8000-000000000002'),
      ('f9040400-0000-4000-8000-000000000012', 'f9040500-0000-4000-8000-000000000063', 'grant', 500, 'f9040000-0000-4000-8000-000000000002');
    SET CONSTRAINTS ALL IMMEDIATE$$,
  '23514', 'subsidy_item_links: one transaction carries one role', 'mixed roles on one transaction'
);
SELECT throws_ok(
  $$UPDATE public.transactions SET amount = -900 WHERE id = 'f9040500-0000-4000-8000-000000000047';
    SET CONSTRAINTS ALL IMMEDIATE$$,
  '23514', 'subsidy_item_links: allocations do not match the transaction amount', 'changing a linked amount below the allocation sum'
);
SELECT throws_ok(
  $$UPDATE public.subsidy_items SET accounting_group_id = 'f9040200-0000-4000-8000-000000000002' WHERE id = 'f9040400-0000-4000-8000-000000000012';
    SET CONSTRAINTS ALL IMMEDIATE$$,
  '23514', 'subsidy_item_links: item and transaction groups differ', 'changing a linked item''s group (S7 via I4)'
);
SELECT throws_ok(
  $$UPDATE public.subsidy_item_links SET transaction_id = 'f9040500-0000-4000-8000-000000000063' WHERE id = 'f9040600-0000-4000-8000-000000000048';
    SET CONSTRAINTS ALL IMMEDIATE$$,
  '23514', 'subsidy_item_links: link identity is immutable', 'changing a link''s transaction_id'
);
SELECT throws_ok(
  $$UPDATE public.subsidy_item_links SET id = 'f9040600-0000-4000-8000-000000000099' WHERE id = 'f9040600-0000-4000-8000-000000000048';
    SET CONSTRAINTS ALL IMMEDIATE$$,
  '23514', 'subsidy_item_links: link identity is immutable', 'changing a link''s id'
);
SELECT throws_ok(
  $$UPDATE public.transactions SET subsidy_item_id = 'f9040400-0000-4000-8000-000000000021' WHERE id = 'f9040500-0000-4000-8000-000000000047';
    SET CONSTRAINTS ALL IMMEDIATE$$,
  '23514', 'subsidy_item_links: linked transaction has a legacy subsidy reference', 'I5: setting a legacy FK on a linked transaction'
);
SELECT lives_ok(
  $$INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
    VALUES ('f9040400-0000-4000-8000-000000000012', 'f9040500-0000-4000-8000-000000000064', 'grant', 500, 'f9040000-0000-4000-8000-000000000002');
    SET CONSTRAINTS ALL IMMEDIATE$$,
  'grant allocation equal to the amount passes'
);
SET CONSTRAINTS ALL DEFERRED;
SELECT lives_ok(
  $$INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
    VALUES ('f9040400-0000-4000-8000-000000000012', 'f9040500-0000-4000-8000-000000000061', 'purchase', 500, 'f9040000-0000-4000-8000-000000000002')$$,
  'an invalid link is accepted until the deferred check runs'
);
SELECT throws_ok($$SET CONSTRAINTS ALL IMMEDIATE$$, '23514', NULL, 'the deferred check rejects it at commit time');
DELETE FROM public.subsidy_item_links
WHERE subsidy_item_id = 'f9040400-0000-4000-8000-000000000012'
  AND transaction_id = 'f9040500-0000-4000-8000-000000000061';
SELECT lives_ok($$SET CONSTRAINTS ALL IMMEDIATE$$, 'removing the invalid link clears the pending violation');
SET CONSTRAINTS ALL DEFERRED;

-- Hard deletes are blocked by the foreign keys (soft delete keeps history).
SELECT throws_ok($$DELETE FROM public.transactions WHERE id = 'f9040500-0000-4000-8000-000000000047'$$,
  '23503', NULL, 'owner cannot hard-delete a linked transaction');
SELECT throws_ok($$DELETE FROM public.subsidy_items WHERE id = 'f9040400-0000-4000-8000-000000000011'$$,
  '23503', NULL, 'owner cannot hard-delete a linked item');

-- ---------------------------------------------------------------------------
-- delete_group_year_data
-- ---------------------------------------------------------------------------
INSERT INTO public.budgets (accounting_group_id, fiscal_year_id, amount) VALUES
  ('f9040200-0000-4000-8000-000000000003', 2091, 1000);
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT throws_ok($$SELECT public.delete_group_year_data('f9040200-0000-4000-8000-000000000001', 2091)$$,
  '23503', 'Group year has subsidy-linked transactions', '会計 cannot delete a current group year with links');
SELECT lives_ok($$SELECT public.delete_group_year_data('f9040200-0000-4000-8000-000000000003', 2091)$$,
  '会計 still deletes a current group year without links');
SELECT is(
  (SELECT count(*) FROM public.transactions WHERE accounting_group_id = 'f9040200-0000-4000-8000-000000000003' AND fiscal_year_id = 2091)
  + (SELECT count(*) FROM public.budgets WHERE accounting_group_id = 'f9040200-0000-4000-8000-000000000003' AND fiscal_year_id = 2091),
  0::bigint,
  'the unlinked group year is deleted as before'
);
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000003","role":"authenticated"}', true);
SELECT throws_ok($$SELECT public.delete_group_year_data('f9040200-0000-4000-8000-000000000001', 2090)$$,
  '23503', 'Group year has subsidy-linked transactions', 'admin cannot delete a past group year with links');
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000004","role":"authenticated"}', true);
SELECT throws_ok($$SELECT public.delete_group_year_data('f9040200-0000-4000-8000-000000000003', 2091)$$,
  '42501', 'Tier 7 users cannot perform financial or administrative mutations', 'Tier 7 guard is preserved');
RESET ROLE;
SELECT is(
  (SELECT count(*) FROM public.transactions WHERE accounting_group_id = 'f9040200-0000-4000-8000-000000000001' AND fiscal_year_id IN (2090, 2091)),
  (SELECT count(*) FROM public.transactions WHERE id::text LIKE 'f9040500-%' AND accounting_group_id = 'f9040200-0000-4000-8000-000000000001'),
  'refused deletions left the linked group untouched'
);

SELECT * FROM finish();
ROLLBACK;
