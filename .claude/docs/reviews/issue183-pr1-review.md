# Review: Issue #183 PR1 — receipt attachment guard (independent security / data-integrity review)

- Branch: `feat/issue-183-receipt-attachment-guard` @ `ee0c9fa` (one commit on `origin/develop` `b519afa`)
- Worktree: `/home/yuulis/musenken-finance-app-issue-183-db`
- Scope: `git diff origin/develop...HEAD` (15 files, +1231 / -0)
- Reviewer: general-purpose-opus, 2026-12-15. Read-only; no Supabase stack started, reset, or tested.

## Verdict: **ship** (no Must-fix)

I found no way for a JWT caller to bypass the guard and no legitimate production flow that it
breaks. All three Should-fix items are small. S1 and S2 are cheapest to fold into this PR:
S1 hardens the deploy-time probe, and S2 changes the `list_receipt_cleanup_candidates`
contract that PR3 will depend on. S3 is test-only. S4 is a constraint on PR2 and needs no
change here.

## What was verified

- **Writers.** I swept every migration for writes to `receipt_url` / `evidence_url`.
  `INSERT`s happen only in `record_subsidy_purchase` (`20261208140000:1204`),
  `subsidy_grant_execute` (`20261208180000:694-703`), and `create_transfer` (`20261211100000:183-194`).
  `UPDATE`s happen only in `update_linked_purchase` (`:1689`) and `update_own_subsidy_item`
  (`20261216100000:435`), plus the 4 direct Data API writers. No RPC copies a path from one row
  into another guarded column. Every decide, delete, unlink, correction, and conversion RPC
  passes `v_tx.receipt_url` through unchanged. No BEFORE trigger assigns
  `NEW.receipt_url` / `NEW.evidence_url`, and `zz_*_version` triggers don't touch them. The app
  never writes these columns with the service-role client: `createAdminClient` users are
  settings, members, rate-limit, receipt-signing, and receipt-storage, and none of them write
  receipt columns. `checkReceiptPathUpdates` / `updateTransaction` send the stored string back
  unchanged, with no trim or normalisation, so "unchanged" stays unchanged. No migration sets
  `request.jwt.claims` (the only `set_config` is the PR8 `pr8.ledger_mode_distribution` GUC).
- **JWT edge cases.** `auth.uid()` (local definition) reads `request.jwt.claim.sub`, then
  `request.jwt.claims->>'sub'`. Service-role and anon keys carry no `sub`, so they are exempt.
  Every write policy on `transactions` / `subsidy_items` (`20261222100000:146-212`) needs
  `auth.uid()` through `is_active_member()` / `created_by = auth.uid()`. An `authenticated`
  request with no `sub` therefore can't write at all, so the `auth.uid() IS NULL` exemption is
  not exploitable (see N3).
- **Path tricks.** Ownership is checked first through `is_receipt_path_owned_by_caller`
  (ASCII `[a-zA-Z0-9._/-]`, no `..`, `starts_with(uid||'/')`), so `%`, `:`, `?`, spaces, and full
  URLs are rejected. Matching against `storage.objects.name` is exact, and only server-issued,
  path-bound tokens can create objects (there are no storage policies). That makes `//`,
  `./`, and uppercase-UUID variants harmless: they can't exist under the caller's prefix. The
  extension regex requires a trailing alphanumeric run and lowercases it, so `.PNG` is
  accepted, while `.png.` and `.jpeg` are rejected (this matches the app). There is no
  existence oracle across users because ownership is checked before existence.
- **Trigger order.** Order is `zy_` after `guard_*`, `reject_claimed_*`, and
  `subsidy_purchase_direct_write_guard`, and before `zz_*_version`. The new test asserts this,
  and existing error messages keep their precedence.
- **Fixture edits.** The diff deletes nothing, so no existing assertion changed. Both
  `set_config('request.jwt.claims','',true)` edits are legitimate:
  - `subsidy_linked_lifecycle.test.sql:546-548`: a crafted wrong-sign row `x/y.jpg`, inserted
    as postgres inside a savepoint that is rolled back. The rollback restores the claims.
  - `subsidy_purchase_rpc.test.sql:803-805`: a postgres fixture that inserts a row owned by
    user `…01` after `act('…03')`. The next `act()` re-sets the claims before any assertion.

  Both model pre-existing data rather than user writes. No production path inserts as postgres
  with claims for a foreign path (see Writers).
- **E2E compatibility.** The RPC specs upload real PDFs into the actor's own prefix with
  `contentType: "application/pdf"` (`subsidy-purchase.spec.ts:39-41`, `subsidy-grant.spec.ts:92-93`,
  `subsidy-lifecycle.spec.ts:38-39`). Fake paths are written only through `localAdmin()`
  (service role, exempt).
- **Local DB (read-only `BEGIN READ ONLY`).**
  - `postgres` has `rolbypassrls = t`.
  - `storage.objects.name` uses the default collation (`en_US.UTF-8`), and every `(bucket_id, name)` index is `COLLATE "C"` (see N2).
  - Supabase's RLS documentation states that hosted `postgres` also has BYPASSRLS
    (https://supabase.com/docs/guides/database/postgres/row-level-security).

## Must-fix

None.

## Should-fix

### S1. The Storage probe passes on hosted even when RLS would hide every object
`supabase/migrations/20261224100000_issue183_receipt_attachment_guard.sql:15-20`

`PERFORM 1 FROM storage.objects LIMIT 1` fails only on a missing GRANT. `storage.objects` has
RLS enabled and no policies. If the function owner ever lacked BYPASSRLS, the probe would
succeed and silently return zero rows. Every attachment by every user would then fail with
`receipt_object_missing` in production, and deploy-db would stay green. The guard also fails
closed on a NULL `file_size_limit` / `allowed_mime_types` (`:126`), so a drifted bucket row on
hosted would cause the same total outage.

**Fix:** make the probe assert the facts the guard depends on, for example:
```sql
IF NOT (SELECT r.rolbypassrls OR r.rolsuper FROM pg_catalog.pg_roles r WHERE r.rolname = 'postgres') THEN
  RAISE EXCEPTION 'issue183: postgres must bypass RLS on storage.objects';
END IF;
IF NOT EXISTS (SELECT 1 FROM storage.buckets b WHERE b.id = 'receipts'
               AND b.file_size_limit IS NOT NULL AND b.allowed_mime_types IS NOT NULL) THEN
  RAISE EXCEPTION 'issue183: receipts bucket limits are not configured';
END IF;
```
Also run one real upload, completion, and attach on staging after deploy-db, before approving
production.

### S2. Audit-protected paths are listed every day and can starve the cleanup queue
`…_receipt_attachment_guard.sql:280-310`

The `refs` CTE in `list_receipt_cleanup_candidates` excludes live rows, soft-deleted rows, and
filings, but not `audit_logs` `DELETE` / `SOFT_DELETE` references. `claim_receipt_cleanup`
(`20261208160000:1378-1386`) refuses those paths permanently. Consider an intent-tracked
receipt whose row was hard-deleted (for example by `delete_group_year_data` or a hard delete
that leaves an audit `DELETE`):
- It is returned on every run.
- The claim refuses it on every run.
- It never gets `deleted_at`.

Results are ordered `created_at ASC` with `LIMIT ≤ 500`. Once 500 such paths exist, the runner
only ever sees refused rows and stops deleting anything newer. Each refused claim also takes
`SHARE` locks on 4 tables and scans `audit_logs` with jsonpath, so the daily runs keep paying
for nothing. Owners missing from `auth.users` fail the same way: the claim's FK to
`auth.users` raises 23503. Today this happens only for `addMember` rollback users, who never
have intents.

**Fix (pick one, preferably before PR3 depends on the contract):**
- (a) Add the same audit jsonpath predicate to `refs`, mirroring the claim, and an
  `EXISTS (SELECT 1 FROM auth.users u WHERE u.id = i.owner_id)` filter.
- (b) Add a `retained_at timestamptz` column (or equivalent), set by the runner when the
  claim returns false and excluded by the list.

Option (a) keeps PR3 stateless. Add a pgTAP case: an intent referenced only by an audit
`DELETE` row is not listed.

### S3. The new suite has no negative cases for three definer RPC writers
`supabase/tests/database/receipt_attachment_guard.test.sql` (near `:501-529`)

The new suite proves rejection inside `update_own_subsidy_item` and `create_transfer`, and for
direct writes. It has nothing for:
- `record_subsidy_purchase` (W6)
- `update_linked_purchase` (W7)
- `create_subsidy_grant` (W8)

W6 and W7 are covered only indirectly: their existing suites needed new `storage.objects`
fixtures, which shows the guard fires. W8 with a non-null receipt is not exercised under the
guard anywhere. The grant suites were not edited, and the only grant `receipt_url` case is a
direct write blocked earlier by `a_guard_subsidy_grant_direct_writes`. These are the RPCs most
likely to be redefined later, and the brief's success criterion says "all writers".

**Fix:** add, per RPC, one `throws_ok(..., '23514', 'receipt_object_missing')` with an
own-prefix missing path and one `receipt_upload_unverified` case. Add a `lives_ok` with a
verified path for `create_subsidy_grant`. Also add one assertion that a valid object with a
cleanup claim is rejected for a JWT caller. That success criterion is currently covered only
by `receipt_cleanup.test.sql`, which has no storage rows.

### S4. "No intent means legacy" is a permanent downgrade path (constraint on PR2)
`…_receipt_attachment_guard.sql:149-159`

Verification is required only when an intent row exists. After PR2, any object that ends up
without an intent passes on metadata alone. That can happen if the intent insert fails after
the signed URL was issued, or if an issuer forgets to write one. Metadata is
client-controlled (`mimetype` = declared Content-Type, per scan §0), so the magic-byte check
would be skipped silently.

**Fix (PR2):**
- Insert the intent **before** calling `createSignedUploadUrl`, and fail closed if the insert fails.
- Optionally, in a follow-up migration, reject objects that have no intent and a
  `storage.objects.created_at` later than a configured cutoff (the PR2 release time), so the
  legacy branch closes for new objects.

## Nit

- **N1. The age floor (3 h) differs from the brief's 24 h** (`:262-266`, `:307`). The comment's
  reasoning (token life about 2 h) is correct for preventing re-creation. However, the runner
  will also delete *verified, not-yet-attached* uploads, for example from a form left open
  overnight. PR3 must pass `interval '24 hours'`, or raise the floor to 24 h, so the floor
  matches the documented retention ("unattached uploads are deleted 24 hours after issuance").
- **N2. The object lookup can't use the `COLLATE "C"` indexes** (`:107-110`, `:127-129`).
  Locally, `EXPLAIN` with `enable_seqscan=off` used `Index Cond: (bucket_id = 'receipts')` and
  `Filter: (name = …)`. With `o.name COLLATE "C" = p_path`, it used
  `Index Cond: (bucket_id … AND name …)`. Production has few receipts, so the cost is small, but
  the lookup scans the whole receipts bucket twice per attachment. Using `COLLATE "C"` on both
  predicates is safe because equality is deterministic.
- **N3. Defense in depth on the exemption** (`:185-187`). It is safe today because RLS denies
  writes without a `sub`. Consider failing closed when
  `auth.uid() IS NULL AND current_user IN ('authenticated','anon')`, so a future
  RLS-permissive table or policy can't turn "no `sub`" into an exemption.
- **N4. `mark_receipt_upload_verified` vs. a concurrent claim** (`:244-252`). The function
  checks `NOT EXISTS claim` without a lock. A claim that commits concurrently can leave an
  intent that is both verified and claimed. This is harmless because
  `reject_claimed_receipt_reference` still blocks attachment, and the runner finishes the
  deletion. In practice it is unreachable, since completion runs under 2 h and candidates are
  at least 3 h old. A comment would help.
- **N5. The app has no error mapping for the new codes** (`receipt_not_owned`,
  `receipt_object_missing|invalid`, `receipt_upload_unverified`). Valid flows in the current
  app never hit them, so PR1 is compatible. PR2 should map them to Japanese messages, as with
  `lib/subsidy-grant.ts:246`.
- **N6.** `lib/database.types.ts` types `list_receipt_cleanup_candidates.verified_at` as
  non-null `string`. That is generator behaviour for `RETURNS TABLE`, but PR3 code should treat
  it as `string | null`.
- **N7. Merge-time check:** the migration timestamp `20261224100000` sorts after develop's
  latest (`20261223100000`). Recheck before merging in case parallel sessions add migrations.

## Not run

- `supabase test db` / `db lint` / e2e: not run by this reviewer. The shared local stack
  belongs to other sessions, and this branch's migration is not applied there. CI or the
  implementer's run must supply that evidence.
- Hosted (staging/production) role attributes, Storage version, and bucket row were not
  inspected (no remote access). S1 turns those assumptions into deploy-time assertions.
