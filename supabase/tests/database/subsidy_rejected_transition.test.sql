-- pgTAP: Issue #84. A subsidy item may become rejected only from
-- accounting_received, for accounting, admin and service_role alike.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;

SELECT plan(28);

-- Fixtures as the migration owner (RLS is not applied to setup writes).
INSERT INTO auth.users (id, email) VALUES
  ('f8400000-0000-4000-8000-000000000001', 'issue84-applicant@example.test'),
  ('f8400000-0000-4000-8000-000000000002', 'issue84-accounting@example.test'),
  ('f8400000-0000-4000-8000-000000000003', 'issue84-admin@example.test');

INSERT INTO public.profiles (id, name, student_number, grade) VALUES
  ('f8400000-0000-4000-8000-000000000001', 'Issue84 applicant', '9984001', 1),
  ('f8400000-0000-4000-8000-000000000002', 'Issue84 accounting', '9984002', 2),
  ('f8400000-0000-4000-8000-000000000003', 'Issue84 admin', '9984003', 3)
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.fiscal_years (year, start_date, end_date)
VALUES (2097, '2097-04-01', '2098-03-31');

INSERT INTO public.accounting_groups (id, name, type)
VALUES ('f8430000-0000-4000-8000-000000000001', 'Issue84 group', 'general');

INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('f8410000-0000-4000-8000-000000000001', 'Issue84 member', 'general', 'f8430000-0000-4000-8000-000000000001'),
  ('f8410000-0000-4000-8000-000000000002', '会計', 'accounting', NULL),
  ('f8410000-0000-4000-8000-000000000003', 'Issue84 admin', 'admin', NULL)
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('f8400000-0000-4000-8000-000000000001', 'f8410000-0000-4000-8000-000000000001'),
  ('f8400000-0000-4000-8000-000000000002', (SELECT id FROM public.roles WHERE name = '会計' ORDER BY id LIMIT 1)),
  ('f8400000-0000-4000-8000-000000000003', 'f8410000-0000-4000-8000-000000000003');

INSERT INTO public.subsidy_items (
  id, category, term, expense_type, accounting_group_id, applicant_id,
  fiscal_year_id, name, requested_amount, justification, status
) VALUES
  ('f8450000-0000-4000-8000-000000000001', 'activity', 1, 'equipment', 'f8430000-0000-4000-8000-000000000001', 'f8400000-0000-4000-8000-000000000001', 2097, 'accounting received to rejected', 1000, 'reason', 'accounting_received'),
  ('f8450000-0000-4000-8000-000000000002', 'activity', 1, 'equipment', 'f8430000-0000-4000-8000-000000000001', 'f8400000-0000-4000-8000-000000000001', 2097, 'accounting pending to rejected', 1000, 'reason', 'pending'),
  ('f8450000-0000-4000-8000-000000000003', 'activity', 1, 'equipment', 'f8430000-0000-4000-8000-000000000001', 'f8400000-0000-4000-8000-000000000001', 2097, 'accounting in progress to rejected', 1000, 'reason', 'application_in_progress'),
  ('f8450000-0000-4000-8000-000000000004', 'activity', 1, 'equipment', 'f8430000-0000-4000-8000-000000000001', 'f8400000-0000-4000-8000-000000000001', 2097, 'accounting approved to pending', 1000, 'reason', 'approved'),
  ('f8450000-0000-4000-8000-000000000005', 'activity', 1, 'equipment', 'f8430000-0000-4000-8000-000000000001', 'f8400000-0000-4000-8000-000000000001', 2097, 'accounting rejected remarks', 1000, 'reason', 'rejected'),
  ('f8450000-0000-4000-8000-000000000006', 'activity', 1, 'equipment', 'f8430000-0000-4000-8000-000000000001', 'f8400000-0000-4000-8000-000000000001', 2097, 'accounting rejected to received', 1000, 'reason', 'rejected'),
  ('f8450000-0000-4000-8000-000000000011', 'activity', 1, 'equipment', 'f8430000-0000-4000-8000-000000000001', 'f8400000-0000-4000-8000-000000000001', 2097, 'admin received to rejected', 1000, 'reason', 'accounting_received'),
  ('f8450000-0000-4000-8000-000000000012', 'activity', 1, 'equipment', 'f8430000-0000-4000-8000-000000000001', 'f8400000-0000-4000-8000-000000000001', 2097, 'admin pending to rejected', 1000, 'reason', 'pending'),
  ('f8450000-0000-4000-8000-000000000013', 'activity', 1, 'equipment', 'f8430000-0000-4000-8000-000000000001', 'f8400000-0000-4000-8000-000000000001', 2097, 'admin in progress to rejected', 1000, 'reason', 'application_in_progress'),
  ('f8450000-0000-4000-8000-000000000014', 'activity', 1, 'equipment', 'f8430000-0000-4000-8000-000000000001', 'f8400000-0000-4000-8000-000000000001', 2097, 'admin approved to pending', 1000, 'reason', 'approved'),
  ('f8450000-0000-4000-8000-000000000015', 'activity', 1, 'equipment', 'f8430000-0000-4000-8000-000000000001', 'f8400000-0000-4000-8000-000000000001', 2097, 'admin rejected remarks', 1000, 'reason', 'rejected'),
  ('f8450000-0000-4000-8000-000000000016', 'activity', 1, 'equipment', 'f8430000-0000-4000-8000-000000000001', 'f8400000-0000-4000-8000-000000000001', 2097, 'admin rejected to received', 1000, 'reason', 'rejected'),
  ('f8450000-0000-4000-8000-000000000021', 'activity', 1, 'equipment', 'f8430000-0000-4000-8000-000000000001', 'f8400000-0000-4000-8000-000000000001', 2097, 'service pending to rejected', 1000, 'reason', 'pending'),
  ('f8450000-0000-4000-8000-000000000022', 'activity', 1, 'equipment', 'f8430000-0000-4000-8000-000000000001', 'f8400000-0000-4000-8000-000000000001', 2097, 'service received to rejected', 1000, 'reason', 'accounting_received'),
  ('f8450000-0000-4000-8000-000000000031', 'activity', 1, 'equipment', 'f8430000-0000-4000-8000-000000000001', 'f8400000-0000-4000-8000-000000000001', 2097, 'applicant pending to rejected', 1000, 'reason', 'pending');

-- accounting
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"sub":"f8400000-0000-4000-8000-000000000002","role":"authenticated"}',
  true
);
SELECT lives_ok(
  $$UPDATE public.subsidy_items SET status = 'rejected'
    WHERE id = 'f8450000-0000-4000-8000-000000000001'$$,
  'accounting can move accounting_received to rejected'
);
SELECT is(
  (SELECT status::text FROM public.subsidy_items WHERE id = 'f8450000-0000-4000-8000-000000000001'),
  'rejected', 'accounting accounting_received to rejected is persisted'
);
SELECT throws_ok(
  $$UPDATE public.subsidy_items SET status = 'rejected'
    WHERE id = 'f8450000-0000-4000-8000-000000000002'$$,
  '42501', 'subsidy_items: rejected is only reachable from accounting_received',
  'accounting cannot move pending to rejected'
);
SELECT throws_ok(
  $$UPDATE public.subsidy_items SET status = 'rejected'
    WHERE id = 'f8450000-0000-4000-8000-000000000003'$$,
  '42501', 'subsidy_items: rejected is only reachable from accounting_received',
  'accounting cannot move application_in_progress to rejected'
);
SELECT lives_ok(
  $$UPDATE public.subsidy_items SET status = 'pending'
    WHERE id = 'f8450000-0000-4000-8000-000000000004'$$,
  'accounting can move approved back to pending'
);
SELECT is(
  (SELECT status::text FROM public.subsidy_items WHERE id = 'f8450000-0000-4000-8000-000000000004'),
  'pending', 'accounting approved to pending is persisted'
);
SELECT lives_ok(
  $$UPDATE public.subsidy_items SET remarks = 'reviewed'
    WHERE id = 'f8450000-0000-4000-8000-000000000005'$$,
  'accounting can edit remarks on an already rejected item'
);
SELECT is(
  (SELECT remarks FROM public.subsidy_items WHERE id = 'f8450000-0000-4000-8000-000000000005'),
  'reviewed', 'accounting remarks edit on a rejected item is persisted'
);
SELECT lives_ok(
  $$UPDATE public.subsidy_items SET status = 'accounting_received'
    WHERE id = 'f8450000-0000-4000-8000-000000000006'$$,
  'accounting can move rejected back to accounting_received'
);
SELECT is(
  (SELECT status::text FROM public.subsidy_items WHERE id = 'f8450000-0000-4000-8000-000000000006'),
  'accounting_received', 'accounting rejected to accounting_received is persisted'
);
SELECT throws_ok(
  $$INSERT INTO public.subsidy_items (
      category, term, expense_type, accounting_group_id, applicant_id,
      fiscal_year_id, name, requested_amount, justification, status
    ) VALUES (
      'activity', 1, 'equipment', 'f8430000-0000-4000-8000-000000000001', 'f8400000-0000-4000-8000-000000000002',
      2097, 'accounting inserted rejected', 1000, 'reason', 'rejected'
    )$$,
  '42501', 'subsidy_items: rejected is only reachable from accounting_received',
  'accounting cannot insert an item that is already rejected'
);
RESET ROLE;

-- admin
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"sub":"f8400000-0000-4000-8000-000000000003","role":"authenticated"}',
  true
);
SELECT lives_ok(
  $$UPDATE public.subsidy_items SET status = 'rejected'
    WHERE id = 'f8450000-0000-4000-8000-000000000011'$$,
  'admin can move accounting_received to rejected'
);
SELECT is(
  (SELECT status::text FROM public.subsidy_items WHERE id = 'f8450000-0000-4000-8000-000000000011'),
  'rejected', 'admin accounting_received to rejected is persisted'
);
SELECT throws_ok(
  $$UPDATE public.subsidy_items SET status = 'rejected'
    WHERE id = 'f8450000-0000-4000-8000-000000000012'$$,
  '42501', 'subsidy_items: rejected is only reachable from accounting_received',
  'admin cannot move pending to rejected'
);
SELECT throws_ok(
  $$UPDATE public.subsidy_items SET status = 'rejected'
    WHERE id = 'f8450000-0000-4000-8000-000000000013'$$,
  '42501', 'subsidy_items: rejected is only reachable from accounting_received',
  'admin cannot move application_in_progress to rejected'
);
SELECT lives_ok(
  $$UPDATE public.subsidy_items SET status = 'pending'
    WHERE id = 'f8450000-0000-4000-8000-000000000014'$$,
  'admin can move approved back to pending'
);
SELECT is(
  (SELECT status::text FROM public.subsidy_items WHERE id = 'f8450000-0000-4000-8000-000000000014'),
  'pending', 'admin approved to pending is persisted'
);
SELECT lives_ok(
  $$UPDATE public.subsidy_items SET remarks = 'reviewed'
    WHERE id = 'f8450000-0000-4000-8000-000000000015'$$,
  'admin can edit remarks on an already rejected item'
);
SELECT is(
  (SELECT remarks FROM public.subsidy_items WHERE id = 'f8450000-0000-4000-8000-000000000015'),
  'reviewed', 'admin remarks edit on a rejected item is persisted'
);
SELECT lives_ok(
  $$UPDATE public.subsidy_items SET status = 'accounting_received'
    WHERE id = 'f8450000-0000-4000-8000-000000000016'$$,
  'admin can move rejected back to accounting_received'
);
SELECT is(
  (SELECT status::text FROM public.subsidy_items WHERE id = 'f8450000-0000-4000-8000-000000000016'),
  'accounting_received', 'admin rejected to accounting_received is persisted'
);
SELECT throws_ok(
  $$INSERT INTO public.subsidy_items (
      category, term, expense_type, accounting_group_id, applicant_id,
      fiscal_year_id, name, requested_amount, justification, status
    ) VALUES (
      'activity', 1, 'equipment', 'f8430000-0000-4000-8000-000000000001', 'f8400000-0000-4000-8000-000000000003',
      2097, 'admin inserted rejected', 1000, 'reason', 'rejected'
    )$$,
  '42501', 'subsidy_items: rejected is only reachable from accounting_received',
  'admin cannot insert an item that is already rejected'
);
RESET ROLE;

-- service_role (direct Data API writes with the secret key)
SET LOCAL ROLE service_role;
SELECT throws_ok(
  $$UPDATE public.subsidy_items SET status = 'rejected'
    WHERE id = 'f8450000-0000-4000-8000-000000000021'$$,
  '42501', 'subsidy_items: rejected is only reachable from accounting_received',
  'service_role cannot move pending to rejected'
);
SELECT lives_ok(
  $$UPDATE public.subsidy_items SET status = 'rejected'
    WHERE id = 'f8450000-0000-4000-8000-000000000022'$$,
  'service_role can move accounting_received to rejected'
);
SELECT lives_ok(
  $$INSERT INTO public.subsidy_items (
      category, term, expense_type, accounting_group_id, applicant_id,
      fiscal_year_id, name, requested_amount, justification, status
    ) VALUES (
      'activity', 1, 'equipment', 'f8430000-0000-4000-8000-000000000001', 'f8400000-0000-4000-8000-000000000001',
      2097, 'service inserted rejected', 1000, 'reason', 'rejected'
    )$$,
  'service_role inserts (seed path) may still create rejected items'
);
RESET ROLE;

-- applicant (existing restriction is preserved)
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"sub":"f8400000-0000-4000-8000-000000000001","role":"authenticated"}',
  true
);
SELECT throws_ok(
  $$UPDATE public.subsidy_items SET status = 'rejected'
    WHERE id = 'f8450000-0000-4000-8000-000000000031'$$,
  '42501', NULL,
  'applicant cannot move their pending item to rejected'
);
SELECT throws_ok(
  $$INSERT INTO public.subsidy_items (
      category, term, expense_type, accounting_group_id, applicant_id,
      fiscal_year_id, name, requested_amount, justification, status
    ) VALUES (
      'activity', 1, 'equipment', 'f8430000-0000-4000-8000-000000000001', 'f8400000-0000-4000-8000-000000000001',
      2097, 'applicant inserted rejected', 1000, 'reason', 'rejected'
    )$$,
  '42501', NULL,
  'applicant cannot insert an item that is already rejected'
);
RESET ROLE;
SELECT is(
  (SELECT status::text FROM public.subsidy_items WHERE id = 'f8450000-0000-4000-8000-000000000031'),
  'pending', 'applicant rejection attempt leaves the item pending'
);

SELECT * FROM finish();
ROLLBACK;
