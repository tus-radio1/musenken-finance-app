-- PR2c: close direct Data API status writes after the RPC-based application
-- release is live. Keep table UPDATE grants so metadata and receipt edits keep
-- working, and leave trusted maintenance / RPC owner writes available.
BEGIN;

CREATE FUNCTION private.guard_subsidy_items_status_write()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  IF current_user IN ('authenticated', 'anon') THEN
    IF TG_OP = 'INSERT' AND NEW.status IS DISTINCT FROM 'pending' THEN
      RAISE EXCEPTION 'subsidy_status_rpc_required'
        USING ERRCODE = '42501';
    ELSIF TG_OP = 'UPDATE' AND NEW.status IS DISTINCT FROM OLD.status THEN
      RAISE EXCEPTION 'subsidy_status_rpc_required'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

ALTER FUNCTION private.guard_subsidy_items_status_write() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.guard_subsidy_items_status_write()
  FROM PUBLIC, anon, authenticated, service_role;

-- PostgreSQL orders same-kind triggers by name. Run this before #84's
-- privileged-writer early return and PR4's linked-item guards. The SECURITY
-- DEFINER status RPC runs as postgres and therefore passes this API boundary.
CREATE TRIGGER a_guard_subsidy_items_status_write
  BEFORE INSERT OR UPDATE ON public.subsidy_items
  FOR EACH ROW
  EXECUTE FUNCTION private.guard_subsidy_items_status_write();

COMMIT;
