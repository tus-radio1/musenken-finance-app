## 1. Current flow

**Recommendation:** introduce signed upload issuance and completion actions, retain the shared client controller, and enforce attachment validity in the database. File bytes travel directly from the browser to Storage.

This is a read-only implementation specification. Production failure and deployed bucket settings were not independently reproduced or inspected. The existing modification to `.claude/STATE.md` was left untouched.

| Area | Current implementation |
|---|---|
| Limit | `lib/receipt-upload.ts:9–18` defines 10 × 1024 × 1024 bytes and a separate `"12mb"` Server Action body limit. `next.config.ts:2–12` imports that override. |
| Preparation | `lib/image.ts:173–183` compresses images and validates the prepared file; PDFs remain uncompressed. |
| Transport | `lib/receipt-upload-controller.ts:88–106` packages the prepared file in `FormData` and calls `uploadReceiptAction`. This is its only production direct caller. |
| Authentication | `app/actions.ts:223–227` resolves authentication and roles and denies Tier 7. |
| Rate limit | `app/actions.ts:229–237` applies `uploadRateLimiter`; `lib/rate-limit.ts` persists the `upload` counter through `rate_limit_hit`: 10 attempts/hour/user. Existing DB/transport-error behavior is fail-open. |
| Validation/path | `app/actions.ts:243–254` validates nonempty file, declared MIME, and size, then generates `${auth.userId}/${crypto.randomUUID()}.${extension}`. Extension comes from the MIME allowlist. |
| Storage write | `app/actions.ts:256–267` uploads through the service-role client with `upsert: false`, returning `{success: true, filePath}`. |
| Attachment checks | Creation checks user-owned prefixes (`app/actions.ts:327–329`; `app/(authenticated)/subsidies/actions.ts:83–85`). Updates preserve unchanged legacy values and validate replacement prefixes (`lib/receipt-upload.ts:111–133`). These checks do **not** prove object existence or inspect its metadata. |
| DB ownership | `20261022120000_guard_protected_write_columns.sql:59–68` defines `is_receipt_path_owned_by_caller`; later transaction/subsidy guards and purchase/grant RPCs enforce their existing permissions. |
| Bucket | `20261008120000_ensure_receipts_bucket.sql:3` initializes 10,485,760 bytes and nine allowed MIME types. `20261022130000_make_receipts_bucket_private.sql:31` makes it private and drops direct authenticated Storage policies. On existing buckets, neither migration corrects size/MIME drift: their conflict clauses only do nothing or update `public`. |

All upload consumers use `useReceiptUpload` → `createReceiptUploadController`:

- `components/transaction-form.tsx:179,281`: ordinary transaction creation/update and linked subsidy purchase creation/update.
- `components/subsidy-form.tsx:83,165`: new subsidy item `evidence_url`.
- `components/subsidy-items-table.tsx:82,225`: subsidy item editing, using `receipt_url` for approved items and `evidence_url` for pending items.
- `components/subsidy/grant-entry-dialog.tsx:76,112`: optional grant evidence stored on the grant transaction.

Other attachment writers must also remain covered: `app/(authenticated)/subsidies/manage/actions.ts`, `purchase-actions.ts`, `grant-actions.ts`, and internal conversion/linking RPCs.

**Audit:** the upload action itself creates no business audit row. Record mutations are audited by trusted DB triggers (`20261204140000_trusted_audit_row_triggers.sql:325–330`) and semantic purchase/grant RPC audit functions (`20261208140000_subsidy_pr5_purchase_rpcs.sql:957`, `20261208180000_subsidy_pr7_grants.sql:500`). Preserve these mechanisms.

**Orphans today:**

- The controller tracks pending paths, cancels stale generations, and defers cleanup during submissions (`lib/receipt-upload-controller.ts:21–58,97–100`).
- Failed creates attempt discard; successful replacements clean up old paths after persistence.
- `lib/receipt-storage.ts:10–70` protects live/soft-deleted records, immutable filing snapshots, and DELETE/SOFT_DELETE audit evidence, failing closed on reference-read errors.
- `claim_receipt_cleanup` takes table locks and creates a durable tombstone; triggers reject subsequent attachments (`20261025122000_receipt_cleanup_claims.sql:68–87`). Its latest definition also protects filings (`20261208160000_subsidy_pr6_lifecycle.sql:1360–1397`).
- `scripts/report-orphan-receipts.mjs:1–57` is report-only; it has no deletion mode or scheduled cleanup. Its reference inventory currently omits filing snapshots.

## 2. Proposed design

### Server actions and durable upload intents

Keep record action signatures and their path fields unchanged. Add:

| Action | Input | Success output |
|---|---|---|
| `createReceiptUploadUrlAction` | Strict `{size: positive safe integer, mimeType: ReceiptMimeType}` | `{success: true, uploadId, filePath, token, expiresAt}` |
| `completeReceiptUploadAction` | Strict `{uploadId: UUID}` | `{success: true, filePath}` |
| Existing `discardReceiptUpload` | Caller-owned path | Existing success/error shape; success may mean queued deletion |

All actions reauthenticate, enforce the existing Tier 7 restriction, and return bounded Japanese errors. Never accept a bucket, object path, owner ID, or extension when issuing an upload.

Add `public.receipt_upload_intents` with:

- `id`, unique `path`, `owner_id`, expected byte count, expected MIME.
- Creation time, conservative token expiry, `verified_at`, and deletion completion time.
- RLS enabled; no anonymous/authenticated table access; service-role-only writes.
- Existing cleanup claims remain authoritative cancellation tombstones.

Issuance sequence:

1. Apply the same `uploadRateLimiter.check(auth.userId)` once per issuance attempt, preserving its quota and existing failure policy.
2. Validate the small descriptor using shared limits and MIME mapping.
3. Generate `${auth.userId}/direct/${crypto.randomUUID()}.${mappedExtension}`.
4. Insert the intent **before** issuing the signed capability.
5. Call service-role `storage.from("receipts").createSignedUploadUrl(path, {upsert: false})`.
6. Persist a conservative expiry before returning the token. If signing or persistence fails, return no capability and leave the intent for cleanup.

The `direct/` namespace distinguishes the new protocol from existing objects and old application versions.

Signed upload URLs currently last **two hours**; the API does not expose the download-signing `expiresIn` parameter. They authorize upload without further authentication. `upsert` is controlled when signing; setting it on `uploadToSignedUrl` has no effect. [Supabase signing reference](https://supabase.com/docs/reference/javascript/file-buckets-createsigneduploadurl), [upload reference](https://supabase.com/docs/reference/javascript/file-buckets-uploadtosignedurl).

### Client flow

Replace the controller’s `FormData` transport while retaining its public API and lifecycle:

1. Prepare/compress and validate the file exactly as today.
2. Request an upload intent using the **prepared** size and MIME.
3. Immediately register the returned path as pending, before starting Storage transfer.
4. Upload using the existing browser Supabase client:  
   `storage.from("receipts").uploadToSignedUrl(filePath, token, preparedFile, {contentType: preparedFile.type})`.
5. Call completion; only then return `{filePath}` and set status `done`.
6. Submit the existing transaction/subsidy/purchase/grant action.

Check generation changes after every asynchronous step. A cancelled or replaced selection must queue cleanup even when transfer succeeds later.

### Verification before attachment

Completion loads the intent by ID, verifies caller ownership and absence of a cleanup claim, and reads the exact object through service-role Storage `info(path)`. No download or broad directory scan is needed. [Storage metadata API](https://supabase.com/docs/reference/javascript/storage-from-info).

Require:

- Object exists at the server-generated path.
- Storage-reported size is a positive safe integer, equals the intent’s expected size, and is at most the shared limit.
- Storage-reported MIME is allowed and equals the intent’s MIME.
- Object identity/path and extension agree with the intent.
- Missing, malformed, or unreadable metadata fails closed.

Store `verified_at` through a service-only DB operation that rechecks cancellation. Completion is idempotent and does not spend another upload quota entry.

**Completion alone is insufficient:** a malicious caller can skip it and call PostgREST/RPC directly.

Add a narrowly scoped DB attachment guard on `transactions` and `subsidy_items`:

- For inserted or changed non-null attachment fields, verify the exact `storage.objects` row and its storage-maintained size/MIME metadata.
- For `direct/` paths, additionally require a matching verified intent and no cleanup tombstone.
- Read the byte/MIME ceilings from the bucket configuration rather than adding another SQL limit constant.
- Do not trust `user_metadata`, client completion flags, or `storage.objects.owner_id`; service-role-issued uploads need not attribute Storage ownership to the human uploader.
- Keep existing row authorization and path-ownership guards. Metadata validation grants no permission to edit a record.
- Preserve existing internal purchase/grant/conversion reference-copy rules. An already authorized copy of an existing attachment must not be rejected merely because the current actor was not its original uploader.
- Skip new metadata validation for an unchanged legacy attachment, and permit clearing it.
- Accept existing pre-protocol objects for new attachments only when existing ownership rules and object metadata checks pass.

Use a security-definer helper with an empty `search_path`, qualified relations, and restricted execution privileges. Do not expose the Storage schema through PostgREST or modify Storage object rows directly.

### Failure, rollback, and cleanup

- Signing/transfer/completion failure: keep the record unchanged; show a recoverable upload error.
- An uncertain transfer result should retry completion first. If the object exists and matches, avoid retransmitting it.
- A duplicate-object response must never trigger overwrite. Recover through completion, or issue a fresh path.
- Definitive save failure/cancellation queues discard. Uncertain purchase/grant commits retain the path until the existing reconciliation flow resolves the result.
- Replace old attachments only after the new record write commits, retaining existing reference and audit protections.

**Do not physically delete a direct-upload object while its signed token remains valid.** Deleting it would allow the still-valid capability to recreate it despite `upsert: false`.

For direct paths, discard first acquires the existing cleanup claim, thereby preventing attachment, then queues physical deletion. The worker deletes only after token expiry plus a safety margin. Never reuse a claimed path.

Add a daily cleanup runner, initially dry-run:

- Select intents at least 24 hours old, including never-completed uploads and cancelled uploads.
- Recheck all protected references and obtain `claim_receipt_cleanup` before deleting.
- Delete through the Storage API; keep tombstones and retry failed removals.
- Repeatedly handle late-arriving objects; do not mark an intent fully removed while a valid upload capability can still create its object.
- Restrict automatic deletion to new upload intents. Existing legacy orphans remain report-only.
- Add filing references and pending-intent classification to the existing orphan report.

## 3. Single source of truth for the limit

Keep `lib/receipt-upload.ts` authoritative:

- `MAX_RECEIPT_FILE_SIZE_MB = 10`; derive bytes as today: **10,485,760**.
- UI text, client preparation checks, issuance validation, and completion validation import these constants.
- Preserve the current binary interpretation of the advertised “10 MB.”
- Keep the MIME map authoritative for extensions and allowed types.

SQL migrations cannot import TypeScript. Add a small generator that imports the constants and emits the bucket-setting portion of a **new** migration. Its literals are generated deployment artifacts, not separately maintained settings; historical migrations remain immutable.

The migration explicitly reconciles `file_size_limit`, `allowed_mime_types`, and `public = false` for existing buckets.

Add an integration test importing the TS constants and comparing them with `getBucket("receipts")` after a complete local migration reset, including exact MIME-set equality. Add a generation consistency test for the new artifact. This catches drift without brittle SQL text matching.

Check the deployed project’s global Storage limit is at least the advertised byte count; bucket limits cannot exceed the global limit. [Supabase upload limits](https://supabase.com/docs/guides/storage/uploads/file-limits).

## 4. Security analysis

| Threat | Control |
|---|---|
| Arbitrary path, traversal, another user’s prefix | Issuer generates the entire path; completion resolves it from a caller-owned intent; existing path guards remain. |
| Overwrite/replay | Random immutable paths, signing with `upsert: false`, no client write/update/delete policies, no physical deletion before capability expiry. Test hostile overwrite headers too. |
| Falsified descriptor | Bucket independently enforces actual uploaded size and allowed declared MIME; completion compares Storage metadata with the intent. |
| Skipping completion/direct database writes | DB attachment guard requires verified intent and matching object metadata for direct paths. |
| Attaching to someone else’s record | Existing action authorization, RLS, and RPC ownership/state checks remain authoritative. Upload issuance never grants record-write permission. |
| Cleanup versus attachment race | Existing locking cleanup claim and attachment-rejection triggers remain in force. |
| Capability leakage | Treat token/URL as a secret: no console/audit payloads, analytics, persistent browser storage, or error serialization containing them. |
| Resource abuse | Preserve issuance quota; one non-overwritable path per issuance. Preserve and disclose the existing limiter’s fail-open behavior. |

**MIME boundary:** bucket MIME enforcement and Storage MIME metadata validate declared content type, not a cryptographic proof of file contents. The existing implementation also trusts `File.type`. A malicious file labelled `application/pdf` requires byte inspection or content scanning to detect; do not claim metadata alone closes that threat.

Keep the bucket private and direct anonymous/authenticated Storage access denied. Existing `/api/receipts` authorization and download signing remain unchanged.

## 5. Changes by commit and deploy ordering

| Commit | Files and changes |
|---|---|
| **1 — compatible preparation** | Add server-only receipt verification helpers and domain error mapping; prepare action error handling in `app/actions.ts`, subsidy `actions.ts`, `manage/actions.ts`, `purchase-actions.ts`, and `grant-actions.ts`. Add TS-driven bucket migration generator and tests. Existing upload remains functional. |
| **2 — database** | New migration under `supabase/migrations/`: reconcile bucket settings, add intents and service-only helpers, add changed-attachment metadata guards. Preserve cleanup/RPC signatures and existing authorization. Update `lib/database.types.ts` and pgTAP fixtures to create realistic Storage metadata. |
| **3 — server/client switch** | Add issuance/completion actions and intent operations; replace controller transport in `lib/receipt-upload-controller.ts`; reuse `utils/supabase/client.ts`. Update transport tests and all four consumers’ lifecycle coverage. Keep record API inputs unchanged. |
| **4 — cleanup operations** | Update `lib/receipt-storage.ts`; add a dry-run/apply cleanup runner and daily workflow; fix `scripts/report-orphan-receipts.mjs` filing inventory. Document retries, credentials, retention, and alerts. |
| **5 — retire old transport/docs** | Remove `uploadReceiptAction`, `RECEIPT_SERVER_ACTION_BODY_LIMIT`, and the `experimental.serverActions.bodySizeLimit` override. Update references in `lib/image.ts` and comments. Update `docs/manual/project-status/performance.md` #1(b)/(c), preserving its historical findings and writing manual changes in Japanese. |

**Deploy sequence:** preparation code → manually approved production DB deployment → direct-upload application deployment → enable cleanup after dry-run review → retire old transport after the compatibility window.

The new attachment guard tightens accepted inputs, so deploy its error-tolerant code first. Existing byte-upload clients must continue working during the transition through the pre-protocol object branch.

Repository search found no other `FormData`/`File` Server Action upload or other `bodySizeLimit` use in `app`, `components`, and `lib`. Remove the override only after old receipt transport retirement; verify representative bulk JSON actions still fit the default.

Rollback before retirement can restore the old transport against the additive schema. Do not drop intents/tombstones or weaken bucket privacy to roll back.

## 6. Test plan

**Vitest**

- Issuance authentication/Tier 7 denial, existing quota and retry message, strict descriptor parsing, generated path/extension, `upsert: false`, and signing failure.
- Boundary descriptors: exactly `MAX_RECEIPT_FILE_SIZE_BYTES` succeeds; `+1` and zero fail.
- Completion: missing object, cross-user intent, missing/malformed metadata, size/MIME mismatch, cancelled intent, repeated completion, and Storage failure.
- Controller: preparation → issuance → direct transfer → completion; no file bytes passed to actions.
- Cancellation at each asynchronous boundary, late success, uncertain transfer recovery, submission cleanup deferral, and purchase/grant uncertain-commit retention.
- Bucket generation consistency and existing image/file-selection boundary coverage.

**pgTAP and concurrency**

- Private bucket, exact byte limit/MIME set, absence of permissive Storage policies, and intent/helper ACLs.
- Direct SQL/PostgREST-equivalent writes cannot attach nonexistent, unverified, wrong-owner, oversized, MIME-invalid, or claimed paths.
- Valid attachments work through ordinary writes and purchase/grant RPCs; unauthorized record mutation still fails.
- Unchanged legacy paths remain editable; approved internal reference copying still works.
- Cleanup preserves filing snapshots and deletion evidence.
- Race attachment/completion against discard/cleanup using the existing concurrency-script pattern.

**Storage integration and Playwright**

- Exercise actual signed Storage HTTP uploads; pgTAP metadata fixtures cannot prove Storage’s HTTP enforcement.
- Generate valid PDF buffers at exactly **10,485,760 bytes** and **10,485,761 bytes**.
- Exact-limit PDF: upload, attach, reload, and view successfully.
- `+1`: client rejects; separately bypass client validation and prove Storage rejects the oversized body using a token issued for an allowed descriptor.
- Test forbidden MIME, allowed-MIME substitution versus intent, foreign path/token combinations, duplicate upload, hostile upsert headers, expired token, and direct unauthenticated upload denial.
- Cover all four consumers, including linked purchase creation/update, subsidy evidence/replacement, grant evidence, and ordinary transaction replacement.
- On a Vercel preview or production, repeat the exact-limit PDF test and capture network evidence that bytes go to Storage and application action bodies contain only metadata.
- `playwright.config.ts` currently starts a local server with a localhost base URL; add an explicit remote mode that disables local `webServer` and uses an isolated preview test environment.

Commands for implementation verification:

```bash
npm run lint
npm run typecheck
npm test
supabase db reset --local
supabase db lint --local --fail-on error --level error
supabase test db --local
npm run build
npm run e2e -- --project=desktop
```

These checks were not run for this read-only specification. Issue closure requires the deployed exact-limit evidence, not merely local success.

## 7. Open questions for the user

1. **How long should unattached uploads remain recoverable?**  
   Options: **24 hours, recommended**; seven days for longer draft recovery. Both exceed signed-token lifetime; referenced evidence remains protected indefinitely.

2. **Does “MIME enforcement” require inspecting actual file contents?**  
   Options: **preserve existing declared-MIME semantics, recommended for Issue #69**; add server-side signature inspection/content scanning before marking uploads verified. The latter expands scope and introduces a separate content-validation pipeline.

## 8. Risks

- Existing bucket configuration may differ from migrations; explicit reconciliation and deployed configuration checks are release gates.
- Storage metadata shape and MIME normalization must be verified against the deployed Storage version; malformed metadata must deny attachment safely.
- Signed capabilities survive logout or later role changes until expiry. Completion and attachment recheck permissions, while cleanup removes resulting unattached objects.
- New DB guards can disrupt historical attachment-copy workflows or unrealistic test fixtures; preserve unchanged legacy values and test purchase/grant/conversion paths explicitly.
- Cleanup uses existing table-locking claims and may contend with record writes. Process bounded batches and retry failures.
- A scheduled cleanup workflow requires operational ownership and service-role credentials; until enabled, abandoned objects accumulate and must remain visible in reports.
- The extra metadata/verification requests add control-plane latency, while removing the large Vercel transfer hop identified in performance item #1(c).
