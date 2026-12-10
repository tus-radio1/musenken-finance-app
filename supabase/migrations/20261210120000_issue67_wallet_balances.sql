-- Issue #67: real per-wallet balances for the club-wide ledger.
--
-- get_wallet_balances(p_fiscal_year_id) returns one row per wallet in
-- public.financial_accounts (active, inactive and zero-balance wallets alike)
-- with the cumulative sum of public.transactions.amount booked to it.
--
-- Definition (decided 2026-12-10, docs/club-wide-ledger-spec.md):
--   * Scope: every accounting group (club and every team), every fiscal year,
--     grouped by financial_account_id. There is no group filter.
--   * Statuses: approval onward only -- accepted, approved, receipt_received,
--     refunded, received. pending and rejected rows are excluded, and so are
--     soft-deleted rows (deleted_at IS NOT NULL). Both legs of a transfer are
--     ordinary rows and are counted, so a transfer moves money between wallets
--     without changing the total.
--   * Cut-off (balance as of the end of the selected fiscal year):
--       - a row with fiscal_year_id counts when fiscal_year_id <= p_fiscal_year_id
--         (fiscal_years.year is the fiscal year number, so it orders years);
--         this is the same assignment the ledger uses to list a row in a year;
--       - a row with fiscal_year_id IS NULL counts when its date is on or before
--         the selected fiscal year's end_date;
--       - p_fiscal_year_id IS NULL means no cut-off (every year).
--     An unknown p_fiscal_year_id raises P0002 rather than silently returning
--     an all-time balance.
--   * Legacy subsidy virtual rows are not transactions, so they never count.
--     Real transactions linked to subsidy items are real money and do count.
--
-- Access: SECURITY INVOKER, so the caller's RLS still applies to every row
-- read. The function additionally refuses callers who may not view the club
-- ledger (public.can_view_club_ledger(): admin, 会計, 部長, 副部長, active and
-- not Tier 7) with 42501, because a non-officer would otherwise get a silently
-- partial sum over only the rows RLS lets them see.

BEGIN;

CREATE OR REPLACE FUNCTION public.get_wallet_balances(p_fiscal_year_id integer DEFAULT NULL)
RETURNS TABLE(id uuid, name text, is_active boolean, balance bigint)
LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path = ''
AS $function$
DECLARE
  v_end_date date;
BEGIN
  IF NOT COALESCE(public.can_view_club_ledger(), false) THEN
    RAISE EXCEPTION 'Club ledger permission required' USING ERRCODE = '42501';
  END IF;

  IF p_fiscal_year_id IS NOT NULL THEN
    SELECT fy.end_date INTO v_end_date
    FROM public.fiscal_years AS fy
    WHERE fy.year = p_fiscal_year_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Fiscal year not found' USING ERRCODE = 'P0002';
    END IF;
  END IF;

  RETURN QUERY
  SELECT fa.id, fa.name, fa.is_active,
    COALESCE(SUM(t.amount), 0)::bigint AS balance
  FROM public.financial_accounts AS fa
  LEFT JOIN public.transactions AS t
    ON t.financial_account_id = fa.id
    AND t.deleted_at IS NULL
    AND t.approval_status IN ('accepted', 'approved', 'receipt_received', 'refunded', 'received')
    AND (
      p_fiscal_year_id IS NULL
      OR (t.fiscal_year_id IS NOT NULL AND t.fiscal_year_id <= p_fiscal_year_id)
      OR (t.fiscal_year_id IS NULL AND t.date <= v_end_date)
    )
  GROUP BY fa.id, fa.name, fa.is_active, fa.display_order
  ORDER BY fa.display_order, fa.name, fa.id;
END;
$function$;

COMMENT ON FUNCTION public.get_wallet_balances(integer) IS
  'Issue #67: cumulative balance per wallet across all groups as of the end of the given fiscal year '
  '(fiscal_year_id <= p, or date <= that year''s end_date when fiscal_year_id is NULL; NULL p = no cut-off). '
  'Counts accepted/approved/receipt_received/refunded/received, non-deleted rows, transfers included. '
  'Club-ledger viewers only.';

ALTER FUNCTION public.get_wallet_balances(integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_wallet_balances(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_wallet_balances(integer) TO authenticated;

COMMIT;
