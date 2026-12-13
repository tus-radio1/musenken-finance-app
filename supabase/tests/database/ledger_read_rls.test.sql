-- pgTAP: Issue #252. The ledger read policies of transactions and
-- subsidy_items compare accounting_group_id against public.readable_group_ids()
-- (evaluated once per statement) instead of calling public.can_read_group()
-- for every row. This file proves the rewrite changes no visible row:
--   1. readable_group_ids() is a hardened SECURITY DEFINER function.
--   2. For every persona it agrees with can_read_group() on every group,
--      including each CASE branch (officer, club, general, untyped, linked team,
--      unlinked team) and the inactive / Tier 7 / pending-password gates.
--   3. The rows each persona reads from transactions, subsidy_items and
--      subsidy_item_links equal the rows the previous policy expressions
--      (written out literally below) allow.
--   4. The rewritten policies keep their name, kind, command and roles.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT plan(111);

-- Personas:
--   01 admin, 02 会計, 03 部長, 04 副部長, 05 team A member, 06 team B member,
--   07 member of both teams, 08 member without roles, 09 soft-deleted team A
--   member, 10 soft-deleted admin, 11 Tier 7 (仮部員) with a team A role,
--   12 Tier 7 + admin, 13 pending-password member, 14 pending-password admin.
INSERT INTO auth.users (id, email) VALUES
  ('d7100000-0000-4000-8000-000000000001', 'ledger-read-01@example.test'),
  ('d7100000-0000-4000-8000-000000000002', 'ledger-read-02@example.test'),
  ('d7100000-0000-4000-8000-000000000003', 'ledger-read-03@example.test'),
  ('d7100000-0000-4000-8000-000000000004', 'ledger-read-04@example.test'),
  ('d7100000-0000-4000-8000-000000000005', 'ledger-read-05@example.test'),
  ('d7100000-0000-4000-8000-000000000006', 'ledger-read-06@example.test'),
  ('d7100000-0000-4000-8000-000000000007', 'ledger-read-07@example.test'),
  ('d7100000-0000-4000-8000-000000000008', 'ledger-read-08@example.test'),
  ('d7100000-0000-4000-8000-000000000009', 'ledger-read-09@example.test'),
  ('d7100000-0000-4000-8000-000000000010', 'ledger-read-10@example.test'),
  ('d7100000-0000-4000-8000-000000000011', 'ledger-read-11@example.test'),
  ('d7100000-0000-4000-8000-000000000012', 'ledger-read-12@example.test'),
  ('d7100000-0000-4000-8000-000000000013', 'ledger-read-13@example.test'),
  ('d7100000-0000-4000-8000-000000000014', 'ledger-read-14@example.test');
INSERT INTO public.profiles (id, name, student_number, grade, deleted_at)
SELECT u.id, 'Ledger read ' || right(u.id::text, 2), '9977' || right(u.id::text, 4), 1,
  CASE WHEN u.id IN ('d7100000-0000-4000-8000-000000000009', 'd7100000-0000-4000-8000-000000000010') THEN now() ELSE NULL END
FROM auth.users AS u
WHERE u.id::text LIKE 'd7100000-0000-4000-8000-%'
ON CONFLICT (id) DO NOTHING;

-- accounting_groups_single_club allows one club row: park the seeded club group
-- so this fixture owns the slot (rolled back with the rest of the test).
UPDATE public.accounting_groups SET type = 'general' WHERE type = 'club';
INSERT INTO public.accounting_groups (id, name, type) VALUES
  ('d7200000-0000-4000-8000-000000000001', 'Ledger read open', 'general'),
  ('d7200000-0000-4000-8000-000000000002', 'Ledger read untyped', NULL),
  ('d7200000-0000-4000-8000-000000000003', 'Ledger read team A', 'team'),
  ('d7200000-0000-4000-8000-000000000004', 'Ledger read team B', 'team'),
  ('d7200000-0000-4000-8000-000000000005', 'Ledger read club', 'club');
INSERT INTO public.fiscal_years (year, start_date, end_date) VALUES
  (2098, DATE '2098-04-01', DATE '2099-03-31'),
  (2099, DATE '2099-04-01', DATE '2100-03-31');
INSERT INTO public.financial_accounts (id, name, type)
VALUES ('d7600000-0000-4000-8000-000000000001', 'Ledger read wallet', 'other');
INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('d7300000-0000-4000-8000-000000000001', 'Ledger read Admin', 'admin', NULL),
  ('d7300000-0000-4000-8000-000000000002', '会計', 'accounting', NULL),
  ('d7300000-0000-4000-8000-000000000003', '部長', 'general', NULL),
  ('d7300000-0000-4000-8000-000000000004', '副部長', 'general', NULL),
  ('d7300000-0000-4000-8000-000000000005', 'Ledger read Team A', 'general', 'd7200000-0000-4000-8000-000000000003'),
  ('d7300000-0000-4000-8000-000000000006', 'Ledger read Team B', 'general', 'd7200000-0000-4000-8000-000000000004'),
  ('d7300000-0000-4000-8000-000000000007', '仮部員', 'general', NULL);
INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('d7100000-0000-4000-8000-000000000001', 'd7300000-0000-4000-8000-000000000001'),
  ('d7100000-0000-4000-8000-000000000002', 'd7300000-0000-4000-8000-000000000002'),
  ('d7100000-0000-4000-8000-000000000003', 'd7300000-0000-4000-8000-000000000003'),
  ('d7100000-0000-4000-8000-000000000004', 'd7300000-0000-4000-8000-000000000004'),
  ('d7100000-0000-4000-8000-000000000005', 'd7300000-0000-4000-8000-000000000005'),
  ('d7100000-0000-4000-8000-000000000006', 'd7300000-0000-4000-8000-000000000006'),
  ('d7100000-0000-4000-8000-000000000007', 'd7300000-0000-4000-8000-000000000005'),
  ('d7100000-0000-4000-8000-000000000007', 'd7300000-0000-4000-8000-000000000006'),
  ('d7100000-0000-4000-8000-000000000009', 'd7300000-0000-4000-8000-000000000005'),
  ('d7100000-0000-4000-8000-000000000010', 'd7300000-0000-4000-8000-000000000001'),
  ('d7100000-0000-4000-8000-000000000011', 'd7300000-0000-4000-8000-000000000007'),
  ('d7100000-0000-4000-8000-000000000011', 'd7300000-0000-4000-8000-000000000005'),
  ('d7100000-0000-4000-8000-000000000012', 'd7300000-0000-4000-8000-000000000007'),
  ('d7100000-0000-4000-8000-000000000012', 'd7300000-0000-4000-8000-000000000001'),
  ('d7100000-0000-4000-8000-000000000013', 'd7300000-0000-4000-8000-000000000005'),
  ('d7100000-0000-4000-8000-000000000014', 'd7300000-0000-4000-8000-000000000001');

-- Transactions: every group type, own rows inside and outside readable groups,
-- soft-deleted rows, a past fiscal year, and a row per special persona.
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, approval_status, created_by, transaction_kind
) VALUES
  ('d7400000-0000-4000-8000-000000000001', DATE '2099-05-01', -1000, 'Ledger read tx 01', 'd7200000-0000-4000-8000-000000000001', 2099, 'd7600000-0000-4000-8000-000000000001', 'pending', 'd7100000-0000-4000-8000-000000000001', 'expense'),
  ('d7400000-0000-4000-8000-000000000002', DATE '2099-05-02', -1000, 'Ledger read tx 02', 'd7200000-0000-4000-8000-000000000002', 2099, 'd7600000-0000-4000-8000-000000000001', 'pending', 'd7100000-0000-4000-8000-000000000008', 'expense'),
  ('d7400000-0000-4000-8000-000000000003', DATE '2099-05-03', -1000, 'Ledger read tx 03', 'd7200000-0000-4000-8000-000000000003', 2099, 'd7600000-0000-4000-8000-000000000001', 'pending', 'd7100000-0000-4000-8000-000000000005', 'expense'),
  ('d7400000-0000-4000-8000-000000000004', DATE '2099-05-04', -1000, 'Ledger read tx 04', 'd7200000-0000-4000-8000-000000000003', 2099, 'd7600000-0000-4000-8000-000000000001', 'pending', 'd7100000-0000-4000-8000-000000000001', 'expense'),
  ('d7400000-0000-4000-8000-000000000005', DATE '2099-05-05', -1000, 'Ledger read tx 05', 'd7200000-0000-4000-8000-000000000004', 2099, 'd7600000-0000-4000-8000-000000000001', 'pending', 'd7100000-0000-4000-8000-000000000006', 'expense'),
  ('d7400000-0000-4000-8000-000000000006', DATE '2099-05-06', -1000, 'Ledger read tx 06', 'd7200000-0000-4000-8000-000000000004', 2099, 'd7600000-0000-4000-8000-000000000001', 'pending', 'd7100000-0000-4000-8000-000000000001', 'expense'),
  ('d7400000-0000-4000-8000-000000000007', DATE '2099-05-07', -1000, 'Ledger read tx 07', 'd7200000-0000-4000-8000-000000000005', 2099, 'd7600000-0000-4000-8000-000000000001', 'pending', 'd7100000-0000-4000-8000-000000000001', 'expense'),
  ('d7400000-0000-4000-8000-000000000008', DATE '2099-05-08', -1000, 'Ledger read tx 08', 'd7200000-0000-4000-8000-000000000005', 2099, 'd7600000-0000-4000-8000-000000000001', 'pending', 'd7100000-0000-4000-8000-000000000005', 'expense'),
  ('d7400000-0000-4000-8000-000000000009', DATE '2099-05-09', -1000, 'Ledger read tx 09', 'd7200000-0000-4000-8000-000000000003', 2099, 'd7600000-0000-4000-8000-000000000001', 'pending', 'd7100000-0000-4000-8000-000000000001', 'expense'),
  ('d7400000-0000-4000-8000-000000000010', DATE '2099-05-10', -1000, 'Ledger read tx 10', 'd7200000-0000-4000-8000-000000000001', 2099, 'd7600000-0000-4000-8000-000000000001', 'pending', 'd7100000-0000-4000-8000-000000000008', 'expense'),
  ('d7400000-0000-4000-8000-000000000011', DATE '2099-05-11', -1000, 'Ledger read tx 11', 'd7200000-0000-4000-8000-000000000003', 2099, 'd7600000-0000-4000-8000-000000000001', 'pending', 'd7100000-0000-4000-8000-000000000011', 'expense'),
  ('d7400000-0000-4000-8000-000000000012', DATE '2099-05-12', -1000, 'Ledger read tx 12', 'd7200000-0000-4000-8000-000000000004', 2099, 'd7600000-0000-4000-8000-000000000001', 'pending', 'd7100000-0000-4000-8000-000000000009', 'expense'),
  ('d7400000-0000-4000-8000-000000000013', DATE '2098-05-13', -1000, 'Ledger read tx 13', 'd7200000-0000-4000-8000-000000000001', 2098, 'd7600000-0000-4000-8000-000000000001', 'pending', 'd7100000-0000-4000-8000-000000000008', 'expense'),
  ('d7400000-0000-4000-8000-000000000014', DATE '2099-05-14', -1000, 'Ledger read tx 14', 'd7200000-0000-4000-8000-000000000001', 2099, 'd7600000-0000-4000-8000-000000000001', 'pending', 'd7100000-0000-4000-8000-000000000013', 'expense'),
  ('d7400000-0000-4000-8000-000000000015', DATE '2099-05-15', -1000, 'Ledger read tx 15', 'd7200000-0000-4000-8000-000000000005', 2099, 'd7600000-0000-4000-8000-000000000001', 'pending', 'd7100000-0000-4000-8000-000000000001', 'expense'),
  ('d7400000-0000-4000-8000-000000000016', DATE '2099-05-16', -1000, 'Ledger read tx 16', 'd7200000-0000-4000-8000-000000000005', 2099, 'd7600000-0000-4000-8000-000000000001', 'pending', 'd7100000-0000-4000-8000-000000000005', 'expense'),
  ('d7400000-0000-4000-8000-000000000017', DATE '2099-05-17', -1000, 'Ledger read tx 17', 'd7200000-0000-4000-8000-000000000003', 2099, 'd7600000-0000-4000-8000-000000000001', 'pending', 'd7100000-0000-4000-8000-000000000001', 'expense'),
  ('d7400000-0000-4000-8000-000000000018', DATE '2099-05-18', -1000, 'Ledger read tx 18', 'd7200000-0000-4000-8000-000000000001', 2099, 'd7600000-0000-4000-8000-000000000001', 'pending', 'd7100000-0000-4000-8000-000000000008', 'expense'),
  ('d7400000-0000-4000-8000-000000000019', DATE '2099-05-19', -1000, 'Ledger read tx 19', 'd7200000-0000-4000-8000-000000000003', 2099, 'd7600000-0000-4000-8000-000000000001', 'pending', 'd7100000-0000-4000-8000-000000000001', 'expense'),
  ('d7400000-0000-4000-8000-000000000020', DATE '2099-05-20', -1000, 'Ledger read tx 20', 'd7200000-0000-4000-8000-000000000004', 2099, 'd7600000-0000-4000-8000-000000000001', 'pending', 'd7100000-0000-4000-8000-000000000001', 'expense'),
  ('d7400000-0000-4000-8000-000000000021', DATE '2099-05-21', -1000, 'Ledger read tx 21', 'd7200000-0000-4000-8000-000000000001', 2099, 'd7600000-0000-4000-8000-000000000001', 'pending', 'd7100000-0000-4000-8000-000000000012', 'expense');

-- Legacy subsidy items (default ledger mode): the same spread of groups,
-- applicants, a deleted row and a past fiscal year.
INSERT INTO public.subsidy_items (
  id, category, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, justification, status
) VALUES
  ('d7500000-0000-4000-8000-000000000001', 'activity', 'other', 'd7200000-0000-4000-8000-000000000001', 'd7100000-0000-4000-8000-000000000008', 2099, 'Ledger read item 01', 100, 'reason', 'pending'),
  ('d7500000-0000-4000-8000-000000000002', 'activity', 'other', 'd7200000-0000-4000-8000-000000000002', 'd7100000-0000-4000-8000-000000000008', 2099, 'Ledger read item 02', 100, 'reason', 'pending'),
  ('d7500000-0000-4000-8000-000000000003', 'activity', 'other', 'd7200000-0000-4000-8000-000000000003', 'd7100000-0000-4000-8000-000000000005', 2099, 'Ledger read item 03', 100, 'reason', 'pending'),
  ('d7500000-0000-4000-8000-000000000004', 'activity', 'other', 'd7200000-0000-4000-8000-000000000003', 'd7100000-0000-4000-8000-000000000008', 2099, 'Ledger read item 04', 100, 'reason', 'pending'),
  ('d7500000-0000-4000-8000-000000000005', 'activity', 'other', 'd7200000-0000-4000-8000-000000000004', 'd7100000-0000-4000-8000-000000000006', 2099, 'Ledger read item 05', 100, 'reason', 'pending'),
  ('d7500000-0000-4000-8000-000000000006', 'activity', 'other', 'd7200000-0000-4000-8000-000000000005', 'd7100000-0000-4000-8000-000000000008', 2099, 'Ledger read item 06', 100, 'reason', 'pending'),
  ('d7500000-0000-4000-8000-000000000007', 'activity', 'other', 'd7200000-0000-4000-8000-000000000005', 'd7100000-0000-4000-8000-000000000005', 2099, 'Ledger read item 07', 100, 'reason', 'pending'),
  ('d7500000-0000-4000-8000-000000000008', 'activity', 'other', 'd7200000-0000-4000-8000-000000000003', 'd7100000-0000-4000-8000-000000000008', 2099, 'Ledger read item 08', 100, 'reason', 'pending'),
  ('d7500000-0000-4000-8000-000000000009', 'activity', 'other', 'd7200000-0000-4000-8000-000000000004', 'd7100000-0000-4000-8000-000000000011', 2099, 'Ledger read item 09', 100, 'reason', 'pending'),
  ('d7500000-0000-4000-8000-000000000010', 'activity', 'other', 'd7200000-0000-4000-8000-000000000001', 'd7100000-0000-4000-8000-000000000008', 2098, 'Ledger read item 10', 100, 'reason', 'pending');
UPDATE public.subsidy_items SET deleted_at = now()
WHERE id = 'd7500000-0000-4000-8000-000000000008';

-- Linked items and their transactions (item and transaction share a group).
--   11/16 club, item applicant 05, transaction by 01: 05 reads the link via the item only
--   12/16 club, item applicant 01, transaction by 05: 05 reads the link via the transaction only
--   13/17 team A, 14/18 open group, 15/19 team A with both sides deleted,
--   16/20 team B with a Tier 7 applicant.
INSERT INTO public.subsidy_items (
  id, category, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, justification, status, ledger_mode
) VALUES
  ('d7500000-0000-4000-8000-000000000011', 'activity', 'equipment', 'd7200000-0000-4000-8000-000000000005', 'd7100000-0000-4000-8000-000000000005', 2099, 'Ledger read linked item 11', 1000, 'reason', 'approved', 'linked'),
  ('d7500000-0000-4000-8000-000000000012', 'activity', 'equipment', 'd7200000-0000-4000-8000-000000000005', 'd7100000-0000-4000-8000-000000000001', 2099, 'Ledger read linked item 12', 1000, 'reason', 'approved', 'linked'),
  ('d7500000-0000-4000-8000-000000000013', 'activity', 'equipment', 'd7200000-0000-4000-8000-000000000003', 'd7100000-0000-4000-8000-000000000008', 2099, 'Ledger read linked item 13', 1000, 'reason', 'approved', 'linked'),
  ('d7500000-0000-4000-8000-000000000014', 'activity', 'equipment', 'd7200000-0000-4000-8000-000000000001', 'd7100000-0000-4000-8000-000000000008', 2099, 'Ledger read linked item 14', 1000, 'reason', 'approved', 'linked'),
  ('d7500000-0000-4000-8000-000000000015', 'activity', 'equipment', 'd7200000-0000-4000-8000-000000000003', 'd7100000-0000-4000-8000-000000000005', 2099, 'Ledger read linked item 15', 1000, 'reason', 'approved', 'linked'),
  ('d7500000-0000-4000-8000-000000000016', 'activity', 'equipment', 'd7200000-0000-4000-8000-000000000004', 'd7100000-0000-4000-8000-000000000011', 2099, 'Ledger read linked item 16', 1000, 'reason', 'approved', 'linked');
INSERT INTO public.subsidy_item_links (id, subsidy_item_id, transaction_id, role, allocated_amount, created_by) VALUES
  ('d7700000-0000-4000-8000-000000000001', 'd7500000-0000-4000-8000-000000000011', 'd7400000-0000-4000-8000-000000000015', 'purchase', 1000, 'd7100000-0000-4000-8000-000000000002'),
  ('d7700000-0000-4000-8000-000000000002', 'd7500000-0000-4000-8000-000000000012', 'd7400000-0000-4000-8000-000000000016', 'purchase', 1000, 'd7100000-0000-4000-8000-000000000002'),
  ('d7700000-0000-4000-8000-000000000003', 'd7500000-0000-4000-8000-000000000013', 'd7400000-0000-4000-8000-000000000017', 'purchase', 1000, 'd7100000-0000-4000-8000-000000000002'),
  ('d7700000-0000-4000-8000-000000000004', 'd7500000-0000-4000-8000-000000000014', 'd7400000-0000-4000-8000-000000000018', 'purchase', 1000, 'd7100000-0000-4000-8000-000000000002'),
  ('d7700000-0000-4000-8000-000000000005', 'd7500000-0000-4000-8000-000000000015', 'd7400000-0000-4000-8000-000000000019', 'purchase', 1000, 'd7100000-0000-4000-8000-000000000002'),
  ('d7700000-0000-4000-8000-000000000006', 'd7500000-0000-4000-8000-000000000016', 'd7400000-0000-4000-8000-000000000020', 'purchase', 1000, 'd7100000-0000-4000-8000-000000000002');
SELECT lives_ok($$SET CONSTRAINTS ALL IMMEDIATE$$, 'fixtures satisfy the link invariants');
SET CONSTRAINTS ALL DEFERRED;

-- Soft-deleted history.
UPDATE public.transactions SET deleted_at = now()
WHERE id IN ('d7400000-0000-4000-8000-000000000009', 'd7400000-0000-4000-8000-000000000010', 'd7400000-0000-4000-8000-000000000019');
UPDATE public.subsidy_items SET deleted_at = now()
WHERE id = 'd7500000-0000-4000-8000-000000000015';

-- Function contract.
SELECT has_function('public', 'readable_group_ids', ARRAY[]::text[], 'readable_group_ids() exists');
SELECT is((SELECT prorettype::regtype::text FROM pg_proc WHERE oid = 'public.readable_group_ids()'::regprocedure), 'uuid[]', 'returns uuid[]');
SELECT is((SELECT prosecdef FROM pg_proc WHERE oid = 'public.readable_group_ids()'::regprocedure), true, 'is SECURITY DEFINER');
SELECT is((SELECT provolatile::text FROM pg_proc WHERE oid = 'public.readable_group_ids()'::regprocedure), 's', 'is STABLE');
SELECT is((SELECT proconfig FROM pg_proc WHERE oid = 'public.readable_group_ids()'::regprocedure), ARRAY['search_path=""'], 'pins an empty search_path');
SELECT is((SELECT pg_get_userbyid(proowner) FROM pg_proc WHERE oid = 'public.readable_group_ids()'::regprocedure), 'postgres', 'is owned by postgres');
SELECT is(has_function_privilege('anon', 'public.readable_group_ids()', 'EXECUTE'), false, 'anon cannot execute it');
SELECT is(has_function_privilege('authenticated', 'public.readable_group_ids()', 'EXECUTE'), true, 'authenticated can execute it');
SELECT is((SELECT count(*) FROM pg_proc, aclexplode(proacl) AS a WHERE oid = 'public.readable_group_ids()'::regprocedure AND a.grantee = 0), 0::bigint, 'PUBLIC has no EXECUTE grant');

-- The fixture must exercise every CASE branch of the group predicate.
SELECT is(
  (SELECT count(DISTINCT COALESCE(type, '(null)')) FROM public.accounting_groups WHERE id::text LIKE 'd7200000-%'),
  4::bigint,
  'fixture groups cover club, general, untyped and team'
);

-- Previous policy expressions, written out literally (as they were before
-- Issue #252) so the comparison does not depend on the rewritten policies.
-- They run as the table owner, which bypasses RLS, with the persona's claims.
CREATE FUNCTION pg_temp.previous_visible_transactions() RETURNS SETOF uuid
LANGUAGE sql STABLE AS $$
  SELECT t.id FROM public.transactions AS t
  WHERE t.id::text LIKE 'd7400000-%'
    AND (
      public.is_admin()
      OR (t.deleted_at IS NULL AND (
        t.created_by = (SELECT auth.uid()) OR public.can_read_group(t.accounting_group_id)
      ))
    )
    AND CASE WHEN (SELECT public.is_tier7()) THEN
      t.deleted_at IS NULL AND t.created_by = (SELECT auth.uid())
    ELSE (SELECT public.is_active_member()) AND (
      (SELECT public.is_admin()) OR (t.deleted_at IS NULL AND (
        t.created_by = (SELECT auth.uid()) OR public.can_read_group(t.accounting_group_id)
      ))
    ) END
    AND NOT (SELECT public.password_change_pending());
$$;
CREATE FUNCTION pg_temp.previous_visible_subsidy_items() RETURNS SETOF uuid
LANGUAGE sql STABLE AS $$
  SELECT si.id FROM public.subsidy_items AS si
  WHERE si.id::text LIKE 'd7500000-%'
    AND (
      public.is_admin()
      OR (si.deleted_at IS NULL AND (
        si.applicant_id = (SELECT auth.uid())
        OR public.can_read_group(si.accounting_group_id)
        OR public.is_accounting_or_admin()
      ))
    )
    AND CASE WHEN (SELECT public.is_tier7()) THEN
      si.deleted_at IS NULL AND si.applicant_id = (SELECT auth.uid())
    ELSE (SELECT public.is_active_member()) AND (
      (SELECT public.is_admin()) OR (si.deleted_at IS NULL AND (
        si.applicant_id = (SELECT auth.uid())
        OR public.can_read_group(si.accounting_group_id)
        OR public.is_accounting_or_admin()
      ))
    ) END
    AND NOT (SELECT public.password_change_pending());
$$;
-- subsidy_item_links policy: EXISTS over the caller-visible transactions or
-- items, restricted to signed-in callers without a pending password change.
CREATE FUNCTION pg_temp.previous_visible_links() RETURNS SETOF uuid
LANGUAGE sql STABLE AS $$
  SELECT l.id FROM public.subsidy_item_links AS l
  WHERE l.id::text LIKE 'd7700000-%'
    AND (
      l.transaction_id IN (SELECT pg_temp.previous_visible_transactions())
      OR l.subsidy_item_id IN (SELECT pg_temp.previous_visible_subsidy_items())
    )
    AND (SELECT auth.uid()) IS NOT NULL
    AND NOT (SELECT public.password_change_pending());
$$;

CREATE TEMP TABLE ledger_read_personas (label text PRIMARY KEY, claims text NOT NULL);
CREATE TEMP TABLE ledger_read_expected (
  label text NOT NULL,
  tbl text NOT NULL,
  ids uuid[] NOT NULL,
  PRIMARY KEY (label, tbl)
);
GRANT SELECT ON ledger_read_expected TO authenticated;
INSERT INTO ledger_read_personas (label, claims) VALUES
  ('admin', '{"sub":"d7100000-0000-4000-8000-000000000001","role":"authenticated"}'),
  ('accounting', '{"sub":"d7100000-0000-4000-8000-000000000002","role":"authenticated"}'),
  ('chair', '{"sub":"d7100000-0000-4000-8000-000000000003","role":"authenticated"}'),
  ('vice-chair', '{"sub":"d7100000-0000-4000-8000-000000000004","role":"authenticated"}'),
  ('team A member', '{"sub":"d7100000-0000-4000-8000-000000000005","role":"authenticated"}'),
  ('team B member', '{"sub":"d7100000-0000-4000-8000-000000000006","role":"authenticated"}'),
  ('member of both teams', '{"sub":"d7100000-0000-4000-8000-000000000007","role":"authenticated"}'),
  ('member without roles', '{"sub":"d7100000-0000-4000-8000-000000000008","role":"authenticated"}'),
  ('soft-deleted member', '{"sub":"d7100000-0000-4000-8000-000000000009","role":"authenticated"}'),
  ('soft-deleted admin', '{"sub":"d7100000-0000-4000-8000-000000000010","role":"authenticated"}'),
  ('Tier 7', '{"sub":"d7100000-0000-4000-8000-000000000011","role":"authenticated"}'),
  ('Tier 7 admin', '{"sub":"d7100000-0000-4000-8000-000000000012","role":"authenticated"}'),
  ('pending-password member', '{"sub":"d7100000-0000-4000-8000-000000000013","role":"authenticated","app_metadata":{"must_change_password":true,"temp_password_expires_at":"2999-01-01T00:00:00Z"}}'),
  ('pending-password admin', '{"sub":"d7100000-0000-4000-8000-000000000014","role":"authenticated","app_metadata":{"must_change_password":true,"temp_password_expires_at":"2999-01-01T00:00:00Z"}}'),
  ('unknown uid', '{"sub":"d7100000-0000-4000-8000-000000000099","role":"authenticated"}'),
  ('no claims', '');
DO $$
DECLARE
  p record;
BEGIN
  FOR p IN SELECT label, claims FROM ledger_read_personas LOOP
    PERFORM set_config('request.jwt.claims', p.claims, true);
    INSERT INTO ledger_read_expected (label, tbl, ids) VALUES
      (p.label, 'transactions', ARRAY(SELECT pg_temp.previous_visible_transactions() ORDER BY 1)),
      (p.label, 'subsidy_items', ARRAY(SELECT pg_temp.previous_visible_subsidy_items() ORDER BY 1)),
      (p.label, 'subsidy_item_links', ARRAY(SELECT pg_temp.previous_visible_links() ORDER BY 1));
  END LOOP;
END
$$;

-- admin
RESET ROLE;
SELECT set_config('request.jwt.claims', '{"sub":"d7100000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE public.can_read_group(g.id) IS DISTINCT FROM (g.id = ANY (public.readable_group_ids()))), 0::bigint, 'admin: readable_group_ids matches can_read_group for every group');
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE g.id::text LIKE 'd7200000-%' AND g.id = ANY (public.readable_group_ids())), 5::bigint, 'admin: fixture groups in readable_group_ids');
SELECT is((SELECT cardinality(ids) FROM ledger_read_expected WHERE label = 'admin' AND tbl = 'transactions'), 21::integer, 'admin: previous policies allow the expected transaction count');
SET LOCAL ROLE authenticated;
SELECT is(ARRAY(SELECT id FROM public.transactions WHERE id::text LIKE 'd7400000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'admin' AND tbl = 'transactions'), 'admin: transactions rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_items WHERE id::text LIKE 'd7500000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'admin' AND tbl = 'subsidy_items'), 'admin: subsidy_items rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_item_links WHERE id::text LIKE 'd7700000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'admin' AND tbl = 'subsidy_item_links'), 'admin: subsidy_item_links rows equal the previous policies');

-- accounting
RESET ROLE;
SELECT set_config('request.jwt.claims', '{"sub":"d7100000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE public.can_read_group(g.id) IS DISTINCT FROM (g.id = ANY (public.readable_group_ids()))), 0::bigint, 'accounting: readable_group_ids matches can_read_group for every group');
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE g.id::text LIKE 'd7200000-%' AND g.id = ANY (public.readable_group_ids())), 5::bigint, 'accounting: fixture groups in readable_group_ids');
SELECT is((SELECT cardinality(ids) FROM ledger_read_expected WHERE label = 'accounting' AND tbl = 'transactions'), 18::integer, 'accounting: previous policies allow the expected transaction count');
SET LOCAL ROLE authenticated;
SELECT is(ARRAY(SELECT id FROM public.transactions WHERE id::text LIKE 'd7400000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'accounting' AND tbl = 'transactions'), 'accounting: transactions rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_items WHERE id::text LIKE 'd7500000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'accounting' AND tbl = 'subsidy_items'), 'accounting: subsidy_items rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_item_links WHERE id::text LIKE 'd7700000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'accounting' AND tbl = 'subsidy_item_links'), 'accounting: subsidy_item_links rows equal the previous policies');

-- chair
RESET ROLE;
SELECT set_config('request.jwt.claims', '{"sub":"d7100000-0000-4000-8000-000000000003","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE public.can_read_group(g.id) IS DISTINCT FROM (g.id = ANY (public.readable_group_ids()))), 0::bigint, 'chair: readable_group_ids matches can_read_group for every group');
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE g.id::text LIKE 'd7200000-%' AND g.id = ANY (public.readable_group_ids())), 5::bigint, 'chair: fixture groups in readable_group_ids');
SELECT is((SELECT cardinality(ids) FROM ledger_read_expected WHERE label = 'chair' AND tbl = 'transactions'), 18::integer, 'chair: previous policies allow the expected transaction count');
SET LOCAL ROLE authenticated;
SELECT is(ARRAY(SELECT id FROM public.transactions WHERE id::text LIKE 'd7400000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'chair' AND tbl = 'transactions'), 'chair: transactions rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_items WHERE id::text LIKE 'd7500000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'chair' AND tbl = 'subsidy_items'), 'chair: subsidy_items rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_item_links WHERE id::text LIKE 'd7700000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'chair' AND tbl = 'subsidy_item_links'), 'chair: subsidy_item_links rows equal the previous policies');

-- vice-chair
RESET ROLE;
SELECT set_config('request.jwt.claims', '{"sub":"d7100000-0000-4000-8000-000000000004","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE public.can_read_group(g.id) IS DISTINCT FROM (g.id = ANY (public.readable_group_ids()))), 0::bigint, 'vice-chair: readable_group_ids matches can_read_group for every group');
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE g.id::text LIKE 'd7200000-%' AND g.id = ANY (public.readable_group_ids())), 5::bigint, 'vice-chair: fixture groups in readable_group_ids');
SELECT is((SELECT cardinality(ids) FROM ledger_read_expected WHERE label = 'vice-chair' AND tbl = 'transactions'), 18::integer, 'vice-chair: previous policies allow the expected transaction count');
SET LOCAL ROLE authenticated;
SELECT is(ARRAY(SELECT id FROM public.transactions WHERE id::text LIKE 'd7400000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'vice-chair' AND tbl = 'transactions'), 'vice-chair: transactions rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_items WHERE id::text LIKE 'd7500000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'vice-chair' AND tbl = 'subsidy_items'), 'vice-chair: subsidy_items rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_item_links WHERE id::text LIKE 'd7700000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'vice-chair' AND tbl = 'subsidy_item_links'), 'vice-chair: subsidy_item_links rows equal the previous policies');

-- team A member
RESET ROLE;
SELECT set_config('request.jwt.claims', '{"sub":"d7100000-0000-4000-8000-000000000005","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE public.can_read_group(g.id) IS DISTINCT FROM (g.id = ANY (public.readable_group_ids()))), 0::bigint, 'team A member: readable_group_ids matches can_read_group for every group');
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE g.id::text LIKE 'd7200000-%' AND g.id = ANY (public.readable_group_ids())), 3::bigint, 'team A member: fixture groups in readable_group_ids');
SELECT is((SELECT cardinality(ids) FROM ledger_read_expected WHERE label = 'team A member' AND tbl = 'transactions'), 12::integer, 'team A member: previous policies allow the expected transaction count');
SET LOCAL ROLE authenticated;
SELECT is(ARRAY(SELECT id FROM public.transactions WHERE id::text LIKE 'd7400000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'team A member' AND tbl = 'transactions'), 'team A member: transactions rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_items WHERE id::text LIKE 'd7500000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'team A member' AND tbl = 'subsidy_items'), 'team A member: subsidy_items rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_item_links WHERE id::text LIKE 'd7700000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'team A member' AND tbl = 'subsidy_item_links'), 'team A member: subsidy_item_links rows equal the previous policies');

-- team B member
RESET ROLE;
SELECT set_config('request.jwt.claims', '{"sub":"d7100000-0000-4000-8000-000000000006","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE public.can_read_group(g.id) IS DISTINCT FROM (g.id = ANY (public.readable_group_ids()))), 0::bigint, 'team B member: readable_group_ids matches can_read_group for every group');
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE g.id::text LIKE 'd7200000-%' AND g.id = ANY (public.readable_group_ids())), 3::bigint, 'team B member: fixture groups in readable_group_ids');
SELECT is((SELECT cardinality(ids) FROM ledger_read_expected WHERE label = 'team B member' AND tbl = 'transactions'), 10::integer, 'team B member: previous policies allow the expected transaction count');
SET LOCAL ROLE authenticated;
SELECT is(ARRAY(SELECT id FROM public.transactions WHERE id::text LIKE 'd7400000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'team B member' AND tbl = 'transactions'), 'team B member: transactions rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_items WHERE id::text LIKE 'd7500000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'team B member' AND tbl = 'subsidy_items'), 'team B member: subsidy_items rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_item_links WHERE id::text LIKE 'd7700000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'team B member' AND tbl = 'subsidy_item_links'), 'team B member: subsidy_item_links rows equal the previous policies');

-- member of both teams
RESET ROLE;
SELECT set_config('request.jwt.claims', '{"sub":"d7100000-0000-4000-8000-000000000007","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE public.can_read_group(g.id) IS DISTINCT FROM (g.id = ANY (public.readable_group_ids()))), 0::bigint, 'member of both teams: readable_group_ids matches can_read_group for every group');
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE g.id::text LIKE 'd7200000-%' AND g.id = ANY (public.readable_group_ids())), 4::bigint, 'member of both teams: fixture groups in readable_group_ids');
SELECT is((SELECT cardinality(ids) FROM ledger_read_expected WHERE label = 'member of both teams' AND tbl = 'transactions'), 14::integer, 'member of both teams: previous policies allow the expected transaction count');
SET LOCAL ROLE authenticated;
SELECT is(ARRAY(SELECT id FROM public.transactions WHERE id::text LIKE 'd7400000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'member of both teams' AND tbl = 'transactions'), 'member of both teams: transactions rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_items WHERE id::text LIKE 'd7500000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'member of both teams' AND tbl = 'subsidy_items'), 'member of both teams: subsidy_items rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_item_links WHERE id::text LIKE 'd7700000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'member of both teams' AND tbl = 'subsidy_item_links'), 'member of both teams: subsidy_item_links rows equal the previous policies');

-- member without roles
RESET ROLE;
SELECT set_config('request.jwt.claims', '{"sub":"d7100000-0000-4000-8000-000000000008","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE public.can_read_group(g.id) IS DISTINCT FROM (g.id = ANY (public.readable_group_ids()))), 0::bigint, 'member without roles: readable_group_ids matches can_read_group for every group');
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE g.id::text LIKE 'd7200000-%' AND g.id = ANY (public.readable_group_ids())), 2::bigint, 'member without roles: fixture groups in readable_group_ids');
SELECT is((SELECT cardinality(ids) FROM ledger_read_expected WHERE label = 'member without roles' AND tbl = 'transactions'), 6::integer, 'member without roles: previous policies allow the expected transaction count');
SET LOCAL ROLE authenticated;
SELECT is(ARRAY(SELECT id FROM public.transactions WHERE id::text LIKE 'd7400000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'member without roles' AND tbl = 'transactions'), 'member without roles: transactions rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_items WHERE id::text LIKE 'd7500000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'member without roles' AND tbl = 'subsidy_items'), 'member without roles: subsidy_items rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_item_links WHERE id::text LIKE 'd7700000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'member without roles' AND tbl = 'subsidy_item_links'), 'member without roles: subsidy_item_links rows equal the previous policies');

-- soft-deleted member
RESET ROLE;
SELECT set_config('request.jwt.claims', '{"sub":"d7100000-0000-4000-8000-000000000009","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE public.can_read_group(g.id) IS DISTINCT FROM (g.id = ANY (public.readable_group_ids()))), 0::bigint, 'soft-deleted member: readable_group_ids matches can_read_group for every group');
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE g.id::text LIKE 'd7200000-%' AND g.id = ANY (public.readable_group_ids())), 0::bigint, 'soft-deleted member: fixture groups in readable_group_ids');
SELECT is((SELECT cardinality(ids) FROM ledger_read_expected WHERE label = 'soft-deleted member' AND tbl = 'transactions'), 0::integer, 'soft-deleted member: previous policies allow the expected transaction count');
SET LOCAL ROLE authenticated;
SELECT is(ARRAY(SELECT id FROM public.transactions WHERE id::text LIKE 'd7400000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'soft-deleted member' AND tbl = 'transactions'), 'soft-deleted member: transactions rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_items WHERE id::text LIKE 'd7500000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'soft-deleted member' AND tbl = 'subsidy_items'), 'soft-deleted member: subsidy_items rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_item_links WHERE id::text LIKE 'd7700000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'soft-deleted member' AND tbl = 'subsidy_item_links'), 'soft-deleted member: subsidy_item_links rows equal the previous policies');

-- soft-deleted admin
RESET ROLE;
SELECT set_config('request.jwt.claims', '{"sub":"d7100000-0000-4000-8000-000000000010","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE public.can_read_group(g.id) IS DISTINCT FROM (g.id = ANY (public.readable_group_ids()))), 0::bigint, 'soft-deleted admin: readable_group_ids matches can_read_group for every group');
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE g.id::text LIKE 'd7200000-%' AND g.id = ANY (public.readable_group_ids())), 0::bigint, 'soft-deleted admin: fixture groups in readable_group_ids');
SELECT is((SELECT cardinality(ids) FROM ledger_read_expected WHERE label = 'soft-deleted admin' AND tbl = 'transactions'), 0::integer, 'soft-deleted admin: previous policies allow the expected transaction count');
SET LOCAL ROLE authenticated;
SELECT is(ARRAY(SELECT id FROM public.transactions WHERE id::text LIKE 'd7400000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'soft-deleted admin' AND tbl = 'transactions'), 'soft-deleted admin: transactions rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_items WHERE id::text LIKE 'd7500000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'soft-deleted admin' AND tbl = 'subsidy_items'), 'soft-deleted admin: subsidy_items rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_item_links WHERE id::text LIKE 'd7700000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'soft-deleted admin' AND tbl = 'subsidy_item_links'), 'soft-deleted admin: subsidy_item_links rows equal the previous policies');

-- Tier 7
RESET ROLE;
SELECT set_config('request.jwt.claims', '{"sub":"d7100000-0000-4000-8000-000000000011","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE public.can_read_group(g.id) IS DISTINCT FROM (g.id = ANY (public.readable_group_ids()))), 0::bigint, 'Tier 7: readable_group_ids matches can_read_group for every group');
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE g.id::text LIKE 'd7200000-%' AND g.id = ANY (public.readable_group_ids())), 0::bigint, 'Tier 7: fixture groups in readable_group_ids');
SELECT is((SELECT cardinality(ids) FROM ledger_read_expected WHERE label = 'Tier 7' AND tbl = 'transactions'), 1::integer, 'Tier 7: previous policies allow the expected transaction count');
SET LOCAL ROLE authenticated;
SELECT is(ARRAY(SELECT id FROM public.transactions WHERE id::text LIKE 'd7400000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'Tier 7' AND tbl = 'transactions'), 'Tier 7: transactions rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_items WHERE id::text LIKE 'd7500000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'Tier 7' AND tbl = 'subsidy_items'), 'Tier 7: subsidy_items rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_item_links WHERE id::text LIKE 'd7700000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'Tier 7' AND tbl = 'subsidy_item_links'), 'Tier 7: subsidy_item_links rows equal the previous policies');

-- Tier 7 admin
RESET ROLE;
SELECT set_config('request.jwt.claims', '{"sub":"d7100000-0000-4000-8000-000000000012","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE public.can_read_group(g.id) IS DISTINCT FROM (g.id = ANY (public.readable_group_ids()))), 0::bigint, 'Tier 7 admin: readable_group_ids matches can_read_group for every group');
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE g.id::text LIKE 'd7200000-%' AND g.id = ANY (public.readable_group_ids())), 0::bigint, 'Tier 7 admin: fixture groups in readable_group_ids');
SELECT is((SELECT cardinality(ids) FROM ledger_read_expected WHERE label = 'Tier 7 admin' AND tbl = 'transactions'), 1::integer, 'Tier 7 admin: previous policies allow the expected transaction count');
SET LOCAL ROLE authenticated;
SELECT is(ARRAY(SELECT id FROM public.transactions WHERE id::text LIKE 'd7400000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'Tier 7 admin' AND tbl = 'transactions'), 'Tier 7 admin: transactions rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_items WHERE id::text LIKE 'd7500000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'Tier 7 admin' AND tbl = 'subsidy_items'), 'Tier 7 admin: subsidy_items rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_item_links WHERE id::text LIKE 'd7700000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'Tier 7 admin' AND tbl = 'subsidy_item_links'), 'Tier 7 admin: subsidy_item_links rows equal the previous policies');

-- pending-password member
RESET ROLE;
SELECT set_config('request.jwt.claims', '{"sub":"d7100000-0000-4000-8000-000000000013","role":"authenticated","app_metadata":{"must_change_password":true,"temp_password_expires_at":"2999-01-01T00:00:00Z"}}', true);
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE public.can_read_group(g.id) IS DISTINCT FROM (g.id = ANY (public.readable_group_ids()))), 0::bigint, 'pending-password member: readable_group_ids matches can_read_group for every group');
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE g.id::text LIKE 'd7200000-%' AND g.id = ANY (public.readable_group_ids())), 0::bigint, 'pending-password member: fixture groups in readable_group_ids');
SELECT is((SELECT cardinality(ids) FROM ledger_read_expected WHERE label = 'pending-password member' AND tbl = 'transactions'), 0::integer, 'pending-password member: previous policies allow the expected transaction count');
SET LOCAL ROLE authenticated;
SELECT is(ARRAY(SELECT id FROM public.transactions WHERE id::text LIKE 'd7400000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'pending-password member' AND tbl = 'transactions'), 'pending-password member: transactions rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_items WHERE id::text LIKE 'd7500000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'pending-password member' AND tbl = 'subsidy_items'), 'pending-password member: subsidy_items rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_item_links WHERE id::text LIKE 'd7700000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'pending-password member' AND tbl = 'subsidy_item_links'), 'pending-password member: subsidy_item_links rows equal the previous policies');

-- pending-password admin
RESET ROLE;
SELECT set_config('request.jwt.claims', '{"sub":"d7100000-0000-4000-8000-000000000014","role":"authenticated","app_metadata":{"must_change_password":true,"temp_password_expires_at":"2999-01-01T00:00:00Z"}}', true);
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE public.can_read_group(g.id) IS DISTINCT FROM (g.id = ANY (public.readable_group_ids()))), 0::bigint, 'pending-password admin: readable_group_ids matches can_read_group for every group');
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE g.id::text LIKE 'd7200000-%' AND g.id = ANY (public.readable_group_ids())), 0::bigint, 'pending-password admin: fixture groups in readable_group_ids');
SELECT is((SELECT cardinality(ids) FROM ledger_read_expected WHERE label = 'pending-password admin' AND tbl = 'transactions'), 0::integer, 'pending-password admin: previous policies allow the expected transaction count');
SET LOCAL ROLE authenticated;
SELECT is(ARRAY(SELECT id FROM public.transactions WHERE id::text LIKE 'd7400000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'pending-password admin' AND tbl = 'transactions'), 'pending-password admin: transactions rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_items WHERE id::text LIKE 'd7500000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'pending-password admin' AND tbl = 'subsidy_items'), 'pending-password admin: subsidy_items rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_item_links WHERE id::text LIKE 'd7700000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'pending-password admin' AND tbl = 'subsidy_item_links'), 'pending-password admin: subsidy_item_links rows equal the previous policies');

-- unknown uid
RESET ROLE;
SELECT set_config('request.jwt.claims', '{"sub":"d7100000-0000-4000-8000-000000000099","role":"authenticated"}', true);
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE public.can_read_group(g.id) IS DISTINCT FROM (g.id = ANY (public.readable_group_ids()))), 0::bigint, 'unknown uid: readable_group_ids matches can_read_group for every group');
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE g.id::text LIKE 'd7200000-%' AND g.id = ANY (public.readable_group_ids())), 0::bigint, 'unknown uid: fixture groups in readable_group_ids');
SELECT is((SELECT cardinality(ids) FROM ledger_read_expected WHERE label = 'unknown uid' AND tbl = 'transactions'), 0::integer, 'unknown uid: previous policies allow the expected transaction count');
SET LOCAL ROLE authenticated;
SELECT is(ARRAY(SELECT id FROM public.transactions WHERE id::text LIKE 'd7400000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'unknown uid' AND tbl = 'transactions'), 'unknown uid: transactions rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_items WHERE id::text LIKE 'd7500000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'unknown uid' AND tbl = 'subsidy_items'), 'unknown uid: subsidy_items rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_item_links WHERE id::text LIKE 'd7700000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'unknown uid' AND tbl = 'subsidy_item_links'), 'unknown uid: subsidy_item_links rows equal the previous policies');

-- no claims
RESET ROLE;
SELECT set_config('request.jwt.claims', '', true);
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE public.can_read_group(g.id) IS DISTINCT FROM (g.id = ANY (public.readable_group_ids()))), 0::bigint, 'no claims: readable_group_ids matches can_read_group for every group');
SELECT is((SELECT count(*) FROM public.accounting_groups AS g WHERE g.id::text LIKE 'd7200000-%' AND g.id = ANY (public.readable_group_ids())), 0::bigint, 'no claims: fixture groups in readable_group_ids');
SELECT is((SELECT cardinality(ids) FROM ledger_read_expected WHERE label = 'no claims' AND tbl = 'transactions'), 0::integer, 'no claims: previous policies allow the expected transaction count');
SET LOCAL ROLE authenticated;
SELECT is(ARRAY(SELECT id FROM public.transactions WHERE id::text LIKE 'd7400000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'no claims' AND tbl = 'transactions'), 'no claims: transactions rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_items WHERE id::text LIKE 'd7500000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'no claims' AND tbl = 'subsidy_items'), 'no claims: subsidy_items rows equal the previous policies');
SELECT is(ARRAY(SELECT id FROM public.subsidy_item_links WHERE id::text LIKE 'd7700000-%' ORDER BY id), (SELECT ids FROM ledger_read_expected WHERE label = 'no claims' AND tbl = 'subsidy_item_links'), 'no claims: subsidy_item_links rows equal the previous policies');

RESET ROLE;
-- Shape guard: the rewritten SELECT policies use the set form and no longer
-- call can_read_group per row; the admin policies wrap is_admin().
SELECT is((SELECT count(*) FROM pg_policies WHERE schemaname = 'public' AND policyname IN ('transactions_select_non_deleted', 'visibility_transactions_select', 'subsidy_items_select_non_deleted', 'visibility_subsidy_items_select') AND qual LIKE '%readable_group_ids%' AND qual NOT LIKE '%can_read_group(%'), 4::bigint, 'the four SELECT policies use readable_group_ids and not can_read_group');
SELECT is((SELECT replace(qual, 'public.', '') FROM pg_policies WHERE schemaname = 'public' AND tablename = 'transactions' AND policyname = 'transactions_admin_all'), '( SELECT is_admin() AS is_admin)', 'transactions_admin_all wraps is_admin()');
SELECT is((SELECT replace(qual, 'public.', '') FROM pg_policies WHERE schemaname = 'public' AND tablename = 'subsidy_items' AND policyname = 'subsidy_items_admin_all'), '( SELECT is_admin() AS is_admin)', 'subsidy_items_admin_all wraps is_admin()');
SELECT is(
  (SELECT array_agg(tablename || '.' || policyname || ':' || permissive || ':' || cmd || ':' || roles::text ORDER BY tablename, policyname)
   FROM pg_policies
   WHERE schemaname = 'public'
     AND policyname IN ('transactions_admin_all', 'transactions_select_non_deleted', 'visibility_transactions_select', 'subsidy_items_admin_all', 'subsidy_items_select_non_deleted', 'visibility_subsidy_items_select')),
  ARRAY[
    'subsidy_items.subsidy_items_admin_all:PERMISSIVE:ALL:{authenticated}',
    'subsidy_items.subsidy_items_select_non_deleted:PERMISSIVE:SELECT:{authenticated}',
    'subsidy_items.visibility_subsidy_items_select:RESTRICTIVE:SELECT:{authenticated}',
    'transactions.transactions_admin_all:PERMISSIVE:ALL:{authenticated}',
    'transactions.transactions_select_non_deleted:PERMISSIVE:SELECT:{authenticated}',
    'transactions.visibility_transactions_select:RESTRICTIVE:SELECT:{authenticated}'
  ],
  'rewritten policies keep their kind, command and roles'
);

SELECT * FROM finish();
ROLLBACK;
