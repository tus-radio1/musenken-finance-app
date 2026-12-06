-- Issue #94: allow admins/accounting to select transaction wallets while
-- keeping applicant writes on the default cash wallet.
-- Preserve the latest transaction write guard and its existing protections.

-- Read and lock wallet state without widening financial_accounts SELECT RLS.
-- This is kept in the non-API private schema and returns only guard booleans.
CREATE OR REPLACE FUNCTION private.transaction_wallet_guard_state(p_wallet_id UUID)
RETURNS TABLE (is_active BOOLEAN, is_default_cash BOOLEAN)
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  wallet_active BOOLEAN;
  default_cash_id UUID;
BEGIN
  SELECT fa.is_active INTO wallet_active
  FROM public.financial_accounts AS fa
  WHERE fa.id = p_wallet_id
  FOR SHARE;

  IF NOT FOUND THEN
    RETURN QUERY SELECT FALSE, FALSE;
    RETURN;
  END IF;

  SELECT fa.id INTO default_cash_id
  FROM public.financial_accounts AS fa
  WHERE fa.type = 'cash' AND fa.is_active
  ORDER BY fa.display_order ASC, fa.id ASC
  LIMIT 1
  FOR SHARE;

  RETURN QUERY SELECT wallet_active, p_wallet_id = default_cash_id;
END;
$$;

ALTER FUNCTION private.transaction_wallet_guard_state(UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.transaction_wallet_guard_state(UUID) FROM PUBLIC;
GRANT USAGE ON SCHEMA private TO authenticated, anon;
GRANT EXECUTE ON FUNCTION private.transaction_wallet_guard_state(UUID) TO authenticated, anon;

CREATE OR REPLACE FUNCTION public.guard_transactions_write()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  -- Columns a creator may edit on their own pending transaction. Wallet
  -- assignment is controlled separately below.
  owner_editable CONSTANT TEXT[] := ARRAY[
    'amount', 'description', 'fiscal_year_id', 'date', 'accounting_group_id',
    'transaction_kind', 'receipt_url', 'remarks', 'updated_at'
  ];
  wallet_guard_state RECORD;
BEGIN
  -- SECURITY INVOKER: trusted service/definer paths retain their current_user.
  IF current_user NOT IN ('authenticated', 'anon') THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'UPDATE'
    AND NEW.approval_status = 'rejected'
    AND OLD.approval_status IS DISTINCT FROM 'rejected'
    AND NEW.financial_account_id IS DISTINCT FROM OLD.financial_account_id
  THEN
    RAISE EXCEPTION 'transactions: wallet change not allowed while rejecting'
      USING ERRCODE = '42501';
  END IF;

  -- Only actual destination changes are checked: historical outsider rows
  -- remain editable, including when the client resubmits the existing group.
  IF TG_OP = 'UPDATE' THEN
    IF NEW.accounting_group_id IS DISTINCT FROM OLD.accounting_group_id
      AND NOT public.can_file_into_group(NEW.accounting_group_id)
    THEN
      RAISE EXCEPTION 'transactions: destination group not allowed'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  -- Admin edit-form corrections (including self-row corrections) are allowed.
  -- Normal-flow self-approval and the break-glass audit are enforced by the app.
  IF NOT public.is_admin() THEN
    IF TG_OP = 'INSERT' THEN
      IF NEW.created_by IS DISTINCT FROM auth.uid()
        OR NEW.approval_status IS DISTINCT FROM 'pending'
        OR NEW.approved_by IS NOT NULL
        OR NEW.approved_at IS NOT NULL
        OR NEW.rejected_reason IS NOT NULL
      THEN
        RAISE EXCEPTION 'transactions: initial creator or approval fields not allowed'
          USING ERRCODE = '42501';
      END IF;
    ELSE
      IF NEW.created_by IS DISTINCT FROM OLD.created_by THEN
        RAISE EXCEPTION 'transactions: created_by reassignment requires admin'
          USING ERRCODE = '42501';
      END IF;

      IF ROW(NEW.approval_status, NEW.approved_by, NEW.approved_at, NEW.rejected_reason)
        IS DISTINCT FROM
        ROW(OLD.approval_status, OLD.approved_by, OLD.approved_at, OLD.rejected_reason)
      THEN
        IF NOT public.has_role('会計')
          OR OLD.created_by = auth.uid() OR NEW.created_by = auth.uid()
        THEN
          -- Preserve the existing API error for protected-column edits.
          RAISE EXCEPTION 'transactions: protected column changed'
            USING ERRCODE = '42501';
        END IF;

        -- A decision records the actor; an edit-form reset clears the approver.
        -- Independent approver reassignment remains admin-only.
        IF NEW.approval_status IS DISTINCT FROM OLD.approval_status THEN
          IF (NEW.approval_status IN ('approved', 'rejected')
                AND NEW.approved_by IS DISTINCT FROM auth.uid())
            OR (NEW.approval_status = 'pending' AND NEW.approved_by IS NOT NULL)
            OR (NEW.approval_status NOT IN ('pending', 'approved', 'rejected')
                AND NEW.approved_by IS DISTINCT FROM OLD.approved_by)
          THEN
            RAISE EXCEPTION 'transactions: invalid approver for status change'
              USING ERRCODE = '42501';
          END IF;
        ELSIF NEW.approved_by IS DISTINCT FROM OLD.approved_by THEN
          RAISE EXCEPTION 'transactions: approved_by reassignment requires admin'
            USING ERRCODE = '42501';
        END IF;
      END IF;
    END IF;
  END IF;

  -- Every new assignment, changed destination, and transition to approved must
  -- target an active row. The private helper locks wallet rows while bypassing
  -- financial_accounts RLS for this guard only; its boolean result does not
  -- expose row data. An unchanged inactive wallet remains valid for content
  -- edits that do not approve the transaction.
  IF TG_OP = 'INSERT'
    OR NEW.financial_account_id IS DISTINCT FROM OLD.financial_account_id
    OR (
      TG_OP = 'UPDATE'
      AND NEW.approval_status = 'approved'
      AND OLD.approval_status IS DISTINCT FROM 'approved'
    )
  THEN
    SELECT * INTO wallet_guard_state
    FROM private.transaction_wallet_guard_state(NEW.financial_account_id);

    IF NOT FOUND OR wallet_guard_state.is_active IS DISTINCT FROM TRUE THEN
      RAISE EXCEPTION 'transactions: wallet must be active'
        USING ERRCODE = '42501';
    END IF;

    -- A restricted API writer may only insert into the same active default
    -- cash wallet used by the application. No cash default fails closed.
    IF TG_OP = 'INSERT' AND public.is_restricted_api_writer()
      AND wallet_guard_state.is_default_cash IS DISTINCT FROM TRUE
    THEN
      RAISE EXCEPTION 'transactions: wallet not allowed on insert'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  -- Applicants cannot change a wallet. Accounting can correct a wallet only
  -- when both the stored and destination fiscal years are current; admins keep
  -- their existing historical correction ability.
  IF TG_OP = 'UPDATE'
    AND NEW.financial_account_id IS DISTINCT FROM OLD.financial_account_id
    AND NOT public.is_admin()
  THEN
    IF NOT public.has_role('会計')
      OR OLD.fiscal_year_id IS NULL
      OR NEW.fiscal_year_id IS NULL
      OR NOT EXISTS (
        SELECT 1 FROM public.fiscal_years AS fy
        WHERE fy.year = OLD.fiscal_year_id AND fy.is_current IS TRUE
      )
      OR NOT EXISTS (
        SELECT 1 FROM public.fiscal_years AS fy
        WHERE fy.year = NEW.fiscal_year_id AND fy.is_current IS TRUE
      )
    THEN
      RAISE EXCEPTION 'transactions: wallet correction not allowed'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  -- Non-admin accountants may choose a non-default wallet on insert only in
  -- the current fiscal year. The default cash remains backward compatible.
  IF TG_OP = 'INSERT'
    AND NOT public.is_admin()
    AND public.has_role('会計')
  THEN
    IF wallet_guard_state.is_default_cash IS DISTINCT FROM TRUE
      AND (
        NEW.fiscal_year_id IS NULL
        OR NOT EXISTS (
          SELECT 1 FROM public.fiscal_years AS fy
          WHERE fy.year = NEW.fiscal_year_id AND fy.is_current IS TRUE
        )
      )
    THEN
      RAISE EXCEPTION 'transactions: wallet assignment not allowed for fiscal year'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  IF NOT public.is_restricted_api_writer() THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF NEW.created_by IS DISTINCT FROM auth.uid()
      OR NEW.approval_status IS DISTINCT FROM 'pending'
      OR NEW.approved_by IS NOT NULL
      OR NEW.approved_at IS NOT NULL
      OR NEW.rejected_reason IS NOT NULL
      OR NEW.subsidy_item_id IS NOT NULL
      OR NEW.transfer_id IS NOT NULL
      OR NEW.deleted_at IS NOT NULL
    THEN
      RAISE EXCEPTION 'transactions: protected column set on insert'
        USING ERRCODE = '42501';
    END IF;
  ELSIF (to_jsonb(NEW) - owner_editable) IS DISTINCT FROM (to_jsonb(OLD) - owner_editable) THEN
    RAISE EXCEPTION 'transactions: protected column changed'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.transaction_kind NOT IN ('income', 'expense') THEN
    RAISE EXCEPTION 'transactions: transaction_kind not allowed'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.receipt_url IS NOT NULL
    AND (TG_OP = 'INSERT' OR NEW.receipt_url IS DISTINCT FROM OLD.receipt_url)
    AND NOT public.is_receipt_path_owned_by_caller(NEW.receipt_url)
  THEN
    RAISE EXCEPTION 'transactions: receipt_url outside caller prefix'
      USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$$;
