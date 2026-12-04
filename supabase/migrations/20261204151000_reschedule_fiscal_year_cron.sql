-- Replace the historical HTTP job with a direct database call.
-- pg_cron is created here as it was in the original scheduling migration so
-- the same migration works on hosted and local Supabase stacks.
CREATE EXTENSION IF NOT EXISTS pg_cron SCHEMA pg_catalog;

DO $$
DECLARE
  j bigint;
BEGIN
  IF current_user <> 'postgres' THEN
    RAISE EXCEPTION 'Run scheduler migration as postgres';
  END IF;

  FOR j IN
    SELECT jobid FROM cron.job WHERE jobname = 'update-fiscal-year'
  LOOP
    PERFORM cron.unschedule(j);
  END LOOP;

  PERFORM cron.schedule(
    'update-fiscal-year',
    '0 15 31 3 *',
    'SELECT private.rollover_fiscal_year();'
  );
END;
$$;
