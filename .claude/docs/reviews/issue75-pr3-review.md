# Review: Issue #75 PR3 — weekly backup workflow

- Branch / commit: `feat/issue-75-pr3-backup-workflow` @ `1b1b800` vs `origin/develop`
- Diff: `.github/workflows/backup.yml` (new, 195 lines), `docs/manual/dev-environment/ci-cd.md`,
  `docs/manual/operations/{README,backup-restore,monitoring}.md`
- Reviewer: general-purpose-opus, read-only (2026-12-13). Codex not consulted: the
  blocking finding is proven from rclone v1.76.1 source plus a matching public report.
- Spec: `.claude/docs/plans/issue-75-backup-monitoring.md` (PR3 section, §3 S2/S4, §6, addendum).

## Verdict: FIX-FIRST

One defect makes every run fail at the last step with the planned key
(`listBuckets,listFiles,writeFiles`): the `COMPLETE` upload is a single-file
`rclone copy`, and rclone's single-file path HEADs the destination object, which
B2 refuses without `readFiles`. Result would be: dumps and receipts are written,
no directory ever gets `COMPLETE`, every run is red and pings `/fail`. One
explicit plan requirement (addendum item 4) is also missing. Both fixes are small.

## Must-fix

### M1. `COMPLETE` upload uses the single-file code path, which needs `readFiles`

- Where: `.github/workflows/backup.yml:179-180`
  `rclone copy --immutable "$marker_dir/COMPLETE" "DBDUMPS:$BACKUP_RUN_NAME/"`
- Evidence (rclone v1.76.1 source):
  - `cmd/copy/copy.go:115-131`: when the source is a file, `copy` calls
    `operations.CopyFile`, not `sync.CopyDir`.
  - `fs/operations/operations.go:2141-2151` (`moveOrCopyFile`): unless
    `--no-check-dest`, it calls `fdst.NewObject(ctx, dstFileName)`; any error
    other than `fs.ErrorObjectNotFound` is returned and the copy fails.
  - `backend/b2/b2.go:1857-1883` (`getMetaData`): without `--b2-versions`/`version_at`,
    `NewObject` resolves via `getOrHead(ctx, "HEAD")` on the **download URL**
    (`/file/<bucket>/<path>`); `b2.go:2052-2058` maps only 404/400 to
    `ErrorObjectNotFound`, everything else (401) becomes
    `failed to HEAD for download: …`. `shouldRetry` (`b2.go:453-463`)
    re-authorizes and retries 401 up to the low-level retry limit first.
  - B2 download requests need `readFiles`. Public report with exactly this key
    set (`listBuckets, listFiles, writeFiles`) failing with
    `Failed to HEAD for download: Unknown 401`, fixed by adding `readFiles`:
    https://forum.rclone.org/t/solved-failed-to-head-for-download-unknown-401-401-unknown/48006
  - `--no-check-dest` is not an option here: `operations.go:2112-2113` rejects
    it together with `--immutable`.
- Fix (keeps the key at listBuckets,listFiles,writeFiles): upload the marker in
  **directory form**, which goes through `sync.CopyDir` (listing only):
  ```bash
  run_quiet "upload COMPLETE marker" \
    rclone copy --immutable "$marker_dir" "DBDUMPS:$BACKUP_RUN_NAME/"
  ```
  `$marker_dir` (`$BACKUP_PRIVATE_DIR/complete`) is freshly created and holds only
  `COMPLETE`; `run_quiet` logs go to `$BACKUP_PRIVATE_DIR/*.log`, the parent, so
  nothing else is uploaded. Optionally follow with
  `rclone check --one-way "$marker_dir" "DBDUMPS:$BACKUP_RUN_NAME/"`.
- Note: the directory-form calls are unaffected. `NewFs`'s "is the root a file?"
  probe (`b2.go:658-671`) also HEADs, but ignores any error (returns the
  directory Fs), so those calls only pay ~10 s of 401 retries per invocation.

### M2. Plan addendum item 4 is not implemented

- Where: plan addendum (end of the spec): "PR3 must … 4. Fail when the source
  listing is empty but the destination already has receipts (valid S3 keys of
  the wrong project would otherwise 'verify' an empty set)."
  Neither `backup.yml` nor `scripts/backup/copy-receipts.sh` checks this;
  `copy-receipts.sh:196-205` only fails on `missing_count -ne 0`, which is 0 for
  an empty source.
- Fix: in `copy-receipts.sh` after the counts (or as a workflow check), e.g.
  ```bash
  if [ "$source_count" -eq 0 ] && [ "$before_count" -gt 0 ]; then
    backup_fail "receipts: source is empty but the destination already has $before_count object(s)"
  fi
  ```
  Add a smoke-test case in `ci.yml` (PR2 harness: local destination pre-seeded,
  empty source bucket → step fails). If the team decides this is not wanted,
  record the deviation in the plan instead; do not ship it silently.
  (Value is modest — the first run has an empty destination — but it is an
  explicit plan commitment.)

## Should-fix

### S1. Cancelled / timed-out runs do not ping `/fail`
- `backup.yml:190` `if: failure()`. A manual cancel or `timeout-minutes: 60`
  cancellation makes `failure()` false, so `/fail` is not sent. Healthchecks still
  marks the check down after the 1-day grace because `/start` was sent with no
  success (https://healthchecks.io/docs/measuring_script_run_time/), so AC4 holds,
  but late. Fix: `if: failure() || cancelled()`.

### S2. Large DB dumps would hit the same HEAD problem via multi-thread copy
- `fs/operations/multithread.go:25-41, 250-253`: files ≥ `--multi-thread-cutoff`
  (256 MiB default) to a backend with `OpenChunkWriter` (b2 has it) are copied
  multi-threaded and then re-fetched with `f.NewObject` → HEAD → 401 → failure.
  Today's gzip'd+age'd dumps are far below 256 MiB (Free plan DB ≤ 500 MB
  plaintext), so this is latent. Cheap guard: add `--multi-thread-streams 0`
  to the run-directory upload (or `export RCLONE_MULTI_THREAD_STREAMS=0` in
  `rclone-env.sh`); b2's own large-file path (`Update`, > 200 MiB) does not
  re-fetch. Receipts go through crypt (no chunk writer) and the 50 MB Supabase
  upload limit, so they are not affected.

### S3. Docs overstate state between the develop merge and the first run
- `docs/manual/operations/README.md:17` says 導入済み … 毎週月曜 03:17 に `main` で動く,
  and `README.md:21` dropped "仕組みが入るまで、本番のバックアップは取られておらず".
  On `develop` (before release) and until the first manual run succeeds, there is
  no production backup. Match the heartbeat row's style, e.g.
  「導入済み（… `main` への公開後、初回の手動実行が成功するまでは、本番のバックアップはまだない）」.

## Nits

- `scripts/backup/rclone-env.sh:26` "the copy scripts only ever use `rclone copy
  --ignore-existing` and `rclone lsf`" is now stale (`--immutable`, `rclone check`).
- `docs/manual/dev-environment/ci-cd.md:56` 「ログの名前と手順の名前から原因を探します」
  is unclear; e.g. 「失敗したステップ名と、ログの `[upload run directory] failed (exit N)`
  のようなラベルから原因を探します」.
- `ci-cd.md:49` flow omits the two verifications (local `sha256sum -c` before upload,
  `rclone check --one-way` after). Worth one clause.
- `${HC_URL%/}` (`backup.yml:102,187,195`): if the stored URL ends with `/`, the
  derived string no longer contains the full secret and would not be masked if it
  were ever printed. curl `-fsS` does not print the URL, so no current exposure;
  dropping `%/` (or documenting "no trailing slash") removes the edge.
- A failing success ping (`backup.yml:187`) turns a completed backup red and then
  attempts `/fail`. Conservative and acceptable; mention it in monitoring.md if
  you want operators to expect it.
- Residual supply-chain surface that sees `BACKUP_DB_URL` and is not hash-pinned:
  the Supabase CLI binary fetched by `supabase/setup-cli` and the Postgres Docker
  image `supabase db dump` pulls by tag. Already within risk R2; no action needed now.
- Each rclone call against B2 makes ~11 `b2_authorize_account` calls (NewFs HEAD
  probe 401 retries). ~70 class C transactions per run — negligible vs the free
  2,500/day.

## Answers to the focus questions

1. **rclone with no `readFiles`.**
   - `rclone copy --immutable <dir> DBDUMPS:<run>/` — `sync.CopyDir`: destination
     known via `b2_list_file_names` (listFiles), upload via `b2_get_upload_url` /
     `b2_upload_file` (writeFiles). The uploaded object's id/SHA1 come from the
     upload response, so the post-transfer size/hash check needs no HEAD. Bucket
     id comes from the key's `allowed.buckets` (`b2.go:636-657`) and
     `NO_CHECK_BUCKET=true` skips bucket creation. Works (source-level); proven
     only by a real run.
   - Receipts crypt copy (`copy-receipts.sh:192`, directory form,
     `--ignore-existing`) — listing + upload only. Works; proven only by a real run.
   - `rclone check --one-way` — listing only. `checkIdentical` compares size,
     then hashes from the listings (`check.go:123-137`, `operations.go:76-105`);
     no download without `--download`. A destination with no SHA1 (`"none"`,
     large file without `large_file_sha1`) is counted as "hashes could not be
     checked" and **passes** (size-only), not a failure. rclone sets
     `large_file_sha1` when the local source hash is available, and current
     files are below the 200 MiB large-file cutoff anyway.
   - `rclone copy --immutable <file> …` (COMPLETE) — **fails** (M1).
2. **COMPLETE step.** Uploads exactly one file, `COMPLETE`, containing the run
   name. Nothing else is in `$marker_dir`; logs live one level up. It runs only
   after the upload + `rclone check` step succeeded, and only the success ping
   follows it. Correctly last; broken by M1.
3. **Secret / URL exposure.** No `${{ }}` in `run:`; secrets only via step `env:`;
   job `env:` holds `vars` only; `GITHUB_ENV` receives only `BACKUP_RUN_NAME` /
   `BACKUP_RUN_DIR` (date + run ids); no `set -x`, no artifacts, no step summary;
   every rclone/sha256sum/supabase/age call is behind `run_quiet` (private log,
   removed on exit); preflight prints names only; curl `-fsS` error text does not
   include the URL path. No exposure found (see the `%/` nit).
4. **Failure semantics.** All steps run under `bash -eo pipefail` (+ `set -euo
   pipefail` / scripts with `set -e`); `run_quiet` propagates exit codes; any
   failing step → `/fail` + red run. Partial uploads never get `COMPLETE`.
   Re-run = new `run_attempt` directory (no `--immutable` collision). Concurrency
   group `backup`, no cancel-in-progress (a queued third run replaces the pending
   one; cancelled runs send no ping — see S1). A run "looks successful" with an
   empty source bucket (M2). Default branch is `main` (`git ls-remote --symref`),
   so the schedule passes the job `if:`.
5. **Plaintext on the runner.** Dumps in `$BACKUP_PRIVATE_DIR/plain` (mode 700,
   mktemp per script, EXIT-trap cleanup + explicit `rm`); receipt names and the
   unencrypted inventory in `receipt-names/` (registered for cleanup). The run
   directory holds only `*.age`, `SHA256SUMS`, `MANIFEST` (table names + counts,
   documented as plaintext in backup-restore.md:35). Hosted runner VM is
   discarded after the job, covering a kill that skips the trap.
6. **Docs.** Japanese is natural; content matches the workflow except S3 (state
   overstated) and the nits above.
7. **Spec deviations.** Addendum 1–3 implemented (upload after copy-receipts;
   `BACKUP_DEST_LOCAL_DIR` preflight; env-only secrets). Addendum 4 missing (M2).
   `rclone check` after upload is an addition beyond spec (good). Everything else
   in the PR3 section (cron, permissions, concurrency, timeout, `deployment:
   false`, pinned SHAs, setup-cli 2.120.0, `persist-credentials: false`, ping
   flags) matches.

## Only provable by the first real run

- B2 capability set actually sufficient for the directory-form copies, listing,
  and `rclone check` (expected yes from source); and that B2 answers the HEAD
  with 401 (M1 fix makes this irrelevant).
- Uploads into an Object Lock bucket with default Governance retention succeed
  without `writeFileRetentions` (expected: default retention applies server-side).
- Supabase Storage S3 on the Free plan with the prod key/endpoint/region.
- `supabase db dump --db-url <session pooler>` for all five dumps (incl.
  `--role-only`) against prod, and pg_dump image vs prod server major version.
- `check-dump.sh` markers hold for real prod dumps (`auth.users`, etc.).
- Healthchecks schedule/timezone and that `/start` → success flips the check up.
- Run duration well under 60 min.
- Second run: `--ignore-existing` transfers nothing new and the inventory count
  matches.
