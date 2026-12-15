-- pgTAP: DB-level receipt attachment guard and upload intents (Issue #183, PR1).
-- A signed-in user (JWT claims, including inside SECURITY DEFINER RPCs) can attach
-- a receipt path only when a real Storage object exists under their own prefix
-- with valid metadata and, when an upload intent exists, a verified upload.
-- Run with: supabase test db
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;

SELECT plan(113);

-- ---------------------------------------------------------------------------
-- Fixtures (as the migration owner, RLS not applied, no end-user claims)
-- ---------------------------------------------------------------------------
-- M  member (restricted writer in group G)     a1830000-...-0001
-- N  another member                            a1830000-...-0002
-- AC 会計                                       a1830000-...-0003
-- AD admin                                     a1830000-...-0004
INSERT INTO auth.users (id, email) VALUES
  ('a1830000-0000-4000-8000-000000000001', 'rag-member@example.test'),
  ('a1830000-0000-4000-8000-000000000002', 'rag-other@example.test'),
  ('a1830000-0000-4000-8000-000000000003', 'rag-accountant@example.test'),
  ('a1830000-0000-4000-8000-000000000004', 'rag-admin@example.test');

INSERT INTO public.profiles (id, name, student_number, grade) VALUES
  ('a1830000-0000-4000-8000-000000000001', 'RAG Member', '9983001', 1),
  ('a1830000-0000-4000-8000-000000000002', 'RAG Other', '9983002', 1),
  ('a1830000-0000-4000-8000-000000000003', 'RAG Accountant', '9983003', 1),
  ('a1830000-0000-4000-8000-000000000004', 'RAG Admin', '9983004', 1)
ON CONFLICT (id) DO NOTHING;

-- 2097 is the current year so 会計 may create transfers; 2099 hosts member rows.
UPDATE public.fiscal_years SET is_current = false WHERE is_current IS TRUE;
INSERT INTO public.fiscal_years (year, start_date, end_date, is_current) VALUES
  (2097, '2097-04-01', '2098-03-31', true),
  (2099, '2099-04-01', '2100-03-31', false)
ON CONFLICT (year) DO UPDATE SET is_current = EXCLUDED.is_current;

INSERT INTO public.accounting_groups (id, name, type)
VALUES ('a1831000-0000-4000-8000-000000000009', 'pgtap receipt guard group', 'general');

INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('a1832000-0000-4000-8000-000000000001', 'rag general', 'general', 'a1831000-0000-4000-8000-000000000009'),
  ('a1832000-0000-4000-8000-000000000003', '会計', 'accounting', NULL),
  ('a1832000-0000-4000-8000-000000000004', 'rag admin', 'admin', NULL);

INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('a1830000-0000-4000-8000-000000000001', 'a1832000-0000-4000-8000-000000000001'),
  ('a1830000-0000-4000-8000-000000000003', 'a1832000-0000-4000-8000-000000000003'),
  ('a1830000-0000-4000-8000-000000000004', 'a1832000-0000-4000-8000-000000000004');

INSERT INTO public.financial_accounts (id, name, type) VALUES
  ('a1833000-0000-4000-8000-000000000001', 'rag cash', 'cash'),
  ('a1833000-0000-4000-8000-000000000002', 'rag bank', 'bank');

-- Storage objects. Valid size is 1..10485760 bytes and the MIME must equal the
-- extension's MIME (png -> image/png).
INSERT INTO storage.objects (bucket_id, name, owner, metadata)
SELECT 'receipts', v.name, NULL, v.metadata::jsonb
FROM (VALUES
  -- valid objects
  ('a1830000-0000-4000-8000-000000000001/ok.png', '{"mimetype":"image/png","size":1000}'),
  ('a1830000-0000-4000-8000-000000000001/max.png', '{"mimetype":"image/png","size":10485760}'),
  ('a1830000-0000-4000-8000-000000000001/verified.png', '{"mimetype":"image/png","size":1000}'),
  ('a1830000-0000-4000-8000-000000000001/unverified.png', '{"mimetype":"image/png","size":1000}'),
  ('a1830000-0000-4000-8000-000000000001/deleted-intent.png', '{"mimetype":"image/png","size":1000}'),
  ('a1830000-0000-4000-8000-000000000001/doc.pdf', '{"mimetype":"application/pdf","size":2000}'),
  ('a1830000-0000-4000-8000-000000000002/ok.png', '{"mimetype":"image/png","size":1000}'),
  ('a1830000-0000-4000-8000-000000000003/ok.png', '{"mimetype":"image/png","size":1000}'),
  ('a1830000-0000-4000-8000-000000000004/ok.png', '{"mimetype":"image/png","size":1000}'),
  -- invalid objects
  ('a1830000-0000-4000-8000-000000000001/big.png', '{"mimetype":"image/png","size":10485761}'),
  ('a1830000-0000-4000-8000-000000000001/zero.png', '{"mimetype":"image/png","size":0}'),
  ('a1830000-0000-4000-8000-000000000001/negative.png', '{"mimetype":"image/png","size":-5}'),
  ('a1830000-0000-4000-8000-000000000001/fraction.png', '{"mimetype":"image/png","size":1.5}'),
  ('a1830000-0000-4000-8000-000000000001/string-size.png', '{"mimetype":"image/png","size":"1000"}'),
  ('a1830000-0000-4000-8000-000000000001/no-size.png', '{"mimetype":"image/png"}'),
  ('a1830000-0000-4000-8000-000000000001/no-mime.png', '{"size":1000}'),
  ('a1830000-0000-4000-8000-000000000001/empty-meta.png', '{}'),
  ('a1830000-0000-4000-8000-000000000001/html.png', '{"mimetype":"text/html","size":1000}'),
  ('a1830000-0000-4000-8000-000000000001/mismatch.png', '{"mimetype":"application/pdf","size":1000}'),
  ('a1830000-0000-4000-8000-000000000001/notes.txt', '{"mimetype":"image/png","size":1000}'),
  ('a1830000-0000-4000-8000-000000000001/noext', '{"mimetype":"image/png","size":1000}')
) AS v(name, metadata);
-- A second, invalid row with the same name must also make the object invalid.
-- (The archived row uses this storage version's versioning column; the guard
-- itself never reads it and simply requires every row with the name to pass.)
INSERT INTO storage.objects (bucket_id, name, owner, metadata, version, archived_at, is_versioned) VALUES
  ('receipts', 'a1830000-0000-4000-8000-000000000001/dup.png', NULL,
   '{"mimetype":"image/png","size":1000}', 'v1', NULL, false),
  ('receipts', 'a1830000-0000-4000-8000-000000000001/dup.png', NULL,
   '{"mimetype":"image/png","size":0}', 'v2', now(), true);

-- Upload intents: unverified, verified, and deleted.
INSERT INTO public.receipt_upload_intents
  (path, owner_id, expected_size, expected_mime, created_at, expires_at, verified_at, deleted_at)
VALUES
  ('a1830000-0000-4000-8000-000000000001/verified.png', 'a1830000-0000-4000-8000-000000000001',
   1000, 'image/png', now() - interval '1 hour', now() + interval '1 hour', now(), NULL),
  ('a1830000-0000-4000-8000-000000000001/unverified.png', 'a1830000-0000-4000-8000-000000000001',
   1000, 'image/png', now() - interval '1 hour', now() + interval '1 hour', NULL, NULL),
  ('a1830000-0000-4000-8000-000000000001/deleted-intent.png', 'a1830000-0000-4000-8000-000000000001',
   1000, 'image/png', now() - interval '1 hour', now() + interval '1 hour', now(), now());

-- Member rows.
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  approval_status, created_by, financial_account_id, transaction_kind, receipt_url
) VALUES
  ('a1834000-0000-4000-8000-000000000001', '2099-05-01', -1000, 'main',
   'a1831000-0000-4000-8000-000000000009', 2099, 'pending',
   'a1830000-0000-4000-8000-000000000001', 'a1833000-0000-4000-8000-000000000001', 'expense', NULL),
  -- Legacy values written before the guard: a root-level path, a full URL for an
  -- object that no longer exists, and an object that is now invalid.
  ('a1834000-0000-4000-8000-000000000002', '2099-05-02', -1000, 'legacy root path',
   'a1831000-0000-4000-8000-000000000009', 2099, 'pending',
   'a1830000-0000-4000-8000-000000000001', 'a1833000-0000-4000-8000-000000000001', 'expense',
   'legacy-root.png'),
  ('a1834000-0000-4000-8000-000000000003', '2099-05-03', -1000, 'legacy full url',
   'a1831000-0000-4000-8000-000000000009', 2099, 'pending',
   'a1830000-0000-4000-8000-000000000001', 'a1833000-0000-4000-8000-000000000001', 'expense',
   'https://example.test/storage/v1/object/sign/receipts/a1830000-0000-4000-8000-000000000001/gone.png?token=x'),
  ('a1834000-0000-4000-8000-000000000004', '2099-05-04', -1000, 'legacy invalid object',
   'a1831000-0000-4000-8000-000000000009', 2099, 'pending',
   'a1830000-0000-4000-8000-000000000001', 'a1833000-0000-4000-8000-000000000001', 'expense',
   'a1830000-0000-4000-8000-000000000001/big.png');

INSERT INTO public.subsidy_items (
  id, category, term, expense_type, accounting_group_id, applicant_id,
  fiscal_year_id, name, requested_amount, justification, status, evidence_url,
  approved_amount, actual_amount
) VALUES
  ('a1835000-0000-4000-8000-000000000001', 'activity', 1, 'equipment',
   'a1831000-0000-4000-8000-000000000009', 'a1830000-0000-4000-8000-000000000001',
   2099, 'pending item', 1000, 'reason', 'pending', NULL, NULL, 0),
  ('a1835000-0000-4000-8000-000000000002', 'activity', 1, 'equipment',
   'a1831000-0000-4000-8000-000000000009', 'a1830000-0000-4000-8000-000000000001',
   2099, 'approved item', 1000, 'reason', 'approved', NULL, NULL, 0),
  ('a1835000-0000-4000-8000-000000000003', 'activity', 1, 'equipment',
   'a1831000-0000-4000-8000-000000000009', 'a1830000-0000-4000-8000-000000000001',
   2099, 'legacy evidence item', 1000, 'reason', 'pending',
   'a1830000-0000-4000-8000-000000000001/gone-evidence.png', NULL, 0);

-- Helpers that report the outcome of one write instead of aborting the test.
-- They run as the caller (SECURITY INVOKER), each write in its own subtransaction.
CREATE FUNCTION pg_temp.act(p_user uuid) RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated')::text, true);
$$;
CREATE FUNCTION pg_temp.tx_set(p_path text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN
  UPDATE public.transactions SET receipt_url = p_path
    WHERE id = 'a1834000-0000-4000-8000-000000000001';
  RETURN 'ok';
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE || ':' || SQLERRM;
END;
$$;
CREATE FUNCTION pg_temp.tx_insert(p_path text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO public.transactions (
    date, amount, description, accounting_group_id, fiscal_year_id, approval_status,
    created_by, financial_account_id, transaction_kind, receipt_url
  ) VALUES (
    '2099-05-20', -1, 'insert probe', 'a1831000-0000-4000-8000-000000000009', 2099, 'pending',
    'a1830000-0000-4000-8000-000000000001', 'a1833000-0000-4000-8000-000000000001',
    'expense', p_path
  );
  RETURN 'ok';
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE || ':' || SQLERRM;
END;
$$;
CREATE FUNCTION pg_temp.item_evidence_set(p_path text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN
  UPDATE public.subsidy_items SET evidence_url = p_path
    WHERE id = 'a1835000-0000-4000-8000-000000000001';
  RETURN 'ok';
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE || ':' || SQLERRM;
END;
$$;
CREATE FUNCTION pg_temp.item_receipt_set(p_path text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN
  UPDATE public.subsidy_items SET receipt_url = p_path
    WHERE id = 'a1835000-0000-4000-8000-000000000002';
  RETURN 'ok';
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE || ':' || SQLERRM;
END;
$$;
CREATE FUNCTION pg_temp.item_insert(p_path text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO public.subsidy_items (
    category, term, expense_type, accounting_group_id, applicant_id,
    fiscal_year_id, name, requested_amount, justification, status, evidence_url
  ) VALUES (
    'activity', 1, 'equipment', 'a1831000-0000-4000-8000-000000000009',
    'a1830000-0000-4000-8000-000000000001', 2099, 'insert probe', 1, 'r', 'pending', p_path
  );
  RETURN 'ok';
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE || ':' || SQLERRM;
END;
$$;

-- ---------------------------------------------------------------------------
-- Schema, ACLs, and trigger order
-- ---------------------------------------------------------------------------
SELECT ok(
  (SELECT relrowsecurity FROM pg_class WHERE oid = 'public.receipt_upload_intents'::regclass),
  'receipt_upload_intents has row level security enabled'
);
SELECT is_empty(
  $$SELECT policyname FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'receipt_upload_intents'$$,
  'receipt_upload_intents has no policies'
);
SELECT ok(
  NOT has_table_privilege('anon', 'public.receipt_upload_intents', 'SELECT')
    AND NOT has_table_privilege('authenticated', 'public.receipt_upload_intents', 'SELECT')
    AND NOT has_table_privilege('authenticated', 'public.receipt_upload_intents', 'INSERT')
    AND NOT has_table_privilege('authenticated', 'public.receipt_upload_intents', 'UPDATE'),
  'anon and authenticated have no table privileges on receipt_upload_intents'
);
SELECT ok(
  has_table_privilege('service_role', 'public.receipt_upload_intents', 'SELECT')
    AND has_table_privilege('service_role', 'public.receipt_upload_intents', 'INSERT')
    AND has_table_privilege('service_role', 'public.receipt_upload_intents', 'UPDATE')
    AND NOT has_table_privilege('service_role', 'public.receipt_upload_intents', 'DELETE'),
  'service_role can select, insert, and update intents but not delete them'
);
SELECT ok(
  NOT has_function_privilege('anon', 'public.mark_receipt_upload_verified(text, uuid)', 'EXECUTE')
    AND NOT has_function_privilege('authenticated', 'public.mark_receipt_upload_verified(text, uuid)', 'EXECUTE')
    AND has_function_privilege('service_role', 'public.mark_receipt_upload_verified(text, uuid)', 'EXECUTE'),
  'only service_role executes mark_receipt_upload_verified'
);
SELECT ok(
  NOT has_function_privilege('anon', 'public.list_receipt_cleanup_candidates(interval, integer)', 'EXECUTE')
    AND NOT has_function_privilege('authenticated', 'public.list_receipt_cleanup_candidates(interval, integer)', 'EXECUTE')
    AND has_function_privilege('service_role', 'public.list_receipt_cleanup_candidates(interval, integer)', 'EXECUTE'),
  'only service_role executes list_receipt_cleanup_candidates'
);
SELECT ok(
  NOT has_function_privilege('anon', 'private.assert_receipt_attachable(text)', 'EXECUTE')
    AND NOT has_function_privilege('authenticated', 'private.assert_receipt_attachable(text)', 'EXECUTE')
    AND NOT has_function_privilege('anon', 'private.guard_receipt_attachment()', 'EXECUTE')
    AND NOT has_function_privilege('authenticated', 'private.guard_receipt_attachment()', 'EXECUTE')
    AND NOT has_function_privilege('authenticated', 'private.receipt_mime_for_extension(text)', 'EXECUTE'),
  'the private guard functions are not executable by anon or authenticated'
);
SELECT is(
  (SELECT array_agg(tgname::text ORDER BY tgname::text COLLATE "C") FROM pg_trigger
    WHERE tgrelid = 'public.transactions'::regclass AND NOT tgisinternal
      AND (tgtype & 2) = 2 AND tgname::text COLLATE "C" >= 'zy_guard_receipt_attachment'),
  ARRAY['zy_guard_receipt_attachment', 'zz_transactions_version'],
  'transactions: the guard fires after every other BEFORE trigger except the version trigger'
);
SELECT is(
  (SELECT array_agg(tgname::text ORDER BY tgname::text COLLATE "C") FROM pg_trigger
    WHERE tgrelid = 'public.subsidy_items'::regclass AND NOT tgisinternal
      AND (tgtype & 2) = 2 AND tgname::text COLLATE "C" >= 'zy_guard_receipt_attachment'),
  ARRAY['zy_guard_receipt_attachment', 'zz_subsidy_items_version'],
  'subsidy_items: the guard fires after every other BEFORE trigger except the version trigger'
);
SELECT is(
  ARRAY[private.receipt_mime_for_extension('jpg'), private.receipt_mime_for_extension('PDF'),
    private.receipt_mime_for_extension('heic')],
  ARRAY['image/jpeg', 'application/pdf', 'image/heic'],
  'the extension map resolves known extensions case-insensitively'
);
SELECT ok(
  private.receipt_mime_for_extension('jpeg') IS NULL
    AND private.receipt_mime_for_extension('txt') IS NULL
    AND private.receipt_mime_for_extension(NULL) IS NULL,
  'unknown, aliased, and NULL extensions have no MIME'
);
SELECT throws_ok(
  $$INSERT INTO public.receipt_upload_intents (path, owner_id, expected_size, expected_mime, expires_at)
    VALUES ('a1830000-0000-4000-8000-000000000002/x.png', 'a1830000-0000-4000-8000-000000000001',
      1, 'image/png', now())$$,
  '23514', NULL, 'an intent path must start with its owner id'
);
SELECT throws_ok(
  $$INSERT INTO public.receipt_upload_intents (path, owner_id, expected_size, expected_mime, expires_at)
    VALUES ('a1830000-0000-4000-8000-000000000001/x.png', 'a1830000-0000-4000-8000-000000000001',
      0, 'image/png', now())$$,
  '23514', NULL, 'an intent expected size must be positive'
);

-- ---------------------------------------------------------------------------
-- Member (restricted writer): transactions.receipt_url UPDATE
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('a1830000-0000-4000-8000-000000000001');

SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000001/missing.png'),
  '23514:receipt_object_missing', 'transactions: a nonexistent own-prefix path is rejected');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000002/ok.png'),
  '42501:transactions: receipt_url outside caller prefix',
  'transactions: a foreign path keeps the existing prefix error (guard fires after it)');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000001/big.png'),
  '23514:receipt_object_invalid', 'transactions: an object over the bucket size limit is rejected');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000001/zero.png'),
  '23514:receipt_object_invalid', 'transactions: a zero-byte object is rejected');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000001/negative.png'),
  '23514:receipt_object_invalid', 'transactions: a negative size is rejected');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000001/fraction.png'),
  '23514:receipt_object_invalid', 'transactions: a non-integer size is rejected');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000001/string-size.png'),
  '23514:receipt_object_invalid', 'transactions: a size that is a JSON string is rejected');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000001/no-size.png'),
  '23514:receipt_object_invalid', 'transactions: missing size metadata fails closed');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000001/no-mime.png'),
  '23514:receipt_object_invalid', 'transactions: missing MIME metadata fails closed');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000001/empty-meta.png'),
  '23514:receipt_object_invalid', 'transactions: empty metadata fails closed');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000001/html.png'),
  '23514:receipt_object_invalid', 'transactions: a MIME outside the bucket allowlist is rejected');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000001/mismatch.png'),
  '23514:receipt_object_invalid', 'transactions: a MIME that differs from the extension is rejected');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000001/notes.txt'),
  '23514:receipt_object_invalid', 'transactions: an extension without a known MIME is rejected');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000001/noext'),
  '23514:receipt_object_invalid', 'transactions: a path without an extension is rejected');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000001/dup.png'),
  '23514:receipt_object_invalid', 'transactions: every object row with the name must be valid');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000001/unverified.png'),
  '23514:receipt_upload_unverified', 'transactions: an unverified intent is rejected');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000001/deleted-intent.png'),
  '23514:receipt_upload_unverified', 'transactions: a deleted intent is rejected');
SELECT is(pg_temp.tx_set('https://example.test/storage/v1/object/sign/receipts/a1830000-0000-4000-8000-000000000001/ok.png'),
  '42501:transactions: receipt_url outside caller prefix', 'transactions: a new full URL value is rejected');

SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000001/ok.png'),
  'ok', 'transactions: a valid legacy object (no intent) is accepted');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000001/verified.png'),
  'ok', 'transactions: an object with a verified intent is accepted');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000001/max.png'),
  'ok', 'transactions: an object at exactly the size limit is accepted');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000001/doc.pdf'),
  'ok', 'transactions: a PDF object with a matching MIME is accepted');
SELECT is(pg_temp.tx_set(NULL), 'ok', 'transactions: clearing receipt_url is allowed');

-- INSERT
SELECT is(pg_temp.tx_insert('a1830000-0000-4000-8000-000000000001/missing.png'),
  '23514:receipt_object_missing', 'transactions INSERT: a nonexistent own-prefix path is rejected');
SELECT is(pg_temp.tx_insert('a1830000-0000-4000-8000-000000000001/unverified.png'),
  '23514:receipt_upload_unverified', 'transactions INSERT: an unverified intent is rejected');
SELECT is(pg_temp.tx_insert('a1830000-0000-4000-8000-000000000001/mismatch.png'),
  '23514:receipt_object_invalid', 'transactions INSERT: a MIME/extension mismatch is rejected');
SELECT is(pg_temp.tx_insert('a1830000-0000-4000-8000-000000000001/verified.png'),
  'ok', 'transactions INSERT: a verified intent object is accepted');
SELECT is(pg_temp.tx_insert(NULL), 'ok', 'transactions INSERT: no receipt is accepted');

-- Unchanged legacy values and clearing
SELECT lives_ok(
  $$UPDATE public.transactions SET description = 'legacy root path edited'
    WHERE id = 'a1834000-0000-4000-8000-000000000002'$$,
  'an unchanged legacy root-level path does not block other edits'
);
SELECT lives_ok(
  $$UPDATE public.transactions SET amount = -1500
    WHERE id = 'a1834000-0000-4000-8000-000000000003'$$,
  'an unchanged legacy full URL does not block other edits'
);
SELECT lives_ok(
  $$UPDATE public.transactions SET description = 'legacy invalid object edited'
    WHERE id = 'a1834000-0000-4000-8000-000000000004'$$,
  'an unchanged value pointing at an object that is now invalid does not block other edits'
);
SELECT lives_ok(
  $$UPDATE public.transactions SET receipt_url = NULL
    WHERE id = 'a1834000-0000-4000-8000-000000000002'$$,
  'a legacy path can be cleared'
);
SELECT is(
  (SELECT receipt_url FROM public.transactions WHERE id = 'a1834000-0000-4000-8000-000000000002'),
  NULL::text, 'the cleared legacy path is persisted as NULL'
);

-- ---------------------------------------------------------------------------
-- Member: subsidy_items.evidence_url / receipt_url
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.item_evidence_set('a1830000-0000-4000-8000-000000000001/missing.png'),
  '23514:receipt_object_missing', 'subsidy evidence: a nonexistent own-prefix path is rejected');
SELECT matches(pg_temp.item_evidence_set('a1830000-0000-4000-8000-000000000002/ok.png'),
  '^42501:', 'subsidy evidence: a foreign path is rejected with the existing 42501');
SELECT is(pg_temp.item_evidence_set('a1830000-0000-4000-8000-000000000001/big.png'),
  '23514:receipt_object_invalid', 'subsidy evidence: an oversized object is rejected');
SELECT is(pg_temp.item_evidence_set('a1830000-0000-4000-8000-000000000001/html.png'),
  '23514:receipt_object_invalid', 'subsidy evidence: a disallowed MIME is rejected');
SELECT is(pg_temp.item_evidence_set('a1830000-0000-4000-8000-000000000001/mismatch.png'),
  '23514:receipt_object_invalid', 'subsidy evidence: a MIME/extension mismatch is rejected');
SELECT is(pg_temp.item_evidence_set('a1830000-0000-4000-8000-000000000001/unverified.png'),
  '23514:receipt_upload_unverified', 'subsidy evidence: an unverified intent is rejected');
SELECT is(pg_temp.item_evidence_set('a1830000-0000-4000-8000-000000000001/deleted-intent.png'),
  '23514:receipt_upload_unverified', 'subsidy evidence: a deleted intent is rejected');
SELECT is(pg_temp.item_evidence_set('a1830000-0000-4000-8000-000000000001/ok.png'),
  'ok', 'subsidy evidence: a valid legacy object is accepted');
SELECT is(pg_temp.item_evidence_set('a1830000-0000-4000-8000-000000000001/verified.png'),
  'ok', 'subsidy evidence: a verified intent object is accepted');
SELECT is(pg_temp.item_evidence_set(NULL), 'ok', 'subsidy evidence: clearing is allowed');

SELECT is(pg_temp.item_receipt_set('a1830000-0000-4000-8000-000000000001/missing.png'),
  '23514:receipt_object_missing', 'subsidy receipt: a nonexistent own-prefix path is rejected');
SELECT matches(pg_temp.item_receipt_set('a1830000-0000-4000-8000-000000000002/ok.png'),
  '^42501:', 'subsidy receipt: a foreign path is rejected with the existing 42501');
SELECT is(pg_temp.item_receipt_set('a1830000-0000-4000-8000-000000000001/zero.png'),
  '23514:receipt_object_invalid', 'subsidy receipt: a zero-byte object is rejected');
SELECT is(pg_temp.item_receipt_set('a1830000-0000-4000-8000-000000000001/unverified.png'),
  '23514:receipt_upload_unverified', 'subsidy receipt: an unverified intent is rejected');
SELECT is(pg_temp.item_receipt_set('a1830000-0000-4000-8000-000000000001/ok.png'),
  'ok', 'subsidy receipt: a valid legacy object is accepted');
SELECT is(pg_temp.item_receipt_set(NULL), 'ok', 'subsidy receipt: clearing is allowed');

SELECT is(pg_temp.item_insert('a1830000-0000-4000-8000-000000000001/missing.png'),
  '23514:receipt_object_missing', 'subsidy INSERT: a nonexistent own-prefix evidence path is rejected');
SELECT is(pg_temp.item_insert('a1830000-0000-4000-8000-000000000001/unverified.png'),
  '23514:receipt_upload_unverified', 'subsidy INSERT: an unverified intent is rejected');
SELECT is(pg_temp.item_insert('a1830000-0000-4000-8000-000000000001/verified.png'),
  'ok', 'subsidy INSERT: a verified intent object is accepted');
SELECT lives_ok(
  $$UPDATE public.subsidy_items SET name = 'legacy evidence edited'
    WHERE id = 'a1835000-0000-4000-8000-000000000003'$$,
  'an unchanged legacy evidence path does not block other edits'
);
SELECT lives_ok(
  $$UPDATE public.subsidy_items SET evidence_url = NULL
    WHERE id = 'a1835000-0000-4000-8000-000000000003'$$,
  'a legacy evidence path can be cleared'
);

-- ---------------------------------------------------------------------------
-- SECURITY DEFINER RPC: update_own_subsidy_item (current_user is postgres inside)
-- ---------------------------------------------------------------------------
SELECT throws_ok(
  $$SELECT public.update_own_subsidy_item('a1835000-0000-4000-8000-000000000002', 'approved',
    '{"receipt_url":"a1830000-0000-4000-8000-000000000001/missing.png"}'::jsonb)$$,
  '23514', 'receipt_object_missing',
  'update_own_subsidy_item: a nonexistent own-prefix receipt path is rejected inside the RPC'
);
SELECT throws_ok(
  $$SELECT public.update_own_subsidy_item('a1835000-0000-4000-8000-000000000002', 'approved',
    '{"receipt_url":"a1830000-0000-4000-8000-000000000001/unverified.png"}'::jsonb)$$,
  '23514', 'receipt_upload_unverified',
  'update_own_subsidy_item: an unverified intent path is rejected inside the RPC'
);
SELECT is(
  (public.update_own_subsidy_item('a1835000-0000-4000-8000-000000000002', 'approved',
    '{"receipt_url":"a1830000-0000-4000-8000-000000000001/verified.png"}'::jsonb) ->> 'new_receipt_url'),
  'a1830000-0000-4000-8000-000000000001/verified.png',
  'update_own_subsidy_item: a verified upload is accepted inside the RPC'
);
SELECT throws_ok(
  $$SELECT public.update_own_subsidy_item('a1835000-0000-4000-8000-000000000001', 'pending',
    '{"evidence_url":"a1830000-0000-4000-8000-000000000001/missing.png"}'::jsonb)$$,
  '23514', 'receipt_object_missing',
  'update_own_subsidy_item: a nonexistent evidence path is rejected inside the RPC'
);

RESET ROLE;

-- A definer-context writer that still carries end-user claims is guarded too.
SELECT pg_temp.act('a1830000-0000-4000-8000-000000000001');
SELECT throws_ok(
  $$UPDATE public.transactions SET receipt_url = 'a1830000-0000-4000-8000-000000000001/missing.png'
    WHERE id = 'a1834000-0000-4000-8000-000000000001'$$,
  '23514', 'receipt_object_missing',
  'a postgres session that carries end-user claims is guarded (the SECURITY DEFINER case)'
);

-- ---------------------------------------------------------------------------
-- Admin and 会計 direct writes: own prefix only, existence and metadata too
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('a1830000-0000-4000-8000-000000000004');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000002/ok.png'),
  '42501:receipt_not_owned', 'admin: a path under another user''s prefix is rejected');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000001/ok.png'),
  '42501:receipt_not_owned', 'admin: a member''s valid path is rejected too');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000004/missing.png'),
  '23514:receipt_object_missing', 'admin: a nonexistent own-prefix path is rejected');
SELECT is(pg_temp.item_receipt_set('a1830000-0000-4000-8000-000000000001/ok.png'),
  '42501:receipt_not_owned', 'admin: a foreign path on a subsidy item is rejected');
SELECT is(pg_temp.item_evidence_set('a1830000-0000-4000-8000-000000000004/missing.png'),
  '23514:receipt_object_missing', 'admin: a nonexistent evidence path is rejected');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000004/ok.png'),
  'ok', 'admin: a valid own-prefix object is accepted');

SELECT pg_temp.act('a1830000-0000-4000-8000-000000000003');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000002/ok.png'),
  '42501:receipt_not_owned', '会計: a path under another user''s prefix is rejected');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000003/missing.png'),
  '23514:receipt_object_missing', '会計: a nonexistent own-prefix path is rejected');
SELECT is(pg_temp.item_receipt_set('a1830000-0000-4000-8000-000000000002/ok.png'),
  '42501:receipt_not_owned', '会計: a foreign path on a subsidy item is rejected');
SELECT is(pg_temp.tx_set('a1830000-0000-4000-8000-000000000003/ok.png'),
  'ok', '会計: a valid own-prefix object is accepted');

-- create_transfer (SECURITY DEFINER, no check of its own) as 会計.
SELECT throws_ok(
  $$SELECT public.create_transfer('2097-05-01', 700, 'a1833000-0000-4000-8000-000000000001',
    'a1833000-0000-4000-8000-000000000002', 'rag transfer foreign',
    'a1830000-0000-4000-8000-000000000002/ok.png', NULL, NULL)$$,
  '42501', 'receipt_not_owned', 'create_transfer: a foreign receipt path is rejected'
);
SELECT throws_ok(
  $$SELECT public.create_transfer('2097-05-01', 700, 'a1833000-0000-4000-8000-000000000001',
    'a1833000-0000-4000-8000-000000000002', 'rag transfer missing',
    'a1830000-0000-4000-8000-000000000003/missing.png', NULL, NULL)$$,
  '23514', 'receipt_object_missing', 'create_transfer: a nonexistent own-prefix receipt path is rejected'
);
SELECT lives_ok(
  $$SELECT public.create_transfer('2097-05-01', 700, 'a1833000-0000-4000-8000-000000000001',
    'a1833000-0000-4000-8000-000000000002', 'rag transfer valid',
    'a1830000-0000-4000-8000-000000000003/ok.png', NULL, NULL)$$,
  'create_transfer: a valid own-prefix receipt path is accepted'
);
SELECT is(
  (SELECT count(*) FROM public.transactions
    WHERE description = 'rag transfer valid'
      AND receipt_url = 'a1830000-0000-4000-8000-000000000003/ok.png'),
  2::bigint, 'both transfer legs carry the validated receipt path'
);
SELECT is(
  (SELECT count(*) FROM public.transactions WHERE description IN ('rag transfer foreign', 'rag transfer missing')),
  0::bigint, 'rejected transfers leave no legs behind'
);

-- Anonymous callers cannot read or write the intents table.
SELECT throws_ok(
  $$SELECT count(*) FROM public.receipt_upload_intents$$,
  '42501', NULL, 'authenticated cannot select receipt_upload_intents'
);
RESET ROLE;
SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claims', '{"role":"anon"}', true);
SELECT throws_ok(
  $$SELECT count(*) FROM public.receipt_upload_intents$$,
  '42501', NULL, 'anon cannot select receipt_upload_intents'
);
RESET ROLE;

-- ---------------------------------------------------------------------------
-- service_role and postgres without a user are exempt
-- ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claims', '', true);
SET LOCAL ROLE service_role;
SELECT lives_ok(
  $$UPDATE public.transactions SET receipt_url = 'nonexistent/anything.png'
    WHERE id = 'a1834000-0000-4000-8000-000000000001'$$,
  'service_role can write a path that has no object'
);
SELECT lives_ok(
  $$UPDATE public.subsidy_items SET evidence_url = 'a1830000-0000-4000-8000-000000000002/anything.png'
    WHERE id = 'a1835000-0000-4000-8000-000000000001'$$,
  'service_role can write a foreign path on a subsidy item'
);
RESET ROLE;
SELECT lives_ok(
  $$UPDATE public.transactions SET receipt_url = 'seed/fake-receipt.png'
    WHERE id = 'a1834000-0000-4000-8000-000000000001'$$,
  'postgres without end-user claims (seeds, migrations) can write a path that has no object'
);

-- ---------------------------------------------------------------------------
-- mark_receipt_upload_verified
-- ---------------------------------------------------------------------------
INSERT INTO public.receipt_upload_intents
  (path, owner_id, expected_size, expected_mime, created_at, expires_at, verified_at, deleted_at)
VALUES
  ('a1830000-0000-4000-8000-000000000001/m-fresh.png', 'a1830000-0000-4000-8000-000000000001',
   1000, 'image/png', now() - interval '10 minutes', now() + interval '2 hours', NULL, NULL),
  ('a1830000-0000-4000-8000-000000000001/m-done.png', 'a1830000-0000-4000-8000-000000000001',
   1000, 'image/png', now() - interval '10 minutes', now() + interval '2 hours',
   now() - interval '5 minutes', NULL),
  ('a1830000-0000-4000-8000-000000000001/m-claimed.png', 'a1830000-0000-4000-8000-000000000001',
   1000, 'image/png', now() - interval '10 minutes', now() + interval '2 hours', NULL, NULL),
  ('a1830000-0000-4000-8000-000000000001/m-deleted.png', 'a1830000-0000-4000-8000-000000000001',
   1000, 'image/png', now() - interval '10 minutes', now() + interval '2 hours', NULL, now()),
  ('a1830000-0000-4000-8000-000000000001/m-owner.png', 'a1830000-0000-4000-8000-000000000001',
   1000, 'image/png', now() - interval '10 minutes', now() + interval '2 hours', NULL, NULL);
INSERT INTO public.receipt_cleanup_claims (path, owner_id) VALUES
  ('a1830000-0000-4000-8000-000000000001/m-claimed.png', 'a1830000-0000-4000-8000-000000000001');

SET LOCAL ROLE service_role;
SELECT is(
  public.mark_receipt_upload_verified('a1830000-0000-4000-8000-000000000001/m-fresh.png',
    'a1830000-0000-4000-8000-000000000001'),
  true, 'mark_receipt_upload_verified verifies a fresh intent'
);
SELECT ok(
  (SELECT verified_at IS NOT NULL FROM public.receipt_upload_intents
    WHERE path = 'a1830000-0000-4000-8000-000000000001/m-fresh.png'),
  'the intent now has verified_at'
);
SELECT is(
  public.mark_receipt_upload_verified('a1830000-0000-4000-8000-000000000001/m-fresh.png',
    'a1830000-0000-4000-8000-000000000001'),
  true, 'mark_receipt_upload_verified is idempotent'
);
SELECT is(
  public.mark_receipt_upload_verified('a1830000-0000-4000-8000-000000000001/m-done.png',
    'a1830000-0000-4000-8000-000000000001'),
  true, 'an already verified intent still reports verified'
);
SELECT ok(
  (SELECT verified_at = now() - interval '5 minutes' FROM public.receipt_upload_intents
    WHERE path = 'a1830000-0000-4000-8000-000000000001/m-done.png'),
  'a repeated call keeps the original verified_at'
);
SELECT is(
  public.mark_receipt_upload_verified('a1830000-0000-4000-8000-000000000001/m-owner.png',
    'a1830000-0000-4000-8000-000000000002'),
  false, 'mark_receipt_upload_verified refuses a different owner'
);
SELECT is(
  public.mark_receipt_upload_verified('a1830000-0000-4000-8000-000000000001/m-claimed.png',
    'a1830000-0000-4000-8000-000000000001'),
  false, 'mark_receipt_upload_verified refuses a path with a cleanup claim'
);
SELECT is(
  public.mark_receipt_upload_verified('a1830000-0000-4000-8000-000000000001/m-deleted.png',
    'a1830000-0000-4000-8000-000000000001'),
  false, 'mark_receipt_upload_verified refuses a deleted intent'
);
SELECT is(
  public.mark_receipt_upload_verified('a1830000-0000-4000-8000-000000000001/no-intent.png',
    'a1830000-0000-4000-8000-000000000001'),
  false, 'mark_receipt_upload_verified refuses a path without an intent'
);
RESET ROLE;
SELECT is(
  (SELECT count(*) FROM public.receipt_upload_intents
    WHERE path IN ('a1830000-0000-4000-8000-000000000001/m-owner.png',
      'a1830000-0000-4000-8000-000000000001/m-claimed.png',
      'a1830000-0000-4000-8000-000000000001/m-deleted.png')
      AND verified_at IS NOT NULL),
  0::bigint, 'refused calls verify nothing'
);

-- ---------------------------------------------------------------------------
-- list_receipt_cleanup_candidates
-- ---------------------------------------------------------------------------
INSERT INTO public.receipt_upload_intents
  (path, owner_id, expected_size, expected_mime, created_at, expires_at, verified_at, deleted_at)
SELECT 'a1830000-0000-4000-8000-000000000001/' || v.name, 'a1830000-0000-4000-8000-000000000001',
  1000, 'image/png', now() - v.age, now() - v.age + interval '2 hours', NULL,
  CASE WHEN v.name = 'c-deleted.png' THEN now() END
FROM (VALUES
  ('c-claimed.png', interval '6 hours'),
  ('c-old.png', interval '5 hours'),
  ('c-4h.png', interval '4 hours'),
  ('c-young.png', interval '2 hours'),
  ('c-deleted.png', interval '8 hours'),
  ('c-live-tx.png', interval '7 hours'),
  ('c-softdel-tx.png', interval '7 hours'),
  ('c-url-tx.png', interval '7 hours'),
  ('c-item-receipt.png', interval '7 hours'),
  ('c-item-evidence.png', interval '7 hours'),
  ('c-filing.png', interval '7 hours')
) AS v(name, age);
INSERT INTO public.receipt_cleanup_claims (path, owner_id) VALUES
  ('a1830000-0000-4000-8000-000000000001/c-claimed.png', 'a1830000-0000-4000-8000-000000000001');

INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  approval_status, created_by, financial_account_id, transaction_kind, receipt_url, deleted_at
) VALUES
  ('a1836000-0000-4000-8000-000000000001', '2099-06-01', -1, 'live ref',
   'a1831000-0000-4000-8000-000000000009', 2099, 'pending',
   'a1830000-0000-4000-8000-000000000001', 'a1833000-0000-4000-8000-000000000001', 'expense',
   'a1830000-0000-4000-8000-000000000001/c-live-tx.png', NULL),
  ('a1836000-0000-4000-8000-000000000002', '2099-06-02', -1, 'soft-deleted ref',
   'a1831000-0000-4000-8000-000000000009', 2099, 'pending',
   'a1830000-0000-4000-8000-000000000001', 'a1833000-0000-4000-8000-000000000001', 'expense',
   'a1830000-0000-4000-8000-000000000001/c-softdel-tx.png', now()),
  ('a1836000-0000-4000-8000-000000000003', '2099-06-03', -1, 'url ref',
   'a1831000-0000-4000-8000-000000000009', 2099, 'pending',
   'a1830000-0000-4000-8000-000000000001', 'a1833000-0000-4000-8000-000000000001', 'expense',
   'https://example.test/storage/v1/object/sign/receipts/a1830000-0000-4000-8000-000000000001/c-url-tx.png?token=t',
   NULL);
INSERT INTO public.subsidy_items (
  id, category, term, expense_type, accounting_group_id, applicant_id,
  fiscal_year_id, name, requested_amount, justification, status, evidence_url,
  receipt_url, approved_amount, actual_amount, deleted_at
) VALUES
  ('a1837000-0000-4000-8000-000000000001', 'activity', 1, 'equipment',
   'a1831000-0000-4000-8000-000000000009', 'a1830000-0000-4000-8000-000000000001',
   2099, 'ref receipt', 1000, 'reason', 'approved', NULL,
   'a1830000-0000-4000-8000-000000000001/c-item-receipt.png', NULL, 0, NULL),
  ('a1837000-0000-4000-8000-000000000002', 'activity', 1, 'equipment',
   'a1831000-0000-4000-8000-000000000009', 'a1830000-0000-4000-8000-000000000001',
   2099, 'ref evidence (soft-deleted)', 1000, 'reason', 'pending',
   'a1830000-0000-4000-8000-000000000001/c-item-evidence.png', NULL, NULL, 0, now());
INSERT INTO public.subsidy_item_filings (
  subsidy_item_id, filing_no, item_version, from_status, filed_by, snapshot,
  snapshot_sha256, receipt_paths, operation_id
) VALUES (
  'a1837000-0000-4000-8000-000000000001', 1, 1, 'receipt_received',
  'a1830000-0000-4000-8000-000000000003', '{"schema_version":1}'::jsonb, repeat('c', 64),
  ARRAY['a1830000-0000-4000-8000-000000000001/c-filing.png'], gen_random_uuid()
);

SET LOCAL ROLE service_role;
SELECT is(
  (SELECT array_agg(path ORDER BY created_at, path)
    FROM public.list_receipt_cleanup_candidates(interval '0 seconds', 500)
    WHERE path LIKE 'a1830000-0000-4000-8000-000000000001/c-%'),
  ARRAY['a1830000-0000-4000-8000-000000000001/c-claimed.png',
    'a1830000-0000-4000-8000-000000000001/c-old.png',
    'a1830000-0000-4000-8000-000000000001/c-4h.png'],
  'candidates exclude young, deleted, and referenced intents (live, soft-deleted, full URL, subsidy receipt and evidence, filing), oldest first'
);
SELECT is(
  (SELECT claimed FROM public.list_receipt_cleanup_candidates(interval '0 seconds', 500)
    WHERE path = 'a1830000-0000-4000-8000-000000000001/c-claimed.png'),
  true, 'a claimed path is reported as claimed'
);
SELECT is(
  (SELECT claimed FROM public.list_receipt_cleanup_candidates(interval '0 seconds', 500)
    WHERE path = 'a1830000-0000-4000-8000-000000000001/c-old.png'),
  false, 'an unclaimed path is reported as not claimed'
);
SELECT is(
  (SELECT count(*) FROM public.list_receipt_cleanup_candidates(interval '0 seconds', 500)
    WHERE path = 'a1830000-0000-4000-8000-000000000001/c-young.png'),
  0::bigint, 'a zero minimum age is raised to the 3 hour floor (signed upload tokens live about 2 hours)'
);
SELECT is(
  (SELECT array_agg(path ORDER BY created_at, path)
    FROM public.list_receipt_cleanup_candidates(interval '5 hours 30 minutes', 500)
    WHERE path LIKE 'a1830000-0000-4000-8000-000000000001/c-%'),
  ARRAY['a1830000-0000-4000-8000-000000000001/c-claimed.png'],
  'a larger minimum age is honoured'
);
SELECT is(
  (SELECT count(*) FROM public.list_receipt_cleanup_candidates(interval '24 hours', 500)
    WHERE path LIKE 'a1830000-0000-4000-8000-000000000001/c-%'),
  0::bigint, 'a 24 hour minimum age excludes intents younger than that'
);
SELECT is(
  (SELECT verified_at FROM public.list_receipt_cleanup_candidates(interval '0 seconds', 500)
    WHERE path = 'a1830000-0000-4000-8000-000000000001/c-old.png'),
  NULL::timestamptz, 'verified_at is reported (NULL for an unverified intent)'
);
RESET ROLE;

-- Limit clamp: 1..500.
INSERT INTO public.receipt_upload_intents
  (path, owner_id, expected_size, expected_mime, created_at, expires_at)
SELECT 'a1830000-0000-4000-8000-000000000001/bulk-' || n || '.png',
  'a1830000-0000-4000-8000-000000000001', 1000, 'image/png',
  now() - interval '10 hours' - n * interval '1 second', now() - interval '8 hours'
FROM generate_series(1, 600) AS n;
SET LOCAL ROLE service_role;
SELECT is(
  (SELECT count(*) FROM public.list_receipt_cleanup_candidates(interval '0 seconds', 100000)),
  500::bigint, 'the limit is clamped to at most 500 rows'
);
SELECT is(
  (SELECT count(*) FROM public.list_receipt_cleanup_candidates(interval '0 seconds', 0)),
  1::bigint, 'a zero limit is raised to 1 row'
);
SELECT is(
  (SELECT count(*) FROM public.list_receipt_cleanup_candidates(interval '0 seconds', -7)),
  1::bigint, 'a negative limit is raised to 1 row'
);
SELECT is(
  (SELECT count(*) FROM public.list_receipt_cleanup_candidates(interval '0 seconds', 25)),
  25::bigint, 'a limit inside the range is honoured'
);
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
