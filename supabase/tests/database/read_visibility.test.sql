BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT no_plan();

-- Users: regular readers, each Tier 7 spelling, and retained-role combinations.
INSERT INTO auth.users (id, email) VALUES
  ('c1000000-0000-4000-8000-000000000001', 'visibility-admin@example.test'),
  ('c1000000-0000-4000-8000-000000000002', 'visibility-accounting@example.test'),
  ('c1000000-0000-4000-8000-000000000003', 'visibility-chair@example.test'),
  ('c1000000-0000-4000-8000-000000000004', 'visibility-vice@example.test'),
  ('c1000000-0000-4000-8000-000000000005', 'visibility-linked@example.test'),
  ('c1000000-0000-4000-8000-000000000006', 'visibility-general@example.test'),
  ('c1000000-0000-4000-8000-000000000007', 'visibility-former@example.test'),
  ('c1000000-0000-4000-8000-000000000008', 'visibility-provisional@example.test'),
  ('c1000000-0000-4000-8000-000000000009', 'visibility-ob@example.test'),
  ('c1000000-0000-4000-8000-000000000010', 'visibility-og@example.test'),
  ('c1000000-0000-4000-8000-000000000011', 'visibility-alumni@example.test'),
  ('c1000000-0000-4000-8000-000000000012', 'visibility-tier7-admin@example.test'),
  ('c1000000-0000-4000-8000-000000000013', 'visibility-tier7-accounting@example.test'),
  ('c1000000-0000-4000-8000-000000000014', 'visibility-tier7-linked@example.test'),
  ('c1000000-0000-4000-8000-000000000015', 'visibility-pending@example.test'),
  ('c1000000-0000-4000-8000-000000000016', 'visibility-pending-admin@example.test');
INSERT INTO public.profiles (id, name, student_number, grade, deleted_at)
SELECT u.id, 'Visibility ' || u.id::text, '9988' || right(u.id::text, 4), 1,
  CASE WHEN u.id = 'c1000000-0000-4000-8000-000000000016' THEN now() ELSE NULL END
FROM auth.users AS u
WHERE u.id::text LIKE 'c1000000-0000-4000-8000-%'
ON CONFLICT (id) DO NOTHING;

-- accounting_groups_single_club allows one club row: park the seeded club group
-- so this fixture owns the slot (rolled back with the rest of the test).
UPDATE public.accounting_groups SET type = 'general' WHERE type = 'club';
INSERT INTO public.accounting_groups (id, name, type) VALUES
  ('c2000000-0000-4000-8000-000000000001', 'Visibility open', 'general'),
  ('c2000000-0000-4000-8000-000000000002', 'Visibility untyped', NULL),
  ('c2000000-0000-4000-8000-000000000003', 'Visibility team', 'team'),
  ('c2000000-0000-4000-8000-000000000004', 'Visibility unlinked team', 'team'),
  ('c2000000-0000-4000-8000-000000000005', 'Visibility club', 'club');
INSERT INTO public.fiscal_years (year, start_date, end_date)
VALUES (2099, DATE '2099-04-01', DATE '2100-03-31');
INSERT INTO public.financial_accounts (id, name, type)
VALUES ('c6000000-0000-4000-8000-000000000001', 'Visibility wallet', 'other');
INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('c3000000-0000-4000-8000-000000000001', 'Visibility Admin', 'admin', NULL),
  ('c3000000-0000-4000-8000-000000000002', '会計', 'accounting', NULL),
  ('c3000000-0000-4000-8000-000000000003', '部長', 'general', NULL),
  ('c3000000-0000-4000-8000-000000000004', '副部長', 'general', NULL),
  ('c3000000-0000-4000-8000-000000000005', 'Visibility Team Member', 'general', 'c2000000-0000-4000-8000-000000000003'),
  ('c3000000-0000-4000-8000-000000000006', '仮部員', 'general', NULL),
  ('c3000000-0000-4000-8000-000000000007', 'OB', 'admin', NULL),
  ('c3000000-0000-4000-8000-000000000008', 'OG', 'accounting', NULL),
  ('c3000000-0000-4000-8000-000000000009', 'OB・OG', 'general', 'c2000000-0000-4000-8000-000000000003');
INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('c1000000-0000-4000-8000-000000000001', 'c3000000-0000-4000-8000-000000000001'),
  ('c1000000-0000-4000-8000-000000000002', 'c3000000-0000-4000-8000-000000000002'),
  ('c1000000-0000-4000-8000-000000000003', 'c3000000-0000-4000-8000-000000000003'),
  ('c1000000-0000-4000-8000-000000000004', 'c3000000-0000-4000-8000-000000000004'),
  ('c1000000-0000-4000-8000-000000000005', 'c3000000-0000-4000-8000-000000000005'),
  ('c1000000-0000-4000-8000-000000000008', 'c3000000-0000-4000-8000-000000000006'),
  ('c1000000-0000-4000-8000-000000000009', 'c3000000-0000-4000-8000-000000000007'),
  ('c1000000-0000-4000-8000-000000000010', 'c3000000-0000-4000-8000-000000000008'),
  ('c1000000-0000-4000-8000-000000000011', 'c3000000-0000-4000-8000-000000000009'),
  ('c1000000-0000-4000-8000-000000000012', 'c3000000-0000-4000-8000-000000000006'),
  ('c1000000-0000-4000-8000-000000000012', 'c3000000-0000-4000-8000-000000000001'),
  ('c1000000-0000-4000-8000-000000000013', 'c3000000-0000-4000-8000-000000000007'),
  ('c1000000-0000-4000-8000-000000000013', 'c3000000-0000-4000-8000-000000000002'),
  ('c1000000-0000-4000-8000-000000000014', 'c3000000-0000-4000-8000-000000000008'),
  ('c1000000-0000-4000-8000-000000000014', 'c3000000-0000-4000-8000-000000000005'),
  ('c1000000-0000-4000-8000-000000000016', 'c3000000-0000-4000-8000-000000000001');

INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, approval_status, created_by, receipt_url, transaction_kind
) VALUES
  ('c4000000-0000-4000-8000-000000000001', DATE '2099-05-01', -10, 'Visibility open', 'c2000000-0000-4000-8000-000000000001', 2099, 'c6000000-0000-4000-8000-000000000001', 'pending', 'c1000000-0000-4000-8000-000000000006', 'c400/open.jpg', 'expense'),
  ('c4000000-0000-4000-8000-000000000002', DATE '2099-05-02', -20, 'Visibility null', 'c2000000-0000-4000-8000-000000000002', 2099, 'c6000000-0000-4000-8000-000000000001', 'rejected', 'c1000000-0000-4000-8000-000000000006', 'c400/null.jpg', 'expense'),
  ('c4000000-0000-4000-8000-000000000003', DATE '2099-05-03', -30, 'Visibility linked', 'c2000000-0000-4000-8000-000000000003', 2099, 'c6000000-0000-4000-8000-000000000001', 'approved', 'c1000000-0000-4000-8000-000000000005', 'c400/linked.jpg', 'expense'),
  ('c4000000-0000-4000-8000-000000000004', DATE '2099-05-04', -40, 'Visibility restricted other', 'c2000000-0000-4000-8000-000000000003', 2099, 'c6000000-0000-4000-8000-000000000001', 'refunded', 'c1000000-0000-4000-8000-000000000001', 'c400/restricted.jpg', 'expense'),
  ('c4000000-0000-4000-8000-000000000005', DATE '2099-05-05', -50, 'Visibility unknown', 'c2000000-0000-4000-8000-000000000004', 2099, 'c6000000-0000-4000-8000-000000000001', 'pending', 'c1000000-0000-4000-8000-000000000001', 'c400/unknown.jpg', 'expense'),
  ('c4000000-0000-4000-8000-000000000006', DATE '2099-05-06', -60, 'Visibility club', 'c2000000-0000-4000-8000-000000000005', 2099, 'c6000000-0000-4000-8000-000000000001', 'accepted', 'c1000000-0000-4000-8000-000000000001', 'c400/club.jpg', 'expense'),
  ('c4000000-0000-4000-8000-000000000007', DATE '2099-05-07', -70, 'Visibility former own', 'c2000000-0000-4000-8000-000000000003', 2099, 'c6000000-0000-4000-8000-000000000001', 'refunded', 'c1000000-0000-4000-8000-000000000007', 'c400/former.jpg', 'expense'),
  ('c4000000-0000-4000-8000-000000000008', DATE '2099-05-08', -80, 'Visibility Tier 7 own', 'c2000000-0000-4000-8000-000000000004', 2099, 'c6000000-0000-4000-8000-000000000001', 'pending', 'c1000000-0000-4000-8000-000000000008', 'c400/tier7.jpg', 'expense'),
  ('c4000000-0000-4000-8000-000000000009', DATE '2099-05-09', -90, 'Visibility Tier 7 admin own', 'c2000000-0000-4000-8000-000000000001', 2099, 'c6000000-0000-4000-8000-000000000001', 'rejected', 'c1000000-0000-4000-8000-000000000012', 'c400/tier7-admin.jpg', 'expense'),
  ('c4000000-0000-4000-8000-000000000010', DATE '2099-05-10', -100, 'Visibility Tier 7 accounting own', 'c2000000-0000-4000-8000-000000000003', 2099, 'c6000000-0000-4000-8000-000000000001', 'approved', 'c1000000-0000-4000-8000-000000000013', 'c400/tier7-accounting.jpg', 'expense'),
  ('c4000000-0000-4000-8000-000000000011', DATE '2099-05-11', -110, 'Visibility Tier 7 linked own', 'c2000000-0000-4000-8000-000000000003', 2099, 'c6000000-0000-4000-8000-000000000001', 'pending', 'c1000000-0000-4000-8000-000000000014', 'c400/tier7-linked.jpg', 'expense'),
  ('c4000000-0000-4000-8000-000000000012', DATE '2099-05-12', -120, 'Visibility deleted', 'c2000000-0000-4000-8000-000000000001', 2099, 'c6000000-0000-4000-8000-000000000001', 'approved', 'c1000000-0000-4000-8000-000000000006', 'c400/deleted.jpg', 'expense');
UPDATE public.transactions SET deleted_at = now()
WHERE id = 'c4000000-0000-4000-8000-000000000012';

INSERT INTO public.subsidy_items (
  id, category, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, justification, status, evidence_url, receipt_url
) VALUES
  ('c5000000-0000-4000-8000-000000000001', 'activity', 'other', 'c2000000-0000-4000-8000-000000000001', 'c1000000-0000-4000-8000-000000000006', 2099, 'Visibility open subsidy', 10, 'Open justification', 'pending', 'c500/open-evidence.pdf', 'c500/open-receipt.pdf'),
  ('c5000000-0000-4000-8000-000000000002', 'activity', 'other', 'c2000000-0000-4000-8000-000000000002', 'c1000000-0000-4000-8000-000000000006', 2099, 'Visibility null subsidy', 20, 'Null justification', 'paid', 'c500/null-evidence.pdf', NULL),
  ('c5000000-0000-4000-8000-000000000003', 'activity', 'other', 'c2000000-0000-4000-8000-000000000003', 'c1000000-0000-4000-8000-000000000005', 2099, 'Visibility team subsidy', 30, 'Team justification', 'approved', 'c500/team-evidence.pdf', NULL),
  ('c5000000-0000-4000-8000-000000000004', 'activity', 'other', 'c2000000-0000-4000-8000-000000000003', 'c1000000-0000-4000-8000-000000000006', 2099, 'Visibility team outsider subsidy', 40, 'Team outsider justification', 'pending', NULL, NULL),
  ('c5000000-0000-4000-8000-000000000005', 'activity', 'other', 'c2000000-0000-4000-8000-000000000005', 'c1000000-0000-4000-8000-000000000006', 2099, 'Visibility club subsidy', 50, 'Club justification', 'rejected', NULL, NULL),
  ('c5000000-0000-4000-8000-000000000006', 'activity', 'other', 'c2000000-0000-4000-8000-000000000003', 'c1000000-0000-4000-8000-000000000007', 2099, 'Visibility former own subsidy', 60, 'Former justification', 'paid', NULL, NULL),
  ('c5000000-0000-4000-8000-000000000007', 'activity', 'other', 'c2000000-0000-4000-8000-000000000004', 'c1000000-0000-4000-8000-000000000008', 2099, 'Visibility Tier 7 own subsidy', 70, 'Tier 7 justification', 'pending', 'c500/tier7-evidence.pdf', 'c500/tier7-receipt.pdf'),
  ('c5000000-0000-4000-8000-000000000008', 'activity', 'other', 'c2000000-0000-4000-8000-000000000001', 'c1000000-0000-4000-8000-000000000006', 2099, 'Visibility deleted subsidy', 80, 'Deleted justification', 'paid', 'c500/deleted-evidence.pdf', NULL);
UPDATE public.subsidy_items SET deleted_at = now()
WHERE id = 'c5000000-0000-4000-8000-000000000008';
INSERT INTO public.budgets (accounting_group_id, fiscal_year_id, amount) VALUES
  ('c2000000-0000-4000-8000-000000000001', 2099, 1000),
  ('c2000000-0000-4000-8000-000000000003', 2099, 2000),
  ('c2000000-0000-4000-8000-000000000005', 2099, 3000);
INSERT INTO public.audit_logs (table_name, record_id, action, changed_by)
VALUES ('transactions', 'visibility-fixture', 'INSERT', 'c1000000-0000-4000-8000-000000000001');

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"c1000000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.transactions WHERE id::text LIKE 'c4000000-0000-4000-8000-%'), 12::bigint, 'admin retains all live transactions and existing deleted-row access');
SELECT is((SELECT count(*) FROM public.subsidy_items WHERE id::text LIKE 'c5000000-0000-4000-8000-%'), 8::bigint, 'admin retains all subsidy rows including deleted');

SELECT set_config('request.jwt.claims', '{"sub":"c1000000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.transactions WHERE id IN ('c4000000-0000-4000-8000-000000000001','c4000000-0000-4000-8000-000000000002','c4000000-0000-4000-8000-000000000003','c4000000-0000-4000-8000-000000000004','c4000000-0000-4000-8000-000000000005','c4000000-0000-4000-8000-000000000006','c4000000-0000-4000-8000-000000000007')), 7::bigint, 'accounting reads every live group and not deleted rows');
SELECT is((SELECT count(*) FROM public.subsidy_items WHERE id::text LIKE 'c5000000-0000-4000-8000-%'), 7::bigint, 'accounting reads every live subsidy and not deleted rows');

SELECT set_config('request.jwt.claims', '{"sub":"c1000000-0000-4000-8000-000000000003","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.transactions WHERE id IN ('c4000000-0000-4000-8000-000000000001','c4000000-0000-4000-8000-000000000003','c4000000-0000-4000-8000-000000000006')), 3::bigint, 'chair reads open and all club rows');
SELECT is((SELECT count(*) FROM public.subsidy_items WHERE id IN ('c5000000-0000-4000-8000-000000000001','c5000000-0000-4000-8000-000000000003','c5000000-0000-4000-8000-000000000005')), 3::bigint, 'chair reads full subsidy rows in readable groups');
SELECT set_config('request.jwt.claims', '{"sub":"c1000000-0000-4000-8000-000000000004","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.transactions WHERE id = 'c4000000-0000-4000-8000-000000000006'), 1::bigint, 'vice-chair reads club transactions');

SELECT set_config('request.jwt.claims', '{"sub":"c1000000-0000-4000-8000-000000000005","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.transactions WHERE id IN ('c4000000-0000-4000-8000-000000000001','c4000000-0000-4000-8000-000000000002','c4000000-0000-4000-8000-000000000003','c4000000-0000-4000-8000-000000000004','c4000000-0000-4000-8000-000000000007','c4000000-0000-4000-8000-000000000011')), 6::bigint, 'linked member reads open rows and all live rows in linked group');
SELECT is((SELECT count(*) FROM public.transactions WHERE id = 'c4000000-0000-4000-8000-000000000005'), 0::bigint, 'unlinked team group is restricted');
SELECT is((SELECT count(*) FROM public.subsidy_items WHERE id IN ('c5000000-0000-4000-8000-000000000001','c5000000-0000-4000-8000-000000000002','c5000000-0000-4000-8000-000000000003','c5000000-0000-4000-8000-000000000004','c5000000-0000-4000-8000-000000000006')), 5::bigint, 'linked member reads all full subsidy rows in readable groups');
RESET ROLE;
DELETE FROM public.user_roles
WHERE user_id = 'c1000000-0000-4000-8000-000000000005'
  AND role_id = 'c3000000-0000-4000-8000-000000000005';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"c1000000-0000-4000-8000-000000000005","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.transactions WHERE id = 'c4000000-0000-4000-8000-000000000003'), 1::bigint, 'removed member retains own live application');
SELECT is((SELECT count(*) FROM public.transactions WHERE id IN ('c4000000-0000-4000-8000-000000000004','c4000000-0000-4000-8000-000000000007')), 0::bigint, 'removed member loses peer access to former restricted group');

SELECT set_config('request.jwt.claims', '{"sub":"c1000000-0000-4000-8000-000000000006","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.transactions WHERE id IN ('c4000000-0000-4000-8000-000000000001','c4000000-0000-4000-8000-000000000002')), 2::bigint, 'general member reads all open rows including pending and rejected');
SELECT is((SELECT count(*) FROM public.transactions WHERE id IN ('c4000000-0000-4000-8000-000000000003','c4000000-0000-4000-8000-000000000004','c4000000-0000-4000-8000-000000000005','c4000000-0000-4000-8000-000000000006')), 0::bigint, 'general member cannot read other users in restricted or club groups');
SELECT is((SELECT count(*) FROM public.subsidy_items WHERE id IN ('c5000000-0000-4000-8000-000000000001','c5000000-0000-4000-8000-000000000002')), 2::bigint, 'general member reads all open subsidies and full columns');
SELECT is((SELECT count(*) FROM public.profiles WHERE id = 'c1000000-0000-4000-8000-000000000016'), 1::bigint, 'active directory includes historical profile rows');
SELECT is((SELECT count(*) FROM public.user_roles WHERE user_id = 'c1000000-0000-4000-8000-000000000002'), 1::bigint, 'active member reads peer role assignments');
SELECT is((SELECT count(*) FROM public.roles WHERE id = 'c3000000-0000-4000-8000-000000000007'), 1::bigint, 'active member reads role definitions');
SELECT is((SELECT count(*) FROM public.accounting_groups WHERE id = 'c2000000-0000-4000-8000-000000000004'), 0::bigint, 'general member cannot read unlinked restricted group metadata');

SELECT set_config('request.jwt.claims', '{"sub":"c1000000-0000-4000-8000-000000000007","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.transactions WHERE id = 'c4000000-0000-4000-8000-000000000007'), 1::bigint, 'former member retains own live transaction');
SELECT is((SELECT count(*) FROM public.transactions WHERE id = 'c4000000-0000-4000-8000-000000000003'), 0::bigint, 'former member loses other restricted-group transactions');
SELECT is((SELECT count(*) FROM public.subsidy_items WHERE id = 'c5000000-0000-4000-8000-000000000006'), 1::bigint, 'former member retains own live subsidy');
SELECT is((SELECT count(*) FROM public.accounting_groups WHERE id = 'c2000000-0000-4000-8000-000000000003'), 1::bigint, 'former member can read own referenced group metadata');
SELECT is((SELECT count(*) FROM public.budgets WHERE accounting_group_id = 'c2000000-0000-4000-8000-000000000003'), 0::bigint, 'own-history exception does not expose former group budget');

SELECT set_config('request.jwt.claims', '{"sub":"c1000000-0000-4000-8000-000000000008","role":"authenticated"}', true);
SELECT ok(public.is_tier7(), '仮部員 is Tier 7');
SELECT is((SELECT count(*) FROM public.transactions WHERE id::text LIKE 'c4000000-0000-4000-8000-%'), 1::bigint, '仮部員 reads only own live transaction');
SELECT is((SELECT count(*) FROM public.subsidy_items WHERE id::text LIKE 'c5000000-0000-4000-8000-%'), 1::bigint, '仮部員 reads only own live subsidy');
SELECT is((SELECT count(*) FROM public.profiles WHERE id::text LIKE 'c1000000-0000-4000-8000-%'), 1::bigint, '仮部員 sees only own profile');
SELECT is((SELECT count(*) FROM public.user_roles WHERE user_id::text LIKE 'c1000000-0000-4000-8000-%'), 1::bigint, '仮部員 sees only own role assignments');
SELECT is((SELECT count(*) FROM public.roles WHERE id = 'c3000000-0000-4000-8000-000000000006'), 1::bigint, '仮部員 sees its assigned role definition');
SELECT is((SELECT count(*) FROM public.roles WHERE id = 'c3000000-0000-4000-8000-000000000001'), 0::bigint, '仮部員 cannot inspect an unassigned admin definition');
SELECT is((SELECT count(*) FROM public.accounting_groups WHERE id = 'c2000000-0000-4000-8000-000000000004'), 1::bigint, 'Tier 7 sees metadata for own former-group application');
SELECT is((SELECT count(*) FROM public.accounting_groups WHERE id = 'c2000000-0000-4000-8000-000000000001'), 0::bigint, 'Tier 7 cannot read unrelated group metadata');
SELECT is((SELECT count(*) FROM public.budgets WHERE fiscal_year_id = 2099), 0::bigint, 'Tier 7 cannot read budgets');
SELECT is((SELECT count(*) FROM public.fiscal_years WHERE year = 2099), 1::bigint, 'Tier 7 may read fiscal-year metadata');
SELECT is((SELECT count(*) FROM public.financial_accounts WHERE name = 'Visibility wallet'), 0::bigint, 'Tier 7 cannot read financial accounts');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE record_id = 'visibility-fixture'), 0::bigint, 'Tier 7 cannot read audit logs');
SELECT throws_ok($$SELECT public.get_budget_usage(2099)$$, '42501', NULL, 'Tier 7 cannot call budget aggregate RPC');
SELECT throws_ok($$INSERT INTO public.transactions (date, amount, description, accounting_group_id, created_by) VALUES (DATE '2099-06-01', -1, 'blocked Tier 7', 'c2000000-0000-4000-8000-000000000001', auth.uid())$$, '42501', NULL, 'Tier 7 cannot insert transactions');
SELECT throws_ok($$INSERT INTO public.subsidy_items (category, expense_type, accounting_group_id, applicant_id, fiscal_year_id, name, requested_amount, justification) VALUES ('activity', 'other', 'c2000000-0000-4000-8000-000000000001', auth.uid(), 2099, 'blocked Tier 7', 1, 'blocked')$$, '42501', NULL, 'Tier 7 cannot insert subsidies');
WITH changed AS (UPDATE public.transactions SET remarks = 'blocked' WHERE id = 'c4000000-0000-4000-8000-000000000008' RETURNING id)
SELECT is((SELECT count(*) FROM changed), 0::bigint, 'Tier 7 cannot update own pending transaction');
WITH changed AS (UPDATE public.subsidy_items SET remarks = 'blocked' WHERE id = 'c5000000-0000-4000-8000-000000000007' RETURNING id)
SELECT is((SELECT count(*) FROM changed), 0::bigint, 'Tier 7 cannot update own pending subsidy');
WITH changed AS (DELETE FROM public.subsidy_items WHERE id = 'c5000000-0000-4000-8000-000000000007' RETURNING id)
SELECT is((SELECT count(*) FROM changed), 0::bigint, 'Tier 7 cannot delete own pending subsidy');
WITH removed AS (DELETE FROM public.user_roles WHERE user_id = auth.uid() RETURNING id)
SELECT is((SELECT count(*) FROM removed), 0::bigint, 'Tier 7 cannot remove its restriction role');
SELECT is((SELECT count(*) FROM public.user_roles WHERE user_id = auth.uid()), 1::bigint, 'Tier 7 assignment remains after denied delete');
SELECT throws_ok($$SELECT public.create_transfer(DATE '2099-06-01', 10, (SELECT id FROM public.financial_accounts WHERE name = '金庫'), (SELECT id FROM public.financial_accounts WHERE name = '銀行口座'), 'blocked')$$, '42501', NULL, 'Tier 7 definer transfer RPC is denied');
SELECT throws_ok($$SELECT public.soft_delete_subsidy_item('c5000000-0000-4000-8000-000000000007')$$, '42501', NULL, 'Tier 7 soft-delete subsidy RPC is denied');
SELECT throws_ok($$SELECT public.update_own_subsidy_item('c5000000-0000-4000-8000-000000000007', 'approved', '{}'::jsonb)$$, '42501', NULL, 'Tier 7 own-row subsidy RPC is denied');
SELECT throws_ok($$SELECT public.initialize_member('c1000000-0000-4000-8000-000000000006', 'Blocked', '99880006', 1)$$, '42501', NULL, 'Tier 7 member initialization RPC is denied');
SELECT throws_ok($$SELECT public.update_member('c1000000-0000-4000-8000-000000000006', 'Blocked', '99880006', 1, ARRAY[]::uuid[])$$, '42501', NULL, 'Tier 7 member update RPC is denied');
SELECT throws_ok($$SELECT public.retire_member('c1000000-0000-4000-8000-000000000006')$$, '42501', NULL, 'Tier 7 retirement RPC is denied');
SELECT throws_ok($$SELECT public.soft_delete_member('c1000000-0000-4000-8000-000000000006')$$, '42501', NULL, 'Tier 7 member deletion RPC is denied');
SELECT throws_ok($$SELECT public.upsert_budget('c2000000-0000-4000-8000-000000000001', 1, 2099, 0)$$, '42501', NULL, 'Tier 7 budget RPC is denied');
SELECT throws_ok($$SELECT public.create_fiscal_year_budgets(2099, '[]'::jsonb)$$, '42501', NULL, 'Tier 7 bulk budget RPC is denied');
SELECT throws_ok($$SELECT public.toggle_accounting_group_active('c2000000-0000-4000-8000-000000000001', false)$$, '42501', NULL, 'Tier 7 group toggle RPC is denied');
SELECT throws_ok($$SELECT public.delete_group_year_data('c2000000-0000-4000-8000-000000000001', 2099)$$, '42501', NULL, 'Tier 7 group-year deletion RPC is denied');
SELECT throws_ok($$SELECT public.create_accounting_group('Blocked', 'team', 1, 1, 1)$$, '42501', NULL, 'Tier 7 group creation RPC is denied');
SELECT throws_ok($$SELECT public.audit_member_password_reset_request('c1000000-0000-4000-8000-000000000006')$$, '42501', NULL, 'Tier 7 password-reset audit RPC is denied');
SELECT set_config('request.jwt.claims', '{"sub":"c1000000-0000-4000-8000-000000000009","role":"authenticated"}', true);
SELECT ok(public.is_tier7(), 'OB is Tier 7 regardless of admin type');
SELECT set_config('request.jwt.claims', '{"sub":"c1000000-0000-4000-8000-000000000010","role":"authenticated"}', true);
SELECT ok(public.is_tier7(), 'OG is Tier 7 regardless of accounting type');
SELECT set_config('request.jwt.claims', '{"sub":"c1000000-0000-4000-8000-000000000011","role":"authenticated"}', true);
SELECT ok(public.is_tier7(), 'OB・OG is Tier 7');

SELECT set_config('request.jwt.claims', '{"sub":"c1000000-0000-4000-8000-000000000012","role":"authenticated"}', true);
SELECT ok(public.is_tier7() AND NOT public.is_admin(), 'Tier 7 overrides a combined admin assignment');
SELECT is((SELECT count(*) FROM public.transactions WHERE id IN ('c4000000-0000-4000-8000-000000000001','c4000000-0000-4000-8000-000000000009')), 1::bigint, 'Tier 7 plus admin sees only own live transaction');
SELECT is((SELECT count(*) FROM public.profiles WHERE id = 'c1000000-0000-4000-8000-000000000006'), 0::bigint, 'Tier 7 plus admin cannot inspect peer profiles');
SELECT set_config('request.jwt.claims', '{"sub":"c1000000-0000-4000-8000-000000000013","role":"authenticated"}', true);
SELECT ok(public.is_tier7() AND NOT public.is_accounting_or_admin(), 'Tier 7 overrides a combined accounting assignment');
SELECT is((SELECT count(*) FROM public.transactions WHERE id::text LIKE 'c4000000-0000-4000-8000-%'), 1::bigint, 'Tier 7 plus accounting sees only own live row');
SELECT set_config('request.jwt.claims', '{"sub":"c1000000-0000-4000-8000-000000000014","role":"authenticated"}', true);
SELECT ok(public.is_tier7() AND NOT public.can_read_group('c2000000-0000-4000-8000-000000000003'), 'Tier 7 overrides a linked-group role');
SELECT is((SELECT count(*) FROM public.transactions WHERE id::text LIKE 'c4000000-0000-4000-8000-%'), 1::bigint, 'Tier 7 plus linked role sees only own live row');

SELECT set_config('request.jwt.claims', '{"sub":"c1000000-0000-4000-8000-000000000015","role":"authenticated","app_metadata":{"must_change_password":true,"temp_password_expires_at":"2999-01-01T00:00:00Z"}}', true);
SELECT is((SELECT count(*) FROM public.transactions WHERE id::text LIKE 'c4000000-0000-4000-8000-%'), 0::bigint, 'pending-password general user cannot read transactions');
SELECT is((SELECT count(*) FROM public.profiles WHERE id::text LIKE 'c1000000-0000-4000-8000-%'), 0::bigint, 'pending-password user cannot read profiles');
SELECT set_config('request.jwt.claims', '{"sub":"c1000000-0000-4000-8000-000000000016","role":"authenticated","app_metadata":{"must_change_password":true,"temp_password_expires_at":"2999-01-01T00:00:00Z"}}', true);
SELECT is((SELECT count(*) FROM public.transactions WHERE id::text LIKE 'c4000000-0000-4000-8000-%'), 0::bigint, 'pending-password admin cannot read through admin policy');

SELECT set_config('request.jwt.claims', '{"sub":"c1000000-0000-4000-8000-000000000006","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.get_budget_usage(2099) WHERE accounting_group_id = 'c2000000-0000-4000-8000-000000000001'), 1::bigint, 'budget aggregate exposes visible open group');
SELECT is((SELECT count(*) FROM public.get_budget_usage(2099) WHERE accounting_group_id = 'c2000000-0000-4000-8000-000000000003'), 0::bigint, 'budget aggregate omits unreadable restricted group');
SELECT ok((SELECT reloptions @> ARRAY['security_invoker=on'] FROM pg_catalog.pg_class WHERE oid = 'public.v_ledger_transactions'::regclass), 'ledger view remains security invoker');
SELECT ok(NOT has_function_privilege('anon', 'public.can_read_receipt(text,text)', 'EXECUTE'), 'anon cannot call receipt authorization RPC');
SELECT ok(has_function_privilege('authenticated', 'public.can_read_receipt(text,text)', 'EXECUTE'), 'authenticated can call receipt authorization RPC');
SELECT ok(NOT has_function_privilege('anon', 'public.is_tier7()', 'EXECUTE'), 'anon cannot call visibility helpers');
SELECT set_config('request.jwt.claims', '{"sub":"c1000000-0000-4000-8000-000000000006","role":"authenticated"}', true);
SET LOCAL search_path = pg_catalog;
DO $search_path_check$
BEGIN
  IF NOT public.can_read_group('c2000000-0000-4000-8000-000000000001') THEN
    RAISE EXCEPTION 'visibility helper failed with pg_catalog-only caller search_path';
  END IF;
END;
$search_path_check$;
RESET search_path;

RESET ROLE;
SET LOCAL ROLE anon;
SELECT is((SELECT count(*) FROM public.transactions WHERE id::text LIKE 'c4000000-0000-4000-8000-%'), 0::bigint, 'anonymous callers cannot see authenticated financial rows');
RESET ROLE;
SELECT ok(NOT has_function_privilege('anon', 'public.get_budget_usage(integer)', 'EXECUTE'), 'anonymous callers cannot call budget aggregate RPC');
SELECT * FROM finish();
ROLLBACK;
