-- pgTAP: Issue #90 PR4a. subsidy_item_links is readable exactly when the
-- caller can read the linked transaction or the linked item, and nobody
-- writes links through the Data API.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT no_plan();

-- Actors:
--   01 applicant without group membership (own items only in T)
--   02 会計, 03 admin, 04 open-group member (non-member of T),
--   05 member of restricted group T, 06 部長, 07 Tier 7 (仮部員)
INSERT INTO auth.users (id, email) VALUES
  ('f9040000-0000-4000-8000-000000000001', 'pr4-rls-applicant@example.test'),
  ('f9040000-0000-4000-8000-000000000002', 'pr4-rls-accounting@example.test'),
  ('f9040000-0000-4000-8000-000000000003', 'pr4-rls-admin@example.test'),
  ('f9040000-0000-4000-8000-000000000004', 'pr4-rls-open@example.test'),
  ('f9040000-0000-4000-8000-000000000005', 'pr4-rls-team@example.test'),
  ('f9040000-0000-4000-8000-000000000006', 'pr4-rls-chair@example.test'),
  ('f9040000-0000-4000-8000-000000000007', 'pr4-rls-tier7@example.test');
INSERT INTO public.profiles (id, name, student_number, grade)
SELECT u.id, 'PR4 RLS ' || right(u.id::text, 2), '99041' || right(u.id::text, 2), 1
FROM auth.users AS u
WHERE u.id::text LIKE 'f9040000-0000-4000-8000-%'
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.fiscal_years (year, start_date, end_date, is_current)
VALUES (2091, DATE '2091-04-01', DATE '2092-03-31', false);
-- accounting_groups_single_club allows one club row: park the seeded club group
-- so this fixture owns the slot (rolled back with the rest of the test).
UPDATE public.accounting_groups SET type = 'general' WHERE type = 'club';
INSERT INTO public.accounting_groups (id, name, type) VALUES
  ('f9040200-0000-4000-8000-000000000001', 'PR4 RLS open', 'general'),
  ('f9040200-0000-4000-8000-000000000002', 'PR4 RLS team', 'team'),
  ('f9040200-0000-4000-8000-000000000003', 'PR4 RLS club', 'club');
INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('f9040100-0000-4000-8000-000000000001', 'PR4 RLS general', 'general', NULL),
  ('f9040100-0000-4000-8000-000000000002', '会計', 'accounting', NULL),
  ('f9040100-0000-4000-8000-000000000003', 'PR4 RLS admin', 'admin', NULL),
  ('f9040100-0000-4000-8000-000000000005', 'PR4 RLS team member', 'general', 'f9040200-0000-4000-8000-000000000002'),
  ('f9040100-0000-4000-8000-000000000006', '部長', 'general', NULL),
  ('f9040100-0000-4000-8000-000000000007', '仮部員', 'general', NULL)
ON CONFLICT (id) DO NOTHING;
INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('f9040000-0000-4000-8000-000000000001', 'f9040100-0000-4000-8000-000000000001'),
  ('f9040000-0000-4000-8000-000000000002', 'f9040100-0000-4000-8000-000000000002'),
  ('f9040000-0000-4000-8000-000000000003', 'f9040100-0000-4000-8000-000000000003'),
  ('f9040000-0000-4000-8000-000000000004', 'f9040100-0000-4000-8000-000000000001'),
  ('f9040000-0000-4000-8000-000000000005', 'f9040100-0000-4000-8000-000000000005'),
  ('f9040000-0000-4000-8000-000000000006', 'f9040100-0000-4000-8000-000000000006'),
  ('f9040000-0000-4000-8000-000000000007', 'f9040100-0000-4000-8000-000000000007');

-- Linked items (owner inserts keep the given ledger_mode).
INSERT INTO public.subsidy_items (
  id, category, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, justification, status, ledger_mode
) VALUES
  ('f9040400-0000-4000-8000-000000000001', 'activity', 'equipment', 'f9040200-0000-4000-8000-000000000001', 'f9040000-0000-4000-8000-000000000004', 2091, 'PR4 RLS open item', 1000, 'reason', 'approved', 'linked'),
  ('f9040400-0000-4000-8000-000000000002', 'activity', 'equipment', 'f9040200-0000-4000-8000-000000000002', 'f9040000-0000-4000-8000-000000000005', 2091, 'PR4 RLS team item', 1000, 'reason', 'approved', 'linked'),
  ('f9040400-0000-4000-8000-000000000003', 'activity', 'equipment', 'f9040200-0000-4000-8000-000000000002', 'f9040000-0000-4000-8000-000000000001', 2091, 'PR4 RLS applicant item', 1000, 'reason', 'approved', 'linked'),
  ('f9040400-0000-4000-8000-000000000004', 'activity', 'equipment', 'f9040200-0000-4000-8000-000000000003', 'f9040000-0000-4000-8000-000000000003', 2091, 'PR4 RLS club item', 1000, 'reason', 'approved', 'linked'),
  ('f9040400-0000-4000-8000-000000000005', 'activity', 'equipment', 'f9040200-0000-4000-8000-000000000001', 'f9040000-0000-4000-8000-000000000007', 2091, 'PR4 RLS Tier 7 item', 1000, 'reason', 'approved', 'linked'),
  ('f9040400-0000-4000-8000-000000000006', 'activity', 'equipment', 'f9040200-0000-4000-8000-000000000001', 'f9040000-0000-4000-8000-000000000004', 2091, 'PR4 RLS deleted item', 1000, 'reason', 'approved', 'linked');

INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, approval_status, created_by, transaction_kind
) VALUES
  ('f9040500-0000-4000-8000-000000000001', DATE '2091-05-01', -1000, 'PR4 RLS open purchase', 'f9040200-0000-4000-8000-000000000001', 2091, (SELECT id FROM public.financial_accounts WHERE name = '金庫' LIMIT 1), 'pending', 'f9040000-0000-4000-8000-000000000004', 'expense'),
  ('f9040500-0000-4000-8000-000000000002', DATE '2091-05-02', -1000, 'PR4 RLS team purchase', 'f9040200-0000-4000-8000-000000000002', 2091, (SELECT id FROM public.financial_accounts WHERE name = '金庫' LIMIT 1), 'pending', 'f9040000-0000-4000-8000-000000000005', 'expense'),
  ('f9040500-0000-4000-8000-000000000003', DATE '2091-05-03', 500, 'PR4 RLS team grant', 'f9040200-0000-4000-8000-000000000002', 2091, (SELECT id FROM public.financial_accounts WHERE name = '金庫' LIMIT 1), 'pending', 'f9040000-0000-4000-8000-000000000002', 'income'),
  ('f9040500-0000-4000-8000-000000000004', DATE '2091-05-04', -1000, 'PR4 RLS club purchase', 'f9040200-0000-4000-8000-000000000003', 2091, (SELECT id FROM public.financial_accounts WHERE name = '金庫' LIMIT 1), 'pending', 'f9040000-0000-4000-8000-000000000003', 'expense'),
  ('f9040500-0000-4000-8000-000000000005', DATE '2091-05-05', -1000, 'PR4 RLS Tier 7 purchase', 'f9040200-0000-4000-8000-000000000001', 2091, (SELECT id FROM public.financial_accounts WHERE name = '金庫' LIMIT 1), 'pending', 'f9040000-0000-4000-8000-000000000007', 'expense'),
  ('f9040500-0000-4000-8000-000000000006', DATE '2091-05-06', -1000, 'PR4 RLS deleted purchase', 'f9040200-0000-4000-8000-000000000001', 2091, (SELECT id FROM public.financial_accounts WHERE name = '金庫' LIMIT 1), 'pending', 'f9040000-0000-4000-8000-000000000004', 'expense');

INSERT INTO public.subsidy_item_links (id, subsidy_item_id, transaction_id, role, allocated_amount, created_by) VALUES
  ('f9040600-0000-4000-8000-000000000001', 'f9040400-0000-4000-8000-000000000001', 'f9040500-0000-4000-8000-000000000001', 'purchase', 1000, 'f9040000-0000-4000-8000-000000000002'),
  ('f9040600-0000-4000-8000-000000000002', 'f9040400-0000-4000-8000-000000000002', 'f9040500-0000-4000-8000-000000000002', 'purchase', 1000, 'f9040000-0000-4000-8000-000000000002'),
  ('f9040600-0000-4000-8000-000000000003', 'f9040400-0000-4000-8000-000000000003', 'f9040500-0000-4000-8000-000000000003', 'grant', 500, 'f9040000-0000-4000-8000-000000000002'),
  ('f9040600-0000-4000-8000-000000000004', 'f9040400-0000-4000-8000-000000000004', 'f9040500-0000-4000-8000-000000000004', 'purchase', 1000, 'f9040000-0000-4000-8000-000000000002'),
  ('f9040600-0000-4000-8000-000000000005', 'f9040400-0000-4000-8000-000000000005', 'f9040500-0000-4000-8000-000000000005', 'purchase', 1000, 'f9040000-0000-4000-8000-000000000002'),
  ('f9040600-0000-4000-8000-000000000006', 'f9040400-0000-4000-8000-000000000006', 'f9040500-0000-4000-8000-000000000006', 'purchase', 1000, 'f9040000-0000-4000-8000-000000000002');
SELECT lives_ok($$SET CONSTRAINTS ALL IMMEDIATE$$, 'RLS fixtures satisfy the link invariants');
SET CONSTRAINTS ALL DEFERRED;

-- Soft-deleted history: both sides of link 06 are deleted afterwards.
UPDATE public.transactions SET deleted_at = now() WHERE id = 'f9040500-0000-4000-8000-000000000006';
UPDATE public.subsidy_items SET deleted_at = now() WHERE id = 'f9040400-0000-4000-8000-000000000006';

SET LOCAL ROLE authenticated;

SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT is(
  ARRAY(SELECT right(id::text, 2) FROM public.subsidy_item_links WHERE id::text LIKE 'f9040600-%' ORDER BY id),
  ARRAY['01', '03', '05'],
  'applicant sees open-group links and the 会計-created grant on their own item'
);
SELECT is(
  (SELECT count(*) FROM public.transactions WHERE id = 'f9040500-0000-4000-8000-000000000003'),
  0::bigint,
  'applicant cannot read the grant transaction itself (visibility comes from the item)'
);

SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000004","role":"authenticated"}', true);
SELECT is(
  ARRAY(SELECT right(id::text, 2) FROM public.subsidy_item_links WHERE id::text LIKE 'f9040600-%' ORDER BY id),
  ARRAY['01', '05'],
  'open-group member sees open-group links only'
);
SELECT is(
  (SELECT count(*) FROM public.subsidy_item_links
   WHERE id IN ('f9040600-0000-4000-8000-000000000002', 'f9040600-0000-4000-8000-000000000003')),
  0::bigint,
  'restricted-group non-member sees no restricted-group links'
);

SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000005","role":"authenticated"}', true);
SELECT is(
  ARRAY(SELECT right(id::text, 2) FROM public.subsidy_item_links WHERE id::text LIKE 'f9040600-%' ORDER BY id),
  ARRAY['01', '02', '03', '05'],
  'restricted-group member sees open links and all links of their group'
);

SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000006","role":"authenticated"}', true);
SELECT is(
  ARRAY(SELECT right(id::text, 2) FROM public.subsidy_item_links WHERE id::text LIKE 'f9040600-%' ORDER BY id),
  ARRAY['01', '02', '03', '04', '05'],
  '部長 sees every non-deleted link'
);

SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT is(
  ARRAY(SELECT right(id::text, 2) FROM public.subsidy_item_links WHERE id::text LIKE 'f9040600-%' ORDER BY id),
  ARRAY['01', '02', '03', '04', '05'],
  '会計 sees every non-deleted link'
);

SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000003","role":"authenticated"}', true);
SELECT is(
  ARRAY(SELECT right(id::text, 2) FROM public.subsidy_item_links WHERE id::text LIKE 'f9040600-%' ORDER BY id),
  ARRAY['01', '02', '03', '04', '05', '06'],
  'admin sees every link including soft-deleted history'
);

SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000007","role":"authenticated"}', true);
SELECT is(
  ARRAY(SELECT right(id::text, 2) FROM public.subsidy_item_links WHERE id::text LIKE 'f9040600-%' ORDER BY id),
  ARRAY['05'],
  'Tier 7 sees only links of their own rows'
);

SELECT set_config('request.jwt.claims',
  '{"sub":"f9040000-0000-4000-8000-000000000003","role":"authenticated","app_metadata":{"must_change_password":true,"temp_password_expires_at":"2999-01-01T00:00:00Z"}}', true);
SELECT is(
  (SELECT count(*) FROM public.subsidy_item_links WHERE id::text LIKE 'f9040600-%'),
  0::bigint,
  'password-change pending admin sees no links'
);

-- Writes are denied for every Data API actor.
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000004","role":"authenticated"}', true);
SELECT throws_ok(
  $$INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
    VALUES ('f9040400-0000-4000-8000-000000000001', 'f9040500-0000-4000-8000-000000000001', 'purchase', 1, auth.uid())$$,
  '42501', NULL, 'member cannot insert links'
);
SELECT throws_ok($$UPDATE public.subsidy_item_links SET allocated_amount = 1 WHERE id = 'f9040600-0000-4000-8000-000000000001'$$, '42501', NULL, 'member cannot update links');
SELECT throws_ok($$DELETE FROM public.subsidy_item_links WHERE id = 'f9040600-0000-4000-8000-000000000001'$$, '42501', NULL, 'member cannot delete links');

SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT throws_ok(
  $$INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
    VALUES ('f9040400-0000-4000-8000-000000000001', 'f9040500-0000-4000-8000-000000000001', 'purchase', 1, auth.uid())$$,
  '42501', NULL, '会計 cannot insert links'
);
SELECT throws_ok($$UPDATE public.subsidy_item_links SET allocated_amount = 1 WHERE id = 'f9040600-0000-4000-8000-000000000001'$$, '42501', NULL, '会計 cannot update links');
SELECT throws_ok($$DELETE FROM public.subsidy_item_links WHERE id = 'f9040600-0000-4000-8000-000000000001'$$, '42501', NULL, '会計 cannot delete links');

SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000003","role":"authenticated"}', true);
SELECT throws_ok(
  $$INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
    VALUES ('f9040400-0000-4000-8000-000000000001', 'f9040500-0000-4000-8000-000000000001', 'purchase', 1, auth.uid())$$,
  '42501', NULL, 'admin cannot insert links'
);
SELECT throws_ok($$UPDATE public.subsidy_item_links SET allocated_amount = 1 WHERE id = 'f9040600-0000-4000-8000-000000000001'$$, '42501', NULL, 'admin cannot update links');
SELECT throws_ok($$DELETE FROM public.subsidy_item_links WHERE id = 'f9040600-0000-4000-8000-000000000001'$$, '42501', NULL, 'admin cannot delete links');

SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000007","role":"authenticated"}', true);
SELECT throws_ok(
  $$INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
    VALUES ('f9040400-0000-4000-8000-000000000005', 'f9040500-0000-4000-8000-000000000005', 'purchase', 1, auth.uid())$$,
  '42501', NULL, 'Tier 7 cannot insert links'
);
SELECT throws_ok($$UPDATE public.subsidy_item_links SET allocated_amount = 1 WHERE id = 'f9040600-0000-4000-8000-000000000005'$$, '42501', NULL, 'Tier 7 cannot update links');
SELECT throws_ok($$DELETE FROM public.subsidy_item_links WHERE id = 'f9040600-0000-4000-8000-000000000005'$$, '42501', NULL, 'Tier 7 cannot delete links');
RESET ROLE;

SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claims', '{"role":"anon"}', true);
SELECT throws_ok($$SELECT count(*) FROM public.subsidy_item_links$$, '42501', NULL, 'anon cannot read links');
RESET ROLE;

SET LOCAL ROLE service_role;
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);
SELECT throws_ok($$SELECT count(*) FROM public.subsidy_item_links$$, '42501', NULL, 'service_role cannot read links');
SELECT throws_ok(
  $$INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
    VALUES ('f9040400-0000-4000-8000-000000000001', 'f9040500-0000-4000-8000-000000000001', 'purchase', 1, 'f9040000-0000-4000-8000-000000000002')$$,
  '42501', NULL, 'service_role cannot insert links'
);
SELECT throws_ok($$DELETE FROM public.subsidy_item_links WHERE id = 'f9040600-0000-4000-8000-000000000001'$$, '42501', NULL, 'service_role cannot delete links');
RESET ROLE;

SELECT is(
  (SELECT count(*) FROM public.subsidy_item_links WHERE id::text LIKE 'f9040600-%'),
  6::bigint,
  'denied writes left every link in place'
);

SELECT * FROM finish();
ROLLBACK;
