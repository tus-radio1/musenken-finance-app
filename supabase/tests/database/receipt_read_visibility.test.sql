BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT no_plan();

INSERT INTO auth.users (id, email) VALUES
  ('d1000000-0000-4000-8000-000000000001', 'receipt-admin@example.test'),
  ('d1000000-0000-4000-8000-000000000002', 'receipt-owner@example.test'),
  ('d1000000-0000-4000-8000-000000000003', 'receipt-outsider@example.test'),
  ('d1000000-0000-4000-8000-000000000004', 'receipt-tier7@example.test'),
  ('d1000000-0000-4000-8000-000000000005', 'receipt-pending@example.test');
INSERT INTO public.profiles (id, name, student_number) VALUES
  ('d1000000-0000-4000-8000-000000000001', 'Receipt Admin', '9977001'),
  ('d1000000-0000-4000-8000-000000000002', 'Receipt Former Member', '9977002'),
  ('d1000000-0000-4000-8000-000000000003', 'Receipt Outsider', '9977003'),
  ('d1000000-0000-4000-8000-000000000004', 'Receipt Tier 7', '9977004'),
  ('d1000000-0000-4000-8000-000000000005', 'Receipt Pending', '9977005');
INSERT INTO public.accounting_groups (id, name, type) VALUES
  ('d2000000-0000-4000-8000-000000000001', 'Receipt open', 'general'),
  ('d2000000-0000-4000-8000-000000000002', 'Receipt restricted', 'team');
INSERT INTO public.fiscal_years (year, start_date, end_date)
VALUES (2098, DATE '2098-04-01', DATE '2099-03-31');
INSERT INTO public.financial_accounts (id, name, type)
VALUES ('d6000000-0000-4000-8000-000000000001', 'Receipt wallet', 'other');
INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('d3000000-0000-4000-8000-000000000001', 'Receipt Admin', 'admin', NULL),
  ('d3000000-0000-4000-8000-000000000002', 'Receipt Team Role', 'general', 'd2000000-0000-4000-8000-000000000002'),
  ('d3000000-0000-4000-8000-000000000003', 'OB・OG', 'general', NULL);
INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('d1000000-0000-4000-8000-000000000001', 'd3000000-0000-4000-8000-000000000001'),
  ('d1000000-0000-4000-8000-000000000002', 'd3000000-0000-4000-8000-000000000002'),
  ('d1000000-0000-4000-8000-000000000004', 'd3000000-0000-4000-8000-000000000003');
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, created_by, receipt_url, transaction_kind
) VALUES
  ('d4000000-0000-4000-8000-000000000001', DATE '2098-05-01', -1, 'Open reference', 'd2000000-0000-4000-8000-000000000001', 2098, 'd6000000-0000-4000-8000-000000000001', 'd1000000-0000-4000-8000-000000000002', 'd400/open-transaction.jpg', 'expense'),
  ('d4000000-0000-4000-8000-000000000002', DATE '2098-05-02', -1, 'Former own reference', 'd2000000-0000-4000-8000-000000000002', 2098, 'd6000000-0000-4000-8000-000000000001', 'd1000000-0000-4000-8000-000000000002', 'd400/former-own.jpg', 'expense'),
  ('d4000000-0000-4000-8000-000000000003', DATE '2098-05-03', -1, 'Restricted other reference', 'd2000000-0000-4000-8000-000000000002', 2098, 'd6000000-0000-4000-8000-000000000001', 'd1000000-0000-4000-8000-000000000001', 'd400/restricted-other.jpg', 'expense'),
  ('d4000000-0000-4000-8000-000000000004', DATE '2098-05-04', -1, 'Shared restricted reference', 'd2000000-0000-4000-8000-000000000002', 2098, 'd6000000-0000-4000-8000-000000000001', 'd1000000-0000-4000-8000-000000000001', 'd400/shared-document.pdf', 'expense'),
  ('d4000000-0000-4000-8000-000000000005', DATE '2098-05-05', -1, 'Shared open reference', 'd2000000-0000-4000-8000-000000000001', 2098, 'd6000000-0000-4000-8000-000000000001', 'd1000000-0000-4000-8000-000000000001', 'd400/shared-document.pdf', 'expense'),
  ('d4000000-0000-4000-8000-000000000006', DATE '2098-05-06', -1, 'Tier 7 own reference', 'd2000000-0000-4000-8000-000000000002', 2098, 'd6000000-0000-4000-8000-000000000001', 'd1000000-0000-4000-8000-000000000004', 'd400/tier7-own.pdf', 'expense'),
  ('d4000000-0000-4000-8000-000000000007', DATE '2098-05-07', -1, 'Deleted-only reference', 'd2000000-0000-4000-8000-000000000001', 2098, 'd6000000-0000-4000-8000-000000000001', 'd1000000-0000-4000-8000-000000000001', 'd400/deleted-only.pdf', 'expense'),
  ('d4000000-0000-4000-8000-000000000008', DATE '2098-05-08', -1, 'Tier 7 other reference', 'd2000000-0000-4000-8000-000000000001', 2098, 'd6000000-0000-4000-8000-000000000001', 'd1000000-0000-4000-8000-000000000002', 'd400/other-user.pdf', 'expense');
UPDATE public.transactions SET deleted_at = now()
WHERE id = 'd4000000-0000-4000-8000-000000000007';
INSERT INTO public.subsidy_items (
  id, category, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, justification, evidence_url, receipt_url
) VALUES
  ('d5000000-0000-4000-8000-000000000001', 'activity', 'other', 'd2000000-0000-4000-8000-000000000001', 'd1000000-0000-4000-8000-000000000001', 2098, 'Subsidy receipt reference', 1, 'reason', NULL, 'd500/subsidy-receipt.jpg'),
  ('d5000000-0000-4000-8000-000000000002', 'activity', 'other', 'd2000000-0000-4000-8000-000000000001', 'd1000000-0000-4000-8000-000000000001', 2098, 'Subsidy evidence reference', 1, 'reason', 'd500/subsidy-evidence.pdf', NULL);
-- The former user keeps its own-row exception after losing the current role.
DELETE FROM public.user_roles WHERE user_id = 'd1000000-0000-4000-8000-000000000002';

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"d1000000-0000-4000-8000-000000000003","role":"authenticated"}', true);
SELECT ok(public.can_read_receipt('d400/open-transaction.jpg', 'http://127.0.0.1:54321'), 'readable transaction receipt is authorized');
SELECT ok(NOT public.can_read_receipt('d400/restricted-other.jpg', 'http://127.0.0.1:54321'), 'unreadable restricted transaction receipt is denied');
SELECT ok(public.can_read_receipt('d400/shared-document.pdf', 'http://127.0.0.1:54321'), 'one readable live reference authorizes a shared path');
SELECT ok(public.can_read_receipt('d500/subsidy-receipt.jpg', 'http://127.0.0.1:54321'), 'subsidy receipt_url reference is authorized');
SELECT ok(public.can_read_receipt('d500/subsidy-evidence.pdf', 'http://127.0.0.1:54321'), 'subsidy evidence_url reference is authorized');
SELECT ok(NOT public.can_read_receipt('d400/orphan.pdf', 'http://127.0.0.1:54321'), 'unreferenced object path is denied');

SELECT set_config('request.jwt.claims', '{"sub":"d1000000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT ok(public.can_read_receipt('d400/former-own.jpg', 'http://127.0.0.1:54321'), 'former member can read own referenced receipt');
SELECT ok(NOT public.can_read_receipt('d400/restricted-other.jpg', 'http://127.0.0.1:54321'), 'former member cannot read another restricted receipt');

SELECT set_config('request.jwt.claims', '{"sub":"d1000000-0000-4000-8000-000000000004","role":"authenticated"}', true);
SELECT ok(public.can_read_receipt('d400/tier7-own.pdf', 'http://127.0.0.1:54321'), 'Tier 7 can read own existing receipt');
SELECT ok(NOT public.can_read_receipt('d400/other-user.pdf', 'http://127.0.0.1:54321'), 'Tier 7 cannot read another user receipt');

SELECT set_config('request.jwt.claims', '{"sub":"d1000000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT ok(NOT public.can_read_receipt('d400/deleted-only.pdf', 'http://127.0.0.1:54321'), 'admin cannot sign a deleted-only reference');
SELECT ok(NOT public.can_read_receipt('d400/orphan.pdf', 'http://127.0.0.1:54321'), 'admin cannot sign an orphan path');

SELECT is(public.receipt_visibility_path('d400/legacy-root.jpg', 'http://127.0.0.1:54321'), 'd400/legacy-root.jpg', 'relative legacy bucket-root path is retained');
SELECT is(public.receipt_visibility_path('http://127.0.0.1:54321/storage/v1/object/public/receipts/d400/report-7.pdf?token=secret', 'http://127.0.0.1:54321'), 'd400/report-7.pdf', 'same-project public URL ignores signed query token');
SELECT is(public.receipt_visibility_path('http://127.0.0.1:54321/storage/v1/object/sign/receipts/d400/report%2D7.pdf?token=secret', 'http://127.0.0.1:54321'), 'd400/report-7.pdf', 'same-project signed URL decodes path once');
SELECT is(public.receipt_visibility_path('http://127.0.0.1:54321/storage/v1/object/authenticated/receipts/d400/report-7.pdf', 'http://127.0.0.1:54321'), 'd400/report-7.pdf', 'same-project authenticated URL is supported');
SELECT is(public.receipt_visibility_path('https://other.example/storage/v1/object/public/receipts/d400/report.pdf', 'http://127.0.0.1:54321'), NULL, 'foreign origin is rejected');
SELECT is(public.receipt_visibility_path('http://127.0.0.1:54321/storage/v1/object/public/avatars/d400/report.pdf', 'http://127.0.0.1:54321'), NULL, 'foreign bucket is rejected');
SELECT is(public.receipt_visibility_path('http://127.0.0.1:54321/storage/v1/object/public/receipts/d400/%2e%2e/secret.pdf', 'http://127.0.0.1:54321'), NULL, 'encoded traversal is rejected');
SELECT is(public.receipt_visibility_path('http://127.0.0.1:54321/storage/v1/object/public/receipts/%2Fetc/passwd', 'http://127.0.0.1:54321'), NULL, 'encoded leading slash is rejected');
SELECT is(public.receipt_visibility_path('http://127.0.0.1:54321/storage/v1/object/public/receipts/d400/%00file.pdf', 'http://127.0.0.1:54321'), NULL, 'encoded NUL is rejected without error');
SELECT is(public.receipt_visibility_path('http://127.0.0.1:54321/storage/v1/object/public/receipts/d400/%GG.pdf', 'http://127.0.0.1:54321'), NULL, 'malformed percent encoding is rejected');
SELECT is(public.receipt_visibility_path('http://127.0.0.1:54321/storage/v1/object/public/receipts/d400/file.pdf#fragment', 'http://127.0.0.1:54321'), NULL, 'fragment is rejected');
SELECT is(public.receipt_visibility_path('d400/file.pdf?token=secret', 'http://127.0.0.1:54321'), NULL, 'relative query is rejected');
SELECT is(public.receipt_visibility_path('https://127.0.0.1:54321/storage/v1/object/public/receipts/d400/report.pdf', 'http://127.0.0.1:54321'), NULL, 'wrong scheme is rejected');

SELECT set_config('request.jwt.claims', '{"sub":"d1000000-0000-4000-8000-000000000005","role":"authenticated","app_metadata":{"must_change_password":true,"temp_password_expires_at":"2999-01-01T00:00:00Z"}}', true);
SELECT ok(NOT public.can_read_receipt('d400/open-transaction.jpg', 'http://127.0.0.1:54321'), 'pending-password caller cannot authorize a readable row');
RESET ROLE;
SET LOCAL ROLE anon;
SELECT throws_ok($$SELECT public.can_read_receipt('d400/open-transaction.jpg', 'http://127.0.0.1:54321')$$, '42501', NULL, 'anonymous caller cannot execute receipt authorization RPC');
RESET ROLE;
SELECT * FROM finish();
ROLLBACK;
