-- Issue #86: accounting_groups.type was free text, so a typo or an unknown
-- value (e.g. 'future_type', '部門') silently became a restricted group that no
-- one but officers could see. Constrain the column to the known values and make
-- sure the single club-wide group (type = 'club') cannot be duplicated.
--
-- Visibility semantics are unchanged:
--   'club'    officers only (the one club-wide group)
--   'general' open to all active members (NULL is legacy-open, still allowed)
--   'team'    restricted to members whose role maps to the group, plus officers
--
-- 'club' is seeded, never user-created, so create_accounting_group accepts only
-- 'general' and 'team'. Admin / 会計 can still write the table directly through
-- PostgREST, which is why the guard lives in the table, not only in the RPC.

BEGIN;

ALTER TABLE public.accounting_groups
  ADD CONSTRAINT accounting_groups_type_check
  CHECK (type IN ('general', 'team', 'club'));

-- Several functions pick the club group with `WHERE type = 'club' LIMIT 1`.
CREATE UNIQUE INDEX accounting_groups_single_club
  ON public.accounting_groups ((type))
  WHERE type = 'club';

-- Same definition as the latest one (20261204160000 plus the Tier 7 guard that
-- 20261204180000 injected); only the p_type validation is new.
CREATE OR REPLACE FUNCTION public.create_accounting_group(
  p_name text,
  p_type text,
  p_fiscal_year integer DEFAULT NULL,
  p_amount integer DEFAULT 0,
  p_carryover_amount integer DEFAULT 0
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid;
  v_admin boolean;
  v_accounting boolean;
  v_is_current boolean;
  v_group_id uuid;

BEGIN
  IF public.password_change_pending() THEN
    RAISE EXCEPTION 'Password change required' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NOT NULL AND public.is_tier7() THEN
    RAISE EXCEPTION 'Tier 7 users cannot perform financial or administrative mutations' USING ERRCODE = '42501';
  END IF;
  IF public.password_change_pending() THEN
    RAISE EXCEPTION 'Password change required' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NULL OR auth.role() IS DISTINCT FROM 'authenticated' THEN
    RAISE EXCEPTION 'Authenticated user required' USING ERRCODE = '42501';
  END IF;
  v_actor := auth.uid();
  IF p_name IS NULL OR pg_catalog.char_length(p_name) NOT BETWEEN 1 AND 100
     OR p_type IS NULL OR pg_catalog.char_length(p_type) NOT BETWEEN 1 AND 100
     OR p_amount IS NULL OR p_carryover_amount IS NULL THEN
    RAISE EXCEPTION 'Invalid accounting group input' USING ERRCODE = '22023';
  END IF;
  IF p_type NOT IN ('general', 'team') THEN
    RAISE EXCEPTION 'Invalid accounting group type: only general or team can be created' USING ERRCODE = '22023';
  END IF;
  v_admin := public.is_admin();
  v_accounting := public.has_role('会計');
  IF NOT (v_admin OR v_accounting) THEN
    RAISE EXCEPTION 'Group management permission required' USING ERRCODE = '42501';
  END IF;
  IF p_fiscal_year IS NOT NULL THEN
    LOCK TABLE public.fiscal_years IN SHARE MODE;
    SELECT fy.is_current INTO v_is_current
    FROM public.fiscal_years AS fy WHERE fy.year = p_fiscal_year;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Fiscal year not found' USING ERRCODE = 'P0002';
    END IF;
    IF NOT v_admin AND v_is_current IS DISTINCT FROM true THEN
      RAISE EXCEPTION 'Budget permission required' USING ERRCODE = '42501';
    END IF;
  END IF;

  INSERT INTO public.accounting_groups (name, type, is_active)
  VALUES (p_name, p_type, true)
  RETURNING id INTO v_group_id;
  IF p_fiscal_year IS NOT NULL THEN
    INSERT INTO public.budgets (accounting_group_id, fiscal_year_id, amount, carryover_amount)
    VALUES (v_group_id, p_fiscal_year, p_amount, p_carryover_amount);
  END IF;
  RETURN v_group_id;
END;
$function$;

ALTER FUNCTION public.create_accounting_group(text, text, integer, integer, integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.create_accounting_group(text, text, integer, integer, integer) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.create_accounting_group(text, text, integer, integer, integer) TO authenticated;

COMMIT;
