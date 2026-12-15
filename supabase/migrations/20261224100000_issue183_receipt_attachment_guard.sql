-- Issue #183 (PR1): receipt upload intents and a DB-level attachment guard.
--
-- A receipt path can be attached to transactions.receipt_url or
-- subsidy_items.receipt_url / evidence_url by a signed-in user only when a real
-- Storage object exists under the caller's own prefix with metadata that fits
-- the receipts bucket settings and the path extension. When an upload intent
-- exists for the path (written by the app from a later release), the upload must
-- also be verified. Without an intent the path predates #183 and only the object
-- and metadata checks apply, so the current app keeps working unchanged.

-- Probe the Storage privileges this migration relies on. On hosted Supabase the
-- migration role (postgres) also owns the SECURITY DEFINER functions below, so a
-- missing privilege fails deploy-db on staging instead of failing attachments
-- at runtime in production.
DO $probe$
BEGIN
  PERFORM 1 FROM storage.objects LIMIT 1;
  PERFORM 1 FROM storage.buckets LIMIT 1;
END
$probe$;

-- ---------------------------------------------------------------------------
-- 1. Upload intents (service-role only)
-- ---------------------------------------------------------------------------

CREATE TABLE public.receipt_upload_intents (
  path          text PRIMARY KEY,
  owner_id      uuid NOT NULL,
  expected_size bigint NOT NULL,
  expected_mime text NOT NULL,
  created_at    timestamptz NOT NULL DEFAULT now(),
  expires_at    timestamptz NOT NULL,
  verified_at   timestamptz,
  deleted_at    timestamptz,
  CONSTRAINT receipt_upload_intents_path_prefix_check
    CHECK (starts_with(path, owner_id::text || '/')),
  CONSTRAINT receipt_upload_intents_expected_size_check
    CHECK (expected_size > 0)
);

CREATE INDEX receipt_upload_intents_live_created_at_idx
  ON public.receipt_upload_intents (created_at)
  WHERE deleted_at IS NULL;

ALTER TABLE public.receipt_upload_intents OWNER TO postgres;
ALTER TABLE public.receipt_upload_intents ENABLE ROW LEVEL SECURITY;
-- service_role is revoked too: default privileges grant it ALL, and rows are
-- retired with deleted_at, never deleted.
REVOKE ALL ON public.receipt_upload_intents FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT, INSERT, UPDATE ON public.receipt_upload_intents TO service_role;

COMMENT ON TABLE public.receipt_upload_intents IS
  'One row per signed receipt upload URL issued by the app. Issuance record (expected size and MIME, owner, expiry), completion evidence (verified_at, set only by server-side completion through mark_receipt_upload_verified), and cleanup inventory (deleted_at once the unattached object was removed). No policies: service_role only. A path without a row predates #183.';

-- ---------------------------------------------------------------------------
-- 2. Extension -> MIME map (mirrors RECEIPT_MIME_EXTENSIONS in
--    lib/receipt-upload.ts; tests/lib/receipt-upload-migration.test.ts checks
--    the two stay equal)
-- ---------------------------------------------------------------------------

CREATE FUNCTION private.receipt_mime_for_extension(p_extension text)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = ''
AS $$
  SELECT CASE pg_catalog.lower(p_extension)
    WHEN 'jpg' THEN 'image/jpeg'
    WHEN 'png' THEN 'image/png'
    WHEN 'webp' THEN 'image/webp'
    WHEN 'gif' THEN 'image/gif'
    WHEN 'heic' THEN 'image/heic'
    WHEN 'heif' THEN 'image/heif'
    WHEN 'tiff' THEN 'image/tiff'
    WHEN 'bmp' THEN 'image/bmp'
    WHEN 'pdf' THEN 'application/pdf'
    ELSE NULL
  END;
$$;

ALTER FUNCTION private.receipt_mime_for_extension(text) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.receipt_mime_for_extension(text)
  FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3. Attachability check
-- ---------------------------------------------------------------------------

CREATE FUNCTION private.assert_receipt_attachable(p_path text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_limit bigint;
  v_allowed text[];
  v_bucket_found boolean;
  v_expected_mime text;
  v_intent public.receipt_upload_intents%ROWTYPE;
BEGIN
  IF NOT public.is_receipt_path_owned_by_caller(p_path) THEN
    RAISE EXCEPTION 'receipt_not_owned' USING ERRCODE = '42501',
      HINT = 'The receipt path must be under the caller''s own prefix.';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM storage.objects AS o
    WHERE o.bucket_id = 'receipts' AND o.name = p_path
  ) THEN
    RAISE EXCEPTION 'receipt_object_missing' USING ERRCODE = '23514',
      HINT = 'No uploaded file exists at the receipt path.';
  END IF;

  SELECT b.file_size_limit, b.allowed_mime_types, true
    INTO v_limit, v_allowed, v_bucket_found
    FROM storage.buckets AS b
    WHERE b.id = 'receipts';
  v_expected_mime := private.receipt_mime_for_extension(
    pg_catalog.substring(p_path, '\.([A-Za-z0-9]+)$')
  );

  -- Fail closed: a missing bucket, a NULL limit, an unknown extension, or
  -- metadata that is missing or malformed makes the object invalid. Every row
  -- with this name must pass, so a versioned duplicate cannot slip through.
  IF v_bucket_found IS NOT TRUE OR v_limit IS NULL OR v_expected_mime IS NULL
    OR EXISTS (
      SELECT 1 FROM storage.objects AS o
      WHERE o.bucket_id = 'receipts' AND o.name = p_path
        AND NOT COALESCE(
          CASE
            WHEN pg_catalog.jsonb_typeof(o.metadata -> 'size') = 'number'
              AND pg_catalog.jsonb_typeof(o.metadata -> 'mimetype') = 'string'
            THEN
              (o.metadata ->> 'size')::numeric = pg_catalog.trunc((o.metadata ->> 'size')::numeric)
              AND (o.metadata ->> 'size')::numeric > 0
              AND (o.metadata ->> 'size')::numeric <= v_limit
              AND o.metadata ->> 'mimetype' = ANY (v_allowed)
              AND o.metadata ->> 'mimetype' = v_expected_mime
            ELSE false
          END,
          false
        )
    ) THEN
    RAISE EXCEPTION 'receipt_object_invalid' USING ERRCODE = '23514',
      HINT = 'The uploaded file size or type is not acceptable for a receipt.';
  END IF;

  SELECT * INTO v_intent
    FROM public.receipt_upload_intents AS i
    WHERE i.path = p_path;
  IF FOUND AND (
    v_intent.verified_at IS NULL
    OR v_intent.deleted_at IS NOT NULL
    OR v_intent.owner_id IS DISTINCT FROM auth.uid()
  ) THEN
    RAISE EXCEPTION 'receipt_upload_unverified' USING ERRCODE = '23514',
      HINT = 'The upload has not been verified by the server.';
  END IF;
END;
$$;

ALTER FUNCTION private.assert_receipt_attachable(text) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.assert_receipt_attachable(text)
  FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4. Trigger guard on the attachment columns
-- ---------------------------------------------------------------------------

-- SECURITY DEFINER so it also runs the check inside SECURITY DEFINER RPCs,
-- where current_user is postgres. It keys on auth.uid() (JWT claims survive into
-- definer functions): service role, postgres, seeds, and migrations have no
-- user, so they are exempt. Only inserted or changed non-null values are
-- checked; unchanged legacy values and clearing to NULL always pass.
CREATE FUNCTION private.guard_receipt_attachment()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_old text;
BEGIN
  IF auth.uid() IS NULL THEN
    RETURN NEW;
  END IF;

  IF TG_TABLE_NAME = 'transactions' THEN
    v_old := CASE WHEN TG_OP = 'UPDATE' THEN OLD.receipt_url END;
    IF NEW.receipt_url IS NOT NULL
      AND (TG_OP = 'INSERT' OR NEW.receipt_url IS DISTINCT FROM v_old) THEN
      PERFORM private.assert_receipt_attachable(NEW.receipt_url);
    END IF;
  ELSIF TG_TABLE_NAME = 'subsidy_items' THEN
    v_old := CASE WHEN TG_OP = 'UPDATE' THEN OLD.receipt_url END;
    IF NEW.receipt_url IS NOT NULL
      AND (TG_OP = 'INSERT' OR NEW.receipt_url IS DISTINCT FROM v_old) THEN
      PERFORM private.assert_receipt_attachable(NEW.receipt_url);
    END IF;
    v_old := CASE WHEN TG_OP = 'UPDATE' THEN OLD.evidence_url END;
    IF NEW.evidence_url IS NOT NULL
      AND (TG_OP = 'INSERT' OR NEW.evidence_url IS DISTINCT FROM v_old) THEN
      PERFORM private.assert_receipt_attachable(NEW.evidence_url);
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

ALTER FUNCTION private.guard_receipt_attachment() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.guard_receipt_attachment()
  FROM PUBLIC, anon, authenticated;

-- BEFORE triggers fire in name order. The zy_ prefix places this guard after
-- every existing BEFORE trigger (guard_*, reject_claimed_*,
-- subsidy_purchase_direct_write_guard) and before zz_*_version, so existing
-- error messages keep their meaning: ownership, claim, and permission failures
-- surface first, and this guard adds only the existence / metadata / completion
-- checks.
CREATE TRIGGER zy_guard_receipt_attachment
  BEFORE INSERT OR UPDATE ON public.transactions
  FOR EACH ROW EXECUTE FUNCTION private.guard_receipt_attachment();

CREATE TRIGGER zy_guard_receipt_attachment
  BEFORE INSERT OR UPDATE ON public.subsidy_items
  FOR EACH ROW EXECUTE FUNCTION private.guard_receipt_attachment();

-- ---------------------------------------------------------------------------
-- 5. Service-role RPCs for the app and the cleanup runner
-- ---------------------------------------------------------------------------

-- Records that server-side completion verified the upload. Idempotent. Refuses
-- a deleted intent, a wrong owner, an unknown path, and a path with a cleanup
-- claim (a claimed path can never be attached again).
CREATE FUNCTION public.mark_receipt_upload_verified(p_path text, p_owner_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  UPDATE public.receipt_upload_intents AS i
    SET verified_at = COALESCE(i.verified_at, pg_catalog.now())
    WHERE i.path = p_path
      AND i.owner_id = p_owner_id
      AND i.deleted_at IS NULL
      AND NOT EXISTS (
        SELECT 1 FROM public.receipt_cleanup_claims AS c WHERE c.path = i.path
      );
  RETURN FOUND;
END;
$$;

ALTER FUNCTION public.mark_receipt_upload_verified(text, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.mark_receipt_upload_verified(text, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.mark_receipt_upload_verified(text, uuid)
  TO service_role;

-- Lists unattached intent paths old enough to delete. The age floor is 3 hours
-- because a signed upload token lives about 2 hours: deleting earlier lets the
-- token recreate the object. This is a read-only pre-filter; the cleanup runner
-- still calls claim_receipt_cleanup, the authoritative locked re-check that also
-- covers audit DELETE / SOFT_DELETE rows.
CREATE FUNCTION public.list_receipt_cleanup_candidates(p_min_age interval, p_limit integer)
RETURNS TABLE (
  path text,
  owner_id uuid,
  created_at timestamptz,
  verified_at timestamptz,
  claimed boolean
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  WITH refs AS (
    SELECT public.receipt_reference_name(t.receipt_url) AS name
      FROM public.transactions AS t
      WHERE t.receipt_url IS NOT NULL
    UNION
    SELECT public.receipt_reference_name(s.receipt_url)
      FROM public.subsidy_items AS s
      WHERE s.receipt_url IS NOT NULL
    UNION
    SELECT public.receipt_reference_name(s.evidence_url)
      FROM public.subsidy_items AS s
      WHERE s.evidence_url IS NOT NULL
    UNION
    SELECT f_path
      FROM public.subsidy_item_filings AS f,
        pg_catalog.unnest(f.receipt_paths) AS u(f_path)
  )
  SELECT
    i.path,
    i.owner_id,
    i.created_at,
    i.verified_at,
    EXISTS (
      SELECT 1 FROM public.receipt_cleanup_claims AS c WHERE c.path = i.path
    ) AS claimed
  FROM public.receipt_upload_intents AS i
  WHERE i.deleted_at IS NULL
    AND i.created_at < pg_catalog.now() - GREATEST(p_min_age, interval '3 hours')
    AND NOT EXISTS (SELECT 1 FROM refs AS r WHERE r.name = i.path)
  ORDER BY i.created_at, i.path
  LIMIT GREATEST(1, LEAST(COALESCE(p_limit, 500), 500));
$$;

ALTER FUNCTION public.list_receipt_cleanup_candidates(interval, integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.list_receipt_cleanup_candidates(interval, integer)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.list_receipt_cleanup_candidates(interval, integer)
  TO service_role;
