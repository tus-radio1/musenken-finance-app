-- Issue #85: sort /applications by the magnitude of a transaction's amount.
--
-- Expenses are stored as negative amounts, so ordering by the raw column puts
-- the largest expense first when ascending. The screen has always sorted by
-- absolute value; with the sort moving to the server, PostgREST needs something
-- it can ORDER BY. A function that takes a table row and returns a scalar is a
-- PostgREST "computed field": `order=amount_abs.desc` works without changing
-- the table, its triggers or its RLS policies.
--
-- SECURITY INVOKER (the default) and IMMUTABLE: it only reads the row passed in,
-- so it exposes nothing the caller could not already select. EXECUTE is limited
-- to authenticated, like the other read helpers.

BEGIN;

CREATE OR REPLACE FUNCTION public.amount_abs(t public.transactions)
RETURNS integer
LANGUAGE sql IMMUTABLE SECURITY INVOKER SET search_path = ''
AS $function$
  SELECT pg_catalog.abs(t.amount);
$function$;

REVOKE ALL ON FUNCTION public.amount_abs(public.transactions) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.amount_abs(public.transactions) TO authenticated;

COMMIT;
