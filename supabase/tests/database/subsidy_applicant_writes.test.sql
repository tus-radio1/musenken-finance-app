-- pgTAP: applicant subsidy edits follow the confirmed pending/approved rules.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;

SELECT plan(13);

-- Fixtures as the migration owner (RLS is not applied to setup writes).
INSERT INTO auth.users (id, email) VALUES
  ('a1000000-0000-4000-8000-00000000000a', 'subsidy-applicant@example.test');

INSERT INTO public.profiles (id, name, student_number, grade) VALUES
  ('a1000000-0000-4000-8000-00000000000a', 'Subsidy Applicant', '9999101', 1);

INSERT INTO public.fiscal_years (year, start_date, end_date)
VALUES (2098, '2098-04-01', '2099-03-31');

INSERT INTO public.accounting_groups (id, name, type)
VALUES ('a9000000-0000-4000-8000-000000000009', 'subsidy applicant writes', 'general');

INSERT INTO public.roles (id, name, type, accounting_group_id)
VALUES (
  'a9100000-0000-4000-8000-000000000001',
  'subsidy applicant group',
  'general',
  'a9000000-0000-4000-8000-000000000009'
);

INSERT INTO public.user_roles (user_id, role_id)
VALUES (
  'a1000000-0000-4000-8000-00000000000a',
  'a9100000-0000-4000-8000-000000000001'
);

INSERT INTO public.subsidy_items (
  id, category, term, expense_type, accounting_group_id, applicant_id,
  fiscal_year_id, name, requested_amount, justification, status, evidence_url,
  approved_amount, actual_amount
) VALUES
  (
    'a5000000-0000-4000-8000-000000000001', 'activity', 1, 'equipment',
    'a9000000-0000-4000-8000-000000000009', 'a1000000-0000-4000-8000-00000000000a',
    2098, 'Pending item', 1000, 'reason', 'pending',
    'a1000000-0000-4000-8000-00000000000a/evidence.png', NULL, 0
  ),
  (
    'a5000000-0000-4000-8000-000000000002', 'activity', 1, 'equipment',
    'a9000000-0000-4000-8000-000000000009', 'a1000000-0000-4000-8000-00000000000a',
    2098, 'Approved item', 1000, 'reason', 'approved',
    'a1000000-0000-4000-8000-00000000000a/evidence.png', NULL, 0
  ),
  (
    'a5000000-0000-4000-8000-000000000003', 'activity', 1, 'equipment',
    'a9000000-0000-4000-8000-000000000009', 'a1000000-0000-4000-8000-00000000000a',
    2098, 'Application rejected item', 1000, 'reason', 'application_rejected',
    'a1000000-0000-4000-8000-00000000000a/evidence.png', 750, 600
  ),
  (
    'a5000000-0000-4000-8000-000000000004', 'activity', 1, 'equipment',
    'a9000000-0000-4000-8000-000000000009', 'a1000000-0000-4000-8000-00000000000a',
    2098, 'Rejected item', 1000, 'reason', 'rejected',
    'a1000000-0000-4000-8000-00000000000a/evidence.png', 750, 600
  ),
  (
    'a5000000-0000-4000-8000-000000000005', 'activity', 1, 'equipment',
    'a9000000-0000-4000-8000-000000000009', 'a1000000-0000-4000-8000-00000000000a',
    2098, 'Receipt received item', 1000, 'reason', 'receipt_received',
    'a1000000-0000-4000-8000-00000000000a/evidence.png', 750, 600
  ),
  (
    'a5000000-0000-4000-8000-000000000006', 'activity', 1, 'equipment',
    'a9000000-0000-4000-8000-000000000009', 'a1000000-0000-4000-8000-00000000000a',
    2098, 'Unexecuted item', 1000, 'reason', 'unexecuted',
    'a1000000-0000-4000-8000-00000000000a/evidence.png', 750, 600
  );

-- #183: a JWT caller can attach a receipt path only when a real Storage object exists.
INSERT INTO storage.objects (bucket_id, name, owner, metadata) VALUES
  ('receipts', 'a1000000-0000-4000-8000-00000000000a/receipt.png', NULL,
   '{"mimetype":"image/png","size":1}');

SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"sub":"a1000000-0000-4000-8000-00000000000a","role":"authenticated"}',
  true
);

SELECT lives_ok(
  $$UPDATE public.subsidy_items SET name = 'Pending item edited'
    WHERE id = 'a5000000-0000-4000-8000-000000000001'$$,
  'applicant can edit a pending item'
);
SELECT lives_ok(
  $$UPDATE public.subsidy_items
    SET remarks = 'Receipt checked',
        receipt_url = 'a1000000-0000-4000-8000-00000000000a/receipt.png'
    WHERE id = 'a5000000-0000-4000-8000-000000000002'$$,
  'applicant can update remarks and receipt_url on an approved item'
);
SELECT throws_ok(
  $$UPDATE public.subsidy_items SET requested_amount = 2000
    WHERE id = 'a5000000-0000-4000-8000-000000000002'$$,
  '42501', NULL, 'applicant cannot change requested_amount on an approved item'
);
SELECT throws_ok(
  $$UPDATE public.subsidy_items SET name = 'Changed name'
    WHERE id = 'a5000000-0000-4000-8000-000000000002'$$,
  '42501', NULL, 'applicant cannot change name on an approved item'
);
SELECT throws_ok(
  $$UPDATE public.subsidy_items
    SET evidence_url = 'a1000000-0000-4000-8000-00000000000a/changed-evidence.png'
    WHERE id = 'a5000000-0000-4000-8000-000000000002'$$,
  '42501', NULL, 'applicant cannot change evidence_url on an approved item'
);
SELECT throws_ok(
  $$UPDATE public.subsidy_items
    SET receipt_url = 'b1000000-0000-4000-8000-00000000000b/foreign-receipt.png'
    WHERE id = 'a5000000-0000-4000-8000-000000000002'$$,
  '42501', NULL, 'applicant receipt_url must remain under their storage prefix'
);

UPDATE public.subsidy_items SET remarks = 'blocked'
  WHERE id = 'a5000000-0000-4000-8000-000000000003';
SELECT is(
  (SELECT remarks FROM public.subsidy_items
    WHERE id = 'a5000000-0000-4000-8000-000000000003'),
  NULL::text,
  'application_rejected item is not writable by its applicant'
);
UPDATE public.subsidy_items SET remarks = 'blocked'
  WHERE id = 'a5000000-0000-4000-8000-000000000004';
SELECT is(
  (SELECT remarks FROM public.subsidy_items
    WHERE id = 'a5000000-0000-4000-8000-000000000004'),
  NULL::text,
  'rejected item is not writable by its applicant'
);
UPDATE public.subsidy_items SET remarks = 'blocked'
  WHERE id = 'a5000000-0000-4000-8000-000000000005';
SELECT is(
  (SELECT remarks FROM public.subsidy_items
    WHERE id = 'a5000000-0000-4000-8000-000000000005'),
  NULL::text,
  'receipt_received item is not writable by its applicant'
);
UPDATE public.subsidy_items SET remarks = 'blocked'
  WHERE id = 'a5000000-0000-4000-8000-000000000006';
SELECT is(
  (SELECT remarks FROM public.subsidy_items
    WHERE id = 'a5000000-0000-4000-8000-000000000006'),
  NULL::text,
  'unexecuted item is not writable by its applicant'
);
SELECT throws_ok(
  $$UPDATE public.subsidy_items SET status = 'approved'
    WHERE id = 'a5000000-0000-4000-8000-000000000001'$$,
  '42501', NULL, 'applicant cannot change status on a pending item'
);

RESET ROLE;
SELECT is(
  (SELECT expenses FROM public.get_budget_usage(2098)
    WHERE accounting_group_id = 'a9000000-0000-4000-8000-000000000009'),
  -- 600 (receipt_received) + 600 (unexecuted with actual > 0, Issue #90 PR4)
  1200::numeric,
  'get_budget_usage counts the receipt_received virtual expense and the unexecuted actual'
);
SELECT is(
  (SELECT income FROM public.get_budget_usage(2098)
    WHERE accounting_group_id = 'a9000000-0000-4000-8000-000000000009'),
  750::numeric,
  'get_budget_usage counts the receipt_received virtual income'
);

SELECT * FROM finish();
ROLLBACK;
