-- Issue #85: public.amount_abs is the PostgREST computed field /applications
-- orders by. It must return the magnitude of the amount and stay a plain,
-- invoker-rights, immutable helper that only signed-in users can execute.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT plan(11);

SELECT is(
  (SELECT p.prorettype::regtype::text FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'public.amount_abs(public.transactions)'::regprocedure),
  (SELECT a.atttypid::regtype::text FROM pg_catalog.pg_attribute AS a
   WHERE a.attrelid = 'public.transactions'::regclass AND a.attname = 'amount'),
  'amount_abs returns the same type as transactions.amount'
);
SELECT ok(
  NOT (SELECT p.prosecdef FROM pg_catalog.pg_proc AS p
       WHERE p.oid = 'public.amount_abs(public.transactions)'::regprocedure),
  'amount_abs is SECURITY INVOKER'
);
SELECT is(
  (SELECT p.provolatile FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'public.amount_abs(public.transactions)'::regprocedure),
  'i'::"char", 'amount_abs is IMMUTABLE'
);
SELECT is(
  (SELECT p.proconfig FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'public.amount_abs(public.transactions)'::regprocedure),
  ARRAY['search_path=""']::text[],
  'amount_abs pins an empty search_path'
);
SELECT ok(has_function_privilege('authenticated', 'public.amount_abs(public.transactions)', 'EXECUTE'),
  'authenticated can execute amount_abs');
SELECT ok(NOT has_function_privilege('anon', 'public.amount_abs(public.transactions)', 'EXECUTE'),
  'anon cannot execute amount_abs');

SET LOCAL ROLE authenticated;

SELECT is(
  (SELECT public.amount_abs(r) FROM jsonb_populate_record(NULL::public.transactions, '{"amount": -1500}') AS r),
  1500, 'a negative amount (expense) returns its magnitude');
SELECT is(
  (SELECT public.amount_abs(r) FROM jsonb_populate_record(NULL::public.transactions, '{"amount": 2300}') AS r),
  2300, 'a positive amount (income) is unchanged');
SELECT is(
  (SELECT public.amount_abs(r) FROM jsonb_populate_record(NULL::public.transactions, '{"amount": 0}') AS r),
  0, 'zero stays zero');

SET LOCAL ROLE anon;

SELECT throws_ok(
  $$SELECT public.amount_abs(r) FROM jsonb_populate_record(NULL::public.transactions, '{"amount": -1}') AS r$$,
  '42501', NULL, 'anon is refused');
RESET ROLE;

SELECT is(
  (SELECT count(*)::integer FROM pg_catalog.pg_proc AS p
   WHERE p.pronamespace = 'public'::regnamespace AND p.proname = 'amount_abs'),
  1, 'there is exactly one amount_abs overload');

SELECT * FROM finish();
ROLLBACK;
