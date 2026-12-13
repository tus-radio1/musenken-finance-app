# Issue #75 — Backups (DB + receipts) and monitoring (errors + scheduled jobs)

Status: plan, awaiting user approval. Written 2026-12-11 from Issue #75, its
candidate-comparison comment, and the decisions comment (same day). Evidence
was collected read-only from the repository, the local Supabase stack
(CLI 2.122.1, local probes only, nothing remote) and public docs. No secret
values appear in this file; every secret is referenced by name and location.
Reviewed read-only by Codex (`gpt-6.1-sol`):
`.claude/logs/codex/20261211T130531Z-issue75-plan-review.md`. Its findings
are folded in: private child-process logs, migration-history schema in the
dump, `--ignore-existing` removed from receipt restores, S3 list v2 and a
paging test, `run_attempt` + `COMPLETE` marker, name-set (not count)
receipt verification with an encrypted inventory, unfinished-upload
lifecycle, no automatic B2 capability fallback, app-path Sentry
verification, a PII allowlist, and corrected R6/rollback wording.

Decisions taken as fixed (from the Issue's decisions comment): notifications
to the club Gmail; 0 yen; all external accounts under the club Gmail; keys in
the club Box (2FA mandatory); weekly backup, 12 weekly DB dumps, receipts
copied additively (deletions never propagated); job lives in this public repo
and its silence is detected by Healthchecks.io; stack = GitHub Actions +
`supabase db dump` + `age` + `rclone crypt` + Backblaze B2 + Healthchecks.io +
Sentry Developer.

## 0. Findings that change the brief

1. **The fiscal-year cron runs daily, not yearly.**
   `supabase/migrations/20261204170000_close_fiscal_year_and_password_audit_gaps.sql:306-310`
   reschedules `update-fiscal-year` to `'0 15 * * *'` (00:00 JST every day),
   superseding the yearly `'0 15 31 3 *'` in `20261204151000`. Local
   `cron.job` confirms `0 15 * * * | SELECT private.rollover_fiscal_year();`.
   Consequence: `private.rollover_fiscal_year()` returns `false` on every
   normal day, because `private.set_current_fiscal_year()` returns `false`
   when the covering year is already current (`...170000...sql:76-78`). The
   decided rule "ping `/fail` on `false`" would therefore alert every night.
   **Deviation (PR4):** the heartbeat judges the resulting *state*, not the
   return value: success when exactly one `fiscal_years` row covers today's
   JST date and it is `is_current`; `/fail` otherwise (this is exactly the
   "no row covers today" case the decision targeted). Exceptions still roll
   back and send nothing (as decided). Bonus: a daily heartbeat also detects
   a paused production project within about a day, and because the job is
   date-based, a project resumed after 4/1 still rolls over at the next
   00:00 JST.
2. **A read-only DB role cannot be used with `supabase db dump`.** Probed
   locally: a temporary `LOGIN BYPASSRLS IN ROLE pg_read_all_data` role fails
   all three dumps with `pg_dumpall/pg_dump: permission denied to set role
   "postgres"` — the CLI always runs `SET ROLE postgres`. The backup therefore
   uses the `postgres` password (section 7, risk R2). The probe role was
   dropped.
3. **`supabase db link` is not needed.** `supabase db dump --db-url <session
   pooler URI>` works without `SUPABASE_ACCESS_TOKEN` (an account-wide
   Management API token). The backup job never references that repo secret.
4. Local dump coverage (CLI 2.122.1, `--db-url` to the local stack): `data`
   contains `auth` (26 tables), `public` (16), `private` (4), `storage`
   metadata (7), `supabase_functions` (1). It does **not** contain
   `supabase_migrations` (needed for a hosted restore) — a fourth dump
   `--data-only --use-copy -s supabase_migrations` works and is added. Vault
   secrets and `cron.job` are not in any dump. Supabase's guide excludes
   `storage.buckets_vectors` and `storage.vector_indexes` from the data dump;
   `-x` for both works locally.
5. Local `net` schema: `anon`/`authenticated` have `USAGE` on `net` and
   `SELECT` on `net.http_request_queue` (pg_net 0.20.4). `net` is not an API
   schema (`supabase/config.toml:13` `schemas = ["public", "graphql_public"]`),
   and a queue row lives only until the worker sends it. See risk R6.
6. `.gitignore:52-55` re-includes `/docs/manual/`, so
   `docs/manual/operations/` is tracked with no `.gitignore` change. The old
   `docs/operations/backup-strategy.md` stays untracked (local file of the
   user; delete it locally after PR1 merges — not done by any PR).
7. The 2026-04 migration `20260401023041_schedule_update_fiscal_year.sql:7-9`
   told operators to put `project_url` and `service_role_key` into the prod
   Vault. The Edge Function is gone, so those secrets (one is the
   service-role key) are likely still in prod Vault, unused. See setup S7.

## 1. Goal and acceptance criteria

Issue 完了条件 → how this plan satisfies each:

| 完了条件 | Satisfied by | Proof |
|---|---|---|
| DB と Storage の両方について、バックアップと復元の手順が Git で管理されている | PR1 (policy + restore procedure in `docs/manual/operations/`), PR2+PR3 (backup scripts + scheduled workflow in Git) | First scheduled or manual run green; one quarterly restore test executed per PR1's procedure and its result recorded in the doc's log table |
| 本番エラーと定期処理の失敗が通知される | PR4 (fiscal-year heartbeat), PR3 (backup heartbeat), PR5 (Sentry) + setup S2–S6 | Healthchecks "Send test notification" reaches club Gmail; Sentry test event (`sentry-cli send-event`) reaches club Gmail; both Healthchecks checks show "up" after the first real pings |

Concrete acceptance criteria:

- AC1 A weekly workflow on `main` writes `db/<date>-<run_id>-<attempt>/`
  (4 encrypted gzip'd dumps, encrypted receipts inventory, `SHA256SUMS`,
  `MANIFEST`, and a final `COMPLETE` marker) and copies new `receipts`
  objects through `rclone crypt` to B2, never deleting anything at the
  destination; every source receipt name is present at the destination.
- AC2 No plaintext data, object names, or secret values appear in public
  Actions logs, including on failure paths (child-process output goes to
  private files); no artifacts are uploaded by the backup workflow.
- AC3 The B2 key used by CI has no `deleteFiles`/`readFiles`; Object Lock
  protects recent versions; lifecycle keeps 12 visible DB generations.
- AC4 The backup job pings Healthchecks `/start`, then success, or `/fail` on
  any failing step; a skipped/disabled/dropped run alerts after grace.
- AC5 The daily fiscal-year job pings success / `/fail` from the DB via
  pg_net, reading the URL from Vault; with no Vault secret it is a silent
  no-op (local, CI, staging); an exception sends nothing.
- AC6 Sentry captures server (RSC, Route Handlers, Server Actions via
  `onRequestError`) and client errors in production only when
  `NEXT_PUBLIC_SENTRY_DSN` is set; with no DSN the app, unit tests, build and
  E2E behave exactly as today.
- AC7 Every PR leaves `app`, `db`, `e2e` green without any new secret.

## 2. PR breakdown (ordered)

Order: PR1 → PR2 → PR3, with PR4 and PR5 independent of the backup chain
(any order, parallel OK). Each PR targets `develop`; releases to `main` follow
the normal flow. Only PR4 has a migration.

### PR1 — docs: backup/restore policy and monitoring runbook (Japanese)

Files (all new):
- `docs/manual/operations/backup-restore.md` — Free-plan reality (no daily
  backup, no PITR; Supabase recommends `supabase db dump`), what is backed up
  and what is not (Vault secrets, cron jobs, Auth/API settings, Edge config),
  schedule, retention (12 visible DB generations; receipts forever,
  additive), storage layout on B2, where keys live (Box) and who may access
  them, key rotation, restore procedures (section 4 of this plan), the
  quarterly restore test checklist and a result log table, and the project
  pause risk with the resume procedure.
- `docs/manual/operations/monitoring.md` — the two Healthchecks checks
  (period/grace/timezone, what "down" means, first response), Sentry (what is
  sent, PII settings, quota), what to do when the backup workflow was
  disabled after 60 days, when the prod project was paused, when B2 caps are
  hit.
- `docs/manual/operations/README.md` — index of the two files.

Parts not yet implemented are marked `（PR で導入予定）` and updated by PR3–PR5.
Tests: none (docs). Rollback: revert. Style: `.claude/rules/manual-docs.md`.

### PR2 — backup scripts + secret-free CI smoke test

Files:
- `scripts/backup/install-tools.sh` — installs `age` (Ubuntu `apt`, 1.1.x)
  and `rclone` v1.76.1 from the GitHub release zip, verifying a SHA256 pinned
  in the script; retry once (same pattern as the playwright install retry).
- `scripts/backup/dump-db.sh <db-url> <out-dir>` — runs
  `supabase db dump --db-url` into `$RUNNER_TEMP` (ephemeral VM disk) for four
  files: `roles.sql` (`--role-only`); `schema.sql` (default);
  `data.sql` (`--data-only --use-copy -x storage.buckets_vectors -x
  storage.vector_indexes`);
  and `migrations.sql` = schema dump `-s supabase_migrations` followed by
  `--data-only --use-copy -s supabase_migrations` (Supabase's "preserving
  migration history" keeps both; a fresh target has no history table). Then
  `check-dump.sh`, then `gzip -9 | age -r "$BACKUP_AGE_RECIPIENT"` for each
  file, writes `SHA256SUMS` (of the `.age` files) and `MANIFEST` (UTC time,
  git sha, CLI version, plaintext byte sizes and `COPY` counts — no data),
  and deletes the plaintext. Never `set -x`; never `--debug`.
- **Log discipline (all backup scripts):** every child process (`supabase`,
  `rclone`, `age`) writes stdout/stderr to a private file under
  `$RUNNER_TEMP`; the public log gets only fixed messages, counts and exit
  codes. On failure the raw log is **not** printed (rclone's NOTICE level
  still prints ERROR lines with decrypted object names). A helper
  `run_quiet <label> <cmd…>` implements this and is unit-tested with a
  failing command whose stderr contains a canary string that must not
  appear in the output.
- `scripts/backup/check-dump.sh <dir>` — pure validation of plaintext dumps:
  each file non-empty; schema/data contain `PostgreSQL database dump
  complete` (tolerating the trailing `\unrestrict` / `RESET ALL` lines that
  follow it); data contains `COPY "public"."transactions"`,
  `COPY "public"."fiscal_years"`, `COPY "auth"."users"`; migrations dump
  contains `CREATE TABLE` and `COPY` for
  `"supabase_migrations"."schema_migrations"`. Exit non-zero with a message
  naming the failed rule, never file content.
- `scripts/backup/copy-receipts.sh` — runs **after** the DB dump (so every
  object the dump references existed at copy time). `rclone copy
  SUPA:receipts RECEIPTS: --ignore-existing`, then `rclone lsf -R --files-only`
  of both sides into private files, `comm -23` source vs destination: fails
  when any source name is missing at the destination (prints the count
  only; counts alone could match different sets). The source name list is
  gzip'd + `age`-encrypted into the run's DB directory as
  `receipts-inventory.txt.gz.age` (per-generation inventory for restores).
- `scripts/backup/rclone-env.sh` — builds the rclone remotes from env vars
  only (`RCLONE_CONFIG_<REMOTE>_<OPTION>`; no config file on disk):
  `SUPA` (s3, provider `Other`, endpoint/region from vars, path-style,
  **`list_version = 2`** — Supabase's KB documents a v1 paging error with
  rclone),
  `B2` (b2, key id + key), `RECEIPTS` (crypt over `B2:<bucket>/receipts`,
  `filename_encryption=standard`, `directory_name_encryption=true`,
  obscured passwords from secrets), `DBDUMPS` (plain `B2:<bucket>/db`;
  dumps are already `age`-encrypted).
- `scripts/backup/test-check-dump.sh` — fixture-based unit test of
  `check-dump.sh` (happy path; each missing marker; empty file; truncated
  dump), same style as `scripts/ci/test-*.sh`.
- `.github/workflows/ci.yml` — in the `db` job, after the pgTAP step, add
  "Backup smoke test" (runs on PRs and pushes, no secrets):
  1. `scripts/backup/test-check-dump.sh`;
  2. `install-tools.sh`; `age-keygen` an ephemeral key in `$RUNNER_TEMP`;
  3. `dump-db.sh` against the local stack URL; decrypt with the ephemeral key
     and re-run `check-dump.sh` on the result (round trip);
  4. upload ~25 small fixture files (nested prefixes) to local `receipts`
     via the local S3 endpoint (`supabase status -o env`: `STORAGE_S3_URL`,
     `S3_PROTOCOL_ACCESS_KEY_ID/SECRET`, region `local`; mask them like the
     e2e job does); run `copy-receipts.sh` with `--s3-list-chunk 10` so the
     listing crosses page boundaries, into a local-filesystem crypt remote;
     `rclone cat` files back and compare bytes; run it a second time and
     assert nothing was transferred; delete one source fixture and assert
     the destination still has it (additive copy);
  5. failure path: point `copy-receipts.sh` at a nonexistent bucket and
     assert the step fails and the public output contains no fixture name.
  This exercises the exact scripts the scheduled job runs, including the
  Supabase Storage S3 implementation, with zero secrets. Tool downloads get
  a timeout and one retry.
- `docs/manual/dev-environment/ci-cd.md` — one row for the smoke test.

Rollback: revert; nothing scheduled yet. Risk: adds ~1–2 min and a network
download to the required `db` check (mitigated by pinned versions + retry).
Because `db` gates `deploy-db`, a broken smoke test also blocks DB deploys
until fixed or reverted.

### PR3 — scheduled backup workflow

Files:
- `.github/workflows/backup.yml`:
  - `on: schedule: - cron: "17 18 * * 0"` (Mon 03:17 JST; off the hour to
    avoid GitHub's top-of-hour load) and `workflow_dispatch`.
  - `permissions: contents: read`; `concurrency: {group: backup,
    cancel-in-progress: false}`; `timeout-minutes: 60`.
  - Job `if: github.ref == 'refs/heads/main'`, `environment: {name: backup,
    deployment: false}` (no deployment records; available since 2026-03; it
    also keeps `scripts/ci/db-deploy-needed.sh`'s invariant trivially true —
    that script only reads `staging`/`production` records anyway).
  - `actions/checkout` with `persist-credentials: false`. Third-party
    actions pinned by full commit SHA (`supabase/setup-cli` at the CLI
    `2.120.0` used by `ci.yml`), because this job holds the prod DB password.
  - Steps: preflight (fail with a named message if any required secret or
    variable is empty — names only), ping `/start`, install tools, dump +
    encrypt, `rclone copy --immutable` the run directory to
    `DBDUMPS:<date>-<run_id>-<run_attempt>/` (a re-run gets a fresh directory
    instead of colliding with partial uploads), copy receipts (+ encrypted
    inventory), upload a final `COMPLETE` marker last, ping success; final
    step `if: failure()` pings `/fail`. Only directories with `COMPLETE`
    and a passing `sha256sum -c` are restore candidates.
    Pings use `curl -fsS -m 10 --retry 5 -o /dev/null "$HC_URL..."`; the URL
    is never echoed.
- `docs/manual/dev-environment/ci-cd.md` — new section: `backup.yml`, the
  `backup` environment (main only), and the rule that `deploy-db` remains the
  only user of `staging`/`production`.
- `docs/manual/operations/*.md` — drop the "予定" markers for the backup.

CI without secrets: the workflow has no `pull_request`/`push` trigger, so PR
CI never runs it; its scripts are covered by PR2's smoke test. The workflow
file itself is checked with `actionlint` (docker image `rhysd/actionlint`)
locally if available; otherwise the first `workflow_dispatch` run is the
check.
Before merging to `main`: setup S1–S4 must be complete, then run
`workflow_dispatch` once on `main` and confirm AC1–AC4 (the first manual run
is also when B2 key capabilities and Supabase S3 on Free are proven).
Rollback: disable the workflow in the Actions UI or revert; already-written
backups are untouched (the CI key cannot delete).

### PR4 — fiscal-year rollover heartbeat (migration)

Files:
- `supabase/migrations/<version>_fiscal_year_rollover_heartbeat.sql`.
  `<version>` is chosen at implementation time and must sort after every
  migration on `develop`/staging at merge time (currently the newest is
  `20261212100000`); re-check right before merging (parallel sessions
  collide; `scripts/ci/check-migrations.sh` enforces it on the PR).
  - `CREATE OR REPLACE FUNCTION private.run_fiscal_year_rollover() RETURNS
    boolean LANGUAGE plpgsql SECURITY INVOKER SET search_path = ''`:
    1. same identity guard as `private.rollover_fiscal_year()`
       (`current_user`/`session_user` = `postgres`, no `auth.role()`/`auth.uid()`);
    2. `PERFORM private.rollover_fiscal_year();` — exceptions propagate
       (whole cron transaction rolls back, no ping, Healthchecks alerts after
       grace — as decided);
    3. `v_healthy := (SELECT count(*) = 1 FROM public.fiscal_years WHERE
       is_current IS TRUE AND start_date <= v_today AND end_date >= v_today)`
       with `v_today` computed exactly like the existing functions;
    4. `v_url := (SELECT decrypted_secret FROM vault.decrypted_secrets WHERE
       name = 'healthchecks_fiscal_year_ping_url')`; if NULL/empty or not
       `^https://` → `RAISE NOTICE` (no URL in the message) and `RETURN
       v_healthy` — the **absent-secret behavior: rollover still runs, no
       ping, no error** (local, CI, staging);
    5. inside `BEGIN ... EXCEPTION WHEN OTHERS THEN RAISE WARNING
       'fiscal-year heartbeat enqueue failed (%)', SQLSTATE; END;` call
       `net.http_get(url := v_url || CASE WHEN v_healthy THEN '' ELSE
       '/fail' END, timeout_milliseconds := 10000)` (schema-qualified because
       of `search_path = ''`; the functions live in schema `net` although the
       extension is registered in `extensions`). This handler is deliberate, not a
       swallowed failure: a monitoring fault must not roll back the
       rollover, and the missing ping is itself detected by Healthchecks.
       pg_net sends only after commit, so a rolled-back run never pings.
    6. `RETURN v_healthy`.
  - `ALTER FUNCTION ... OWNER TO postgres; REVOKE ALL ... FROM PUBLIC, anon,
    authenticated, service_role;`
  - Reschedule with the same `DO` block as `...170000...sql:287-311`
    (postgres check, `cron.timezone` UTC/GMT check, unschedule loop),
    command `'SELECT private.run_fiscal_year_rollover();'`, schedule
    unchanged `'0 15 * * *'`.
  - Header comment states the Vault secret name and that the value is
    inserted manually on prod only (no value in Git).
- `supabase/tests/database/fiscal_year_heartbeat.test.sql` (pgTAP), all
  dates relative to `statement_timestamp()` like
  `audit_log_expansion.test.sql:366-379`, so the test does not rot when the
  seed's FY 2026 stops covering today:
  - function: empty `search_path`, owner `postgres`, invoker, not executable
    by `anon`/`authenticated`/`service_role`;
  - cron: exactly one active `update-fiscal-year` job, owner `postgres`,
    schedule `0 15 * * *`, command `SELECT private.run_fiscal_year_rollover();`;
  - no Vault secret: returns `true` for a healthy state and adds no row to
    `net.http_request_queue`;
  - with `vault.create_secret('https://hc-ping.invalid/test', ...)` created
    inside the test transaction: healthy → one queue row with that exact
    URL; promotion case (current year ended yesterday, next starts today) →
    promoted and success URL; no row covers today → returns `false` and the
    queued URL ends in `/fail`; two rows cover today → `throws_ok`, and the
    queue count is unchanged;
  - API roles cannot call it (`throws_ok` under `SET LOCAL ROLE authenticated`).
  Everything rolls back, so the local pg_net worker never sends.
- `audit_log_expansion.test.sql:122-164` re-schedules the old command inside
  its own transaction; it stays green. Optional: align its literal with the
  new command in the same PR.
- `lib/database.types.ts`: unchanged (only `private` changes; CI's
  types-drift check confirms).
- `docs/manual/operations/monitoring.md` — fiscal-year check section final.

CI: `db` job runs the migration and pgTAP; no secret involved.
Deploy: staging gets it without a Vault secret → NOTICE only. Prod: after
the prod `deploy-db`, setup S6 (user-approved remote write).
Rollback: a new forward migration rescheduling the old command
(`SELECT private.rollover_fiscal_year();`); or delete the Vault secret to
stop pings without touching the schema.

Optional extension (needs user OK, not in the decisions): early warning —
from 03-01 JST on, send `/fail` while no `fiscal_years` row exists for the
next fiscal year, so 会計 gets a month's notice before 4/1 instead of an alert
at 00:00 on 4/1. Adds one condition and two pgTAP cases.

### PR5 — Sentry (`@sentry/nextjs`)

Choice: **CSP `connect-src` entry derived from the DSN, no tunnel route.**
Reasons: (1) a tunnel is a new unauthenticated POST endpoint on our origin
that forwards to Sentry, which would need excluding from `proxy.ts`'s auth
matcher (`proxy.ts:212-218`) and can be abused to burn the 5k/month quota
and Vercel invocations; (2) the CSP change is one entry, computed the same
way as `supabaseOrigin` (`next.config.ts:4-12`), and absent when there is no
DSN; (3) the trade-off — ad blockers drop some browser events — is
acceptable because the critical errors (Server Actions, RSC, route
handlers) are captured server-side.

Files:
- `package.json` / lock — `@sentry/nextjs` (latest is 11.26.0; peer
  `next ^16.0.0-0`). Verify the `--webpack` build; fall back to `^10.78` if
  11.x fails with Next 16.5.
- `lib/sentry-options.ts` — shared options: `dsn:
  process.env.NEXT_PUBLIC_SENTRY_DSN` (dot access so Next inlines it),
  `enabled: Boolean(dsn)`, `sendDefaultPii: false`, `tracesSampleRate: 0`,
  no Replay integration, `environment: process.env.NEXT_PUBLIC_VERCEL_ENV ??
  "development"`. `sendDefaultPii: false` does not strip PII from arbitrary
  messages, so `beforeSend`/`beforeBreadcrumb` apply an **allowlist**:
  keep exception type/value, stack frames, tags, release/environment and
  the request URL path; drop `request.data` (bodies), cookies, headers,
  query strings, `extra`, `contexts` other than runtime/os/browser, `user`,
  and breadcrumb `data`; in every kept string mask e-mail addresses and
  7-digit student numbers (`lib/account.ts:13` `^\d{7}$`, matched as
  `\b\d{7}\b`). Small `ignoreErrors` list (ResizeObserver, aborted fetch).
- `lib/report-error.ts` — `reportError(error, context)` = existing
  `console.error` + `Sentry.captureException` (no-op without DSN). Used at
  catch sites that convert unexpected failures into normal return values,
  which `onRequestError` never sees (e.g. `app/receipt-upload-actions.ts:79`).
  PR5 lists every `console.error` site in `app/`/`lib/` (33 files today) and
  converts only those that represent unexpected failures, not validation
  outcomes; the list is in the PR description.
- An admin-only monitoring check (under the existing admin-guarded area;
  exact route chosen in PR5) with two actions: throw in the browser, and
  call a Server Action that throws a fixed-message error. Used once in S8 to
  prove CSP, client init, `onRequestError` and the e-mail alert end to end.
- `instrumentation.ts` — `register()` initialises for `nodejs` and `edge`
  only when a DSN exists; `export const onRequestError =
  Sentry.captureRequestError`.
- `instrumentation-client.ts` — client init with the same options.
- `app/global-error.tsx` (new) — `captureException` + minimal fallback UI.
- `app/error.tsx` — add `captureException(error)` in `useEffect`.
- `next.config.ts` — wrap with `withSentryConfig` imported from
  `@sentry/nextjs/config`; `telemetry: false`, `silent: true`, source maps
  upload disabled unless `SENTRY_AUTH_TOKEN` is set (so CI/E2E builds make no
  network call); add `sentryOrigin` to `connect-src` when the DSN parses.
- `tests/next-config.test.ts` — extend: no DSN → `connect-src` unchanged;
  DSN set → contains `https://o<n>.ingest.<region>.sentry.io` origin and no
  userinfo; malformed DSN → ignored.
- `tests/sentry-options.test.ts` — `enabled` false without DSN; scrubber
  fixtures containing an e-mail, a 7-digit student number, a request body,
  cookies, a query string and breadcrumb data all come out removed/masked.
- `tests/report-error.test.ts` — logs and captures (mocked SDK).
- `docs/manual/operations/monitoring.md` — Sentry section final.

CI: no DSN anywhere → SDK disabled; build/E2E unchanged. Rollback: remove
`NEXT_PUBLIC_SENTRY_DSN` in Vercel **and redeploy** (the value is inlined at
build time for client and server bundles; env changes only apply to new
deployments), or revert the PR.

## 3. Manual setup checklist (user, under the club Gmail)

Remote writes to production (S6, S7) and anything touching prod credentials
need the user's explicit approval at execution time. "Blocks" = the PR whose
release or verification cannot complete without the step.

| # | Step | Blocks |
|---|---|---|
| S1 | Keys (local machine, then Box) | PR3 |
| S2 | Backblaze B2 | PR3 |
| S3 | Supabase prod: S3 key + pooler URI | PR3 |
| S4 | GitHub `backup` environment | PR3 |
| S5 | Healthchecks.io | PR3 (backup check), PR4 (fiscal check) |
| S6 | Supabase prod Vault secret (remote write) | PR4 verification |
| S7 | Remove obsolete Vault secrets (remote write) | none (hygiene) |
| S8 | Sentry + Vercel env | PR5 activation |
| S9 | Supabase org notifications | pause-risk mitigation |

**S1 Keys.** `age-keygen -o musenken-backup-age.key` (prints the public key
`age1…`). Generate two random rclone crypt passphrases (e.g. `openssl rand
-base64 32`, entered via `read -s`, not in shell history), compute their
obscured forms with `rclone obscure`. Store in Box (2FA on): the age private
key file, both plain passphrases, the crypt settings
(`filename_encryption=standard`, `directory_name_encryption=true`), and the
recovery codes of every account below. Delete the local private key file
afterwards. Losing the age key or crypt passphrases makes backups
unrecoverable.

**S2 Backblaze B2.**
1. Sign up with the club Gmail (no card), enable 2FA.
2. Create a **private** bucket (globally unique name), default encryption
   SSE-B2 on, **Object Lock enabled at creation**, default retention
   **Governance, 30 days** (Object Lock has no extra cost; default retention
   can only be configured if enabled at creation).
3. Lifecycle: custom rules
   `[{"fileNamePrefix": "db/", "daysFromUploadingToHiding": 84,
   "daysFromHidingToDeleting": 30, "daysFromStartingToCancelingUnfinishedLargeFiles": 7},
   {"fileNamePrefix": "receipts/", "daysFromUploadingToHiding": null,
   "daysFromHidingToDeleting": null, "daysFromStartingToCancelingUnfinishedLargeFiles": 7}]`
   (receipts: keep all versions forever; only abandoned multipart uploads
   from a killed runner are cleaned). 84 days ≈ 12 visible weekly
   generations — time-based, so skipped or extra manual runs make it
   slightly more or fewer than exactly 12. Hidden ones survive 30 more days
   so a hiding attack can be noticed (deviation in spirit only from "keep
   12": up to ~4 extra hidden dumps, a few MB). Governance 30 d never blocks
   the 84 + 30 d deletion.
4. Caps & Alerts: set storage/transaction caps to the free tier (cost stays
   0; uploads fail instead of billing, which then alerts via Healthchecks),
   and an e-mail alert at 75 % of 10 GB (hidden versions and unfinished
   uploads count toward storage).
5. CI key via B2 CLI (the web UI's "Write Only" capability set is
   undocumented): `uvx --from b2 b2 account authorize` (master key), then
   `uvx --from b2 b2 key create --bucket <bucket> musenken-backup-ci
   listBuckets,listFiles,writeFiles`. **No `deleteFiles`, `readFiles`,
   `bypassGovernance`, `writeFileRetentions`.** Then `b2 account clear`.
   No automatic fallback: if the first PR3 run fails on authorization, stop
   and decide explicitly. `listAllBucketNames` is harmless; adding
   `readFiles` would break AC3 and needs a plan update and user approval
   (rclone fetches single objects with HEAD, so the minimal set is only
   proven by real runs — first run, second run, a multipart-sized file, and
   `rclone lsf`). Never `deleteFiles`. Note `writeFiles`
   can *hide* files (b2_hide_file) — Object Lock + the lifecycle above are
   what make hiding recoverable.
6. Restore keys are created only when needed (`listBuckets,listFiles,readFiles`)
   and deleted afterwards.

**S3 Supabase production (read only from the user's side, but creates credentials).**
- Storage → S3 Configuration: confirm S3 connection is enabled on the Free
  project; copy Endpoint (`https://<ref>.storage.supabase.co/storage/v1/s3`)
  and Region; create an access key "github-backup". It has full
  read/write/delete on all buckets and bypasses RLS — it never leaves the
  `backup` environment; revoke on rotation.
- Database → Connect → **Session pooler** URI (IPv4; runners have no IPv6):
  `postgresql://postgres.<ref>:<percent-encoded password>@<pooler-host>:5432/postgres`.
  Resetting the DB password later requires updating both this secret and
  `SUPABASE_DB_PASSWORD` in the `production` environment.

**S4 GitHub `backup` environment** (Settings → Environments → New):
deployment branches = selected, `main` only; no required reviewers (the
schedule must run unattended).

| Kind | Name | Value source |
|---|---|---|
| secret | `BACKUP_DB_URL` | S3 session pooler URI |
| secret | `BACKUP_S3_ACCESS_KEY_ID` | S3 |
| secret | `BACKUP_S3_SECRET_ACCESS_KEY` | S3 |
| secret | `BACKUP_B2_KEY_ID` | S2.5 |
| secret | `BACKUP_B2_APPLICATION_KEY` | S2.5 |
| secret | `BACKUP_RCLONE_CRYPT_PASSWORD` | S1 (obscured form) |
| secret | `BACKUP_RCLONE_CRYPT_PASSWORD2` | S1 (obscured form) |
| secret | `HEALTHCHECKS_BACKUP_PING_URL` | S5 |
| variable | `BACKUP_AGE_RECIPIENT` | S1 public key (not secret) |
| variable | `BACKUP_B2_BUCKET` | S2 |
| variable | `BACKUP_S3_ENDPOINT` | S3 |
| variable | `BACKUP_S3_REGION` | S3 |

Then, on `main` after PR3 is released: Actions → Backup → Run workflow; check
B2 has `db/<date>-<run>/` and `receipts/` (encrypted names), and the log
shows only counts.

**S5 Healthchecks.io** (Hobbyist, free, 20 checks; account = club Gmail,
email integration = club Gmail, "notify on down and up"):

| Check | Schedule (Cron) | Time zone | Grace | Ping URL goes to |
|---|---|---|---|---|
| `backup-weekly` | `17 3 * * 1` | Asia/Tokyo | 1 day | GitHub secret `HEALTHCHECKS_BACKUP_PING_URL` |
| `fiscal-year-daily` | `0 0 * * *` | Asia/Tokyo | 2 hours | Supabase prod Vault secret `healthchecks_fiscal_year_ping_url` (S6) |

A new check never alerts until its first ping, so after wiring each URL,
send one manual ping (`curl -fsS -m 10 <url>`) to arm it; if the real job
then fails to ping, the check goes down. Use "Send test notification" once
to prove the Gmail path.

**S6 Supabase prod Vault secret** (after PR4 reaches prod; remote write, ask
first). In the SQL editor:
```sql
select vault.create_secret(
  '<healthchecks fiscal-year ping URL>',
  'healthchecks_fiscal_year_ping_url',
  'Healthchecks ping URL for the update-fiscal-year cron job'
);
```
Rotation: `select vault.update_secret((select id from vault.secrets where
name = 'healthchecks_fiscal_year_ping_url'), '<new URL>');`. Then arm the
check (S5 manual ping) and confirm the next 00:00 JST ping arrives. Staging
gets no secret.

**S7 Obsolete Vault secrets** (remote write, ask first). Read: `select name,
created_at from vault.secrets;`. If `project_url` / `service_role_key` from
the 2026-04 migration exist, delete them (`delete from vault.secrets where
name in ('project_url','service_role_key');`). The service-role key should
not sit unused in Vault.

**S8 Sentry.** Developer plan account with the club Gmail; project platform
Next.js; Settings → Security & Privacy: Data Scrubber on, default scrubbers
on, "Prevent storing IP addresses" on; Alerts: issue alert "new issue" →
email. Vercel → Environment Variables: `NEXT_PUBLIC_SENTRY_DSN` for
**Production** only (Preview/staging off to save quota; turn on later if
wanted), then redeploy. Prove the path through the app, not around it: as
an admin, use PR5's monitoring check once for the browser error and once for
the Server Action error; both events must appear in Sentry and both alert
e-mails must reach the club Gmail. (`sentry-cli send-event` only proves the
e-mail rule, not CSP or the SDK wiring.) (Optional,
later: `SENTRY_AUTH_TOKEN` in Vercel for readable client stack traces.)

**S9 Supabase notifications.** Make sure the club Gmail is a member of the
Supabase organization, so pause warnings (sent about a week before pausing)
reach it. (Free-plan org membership terms not checked — see 5.)

## 4. Restore procedure (outline for `backup-restore.md`)

Common: fetch the age key and crypt passphrases from Box; create a temporary
B2 read key (S2.6); `rclone` remotes configured locally via env vars as in
`rclone-env.sh`; use `psql` from the Supabase DB container (`docker exec -i
supabase_db_<project> psql …`) so its version matches the dumps (they
contain `\restrict` meta-commands needing psql ≥ 17.6).

DB (local, also the quarterly test):
1. Pick the newest `DBDUMPS:<date>-<run_id>-<run_attempt>/` that has a
   `COMPLETE` marker; `rclone copy` it to `./restore/` (or B2 web UI
   download); `sha256sum -c SHA256SUMS`.
2. `age -d -i <key> X.sql.gz.age | gunzip > X.sql` for roles, schema, data,
   migrations.
3. In a scratch directory: `supabase init`, change ports in its
   `config.toml` (or stop the dev stack), `supabase start` with CLI 2.120.0
   (no migrations, so only Supabase's own schemas exist).
4. `psql --single-transaction -v ON_ERROR_STOP=1 -f roles.sql -f schema.sql
   -c 'SET session_replication_role = replica' -f data.sql -f migrations.sql`
   (`migrations.sql` creates the `supabase_migrations` tables, then loads
   them).
   Known fix-ups from Supabase's guide: comment out `ALTER … OWNER TO
   "supabase_admin"` in schema.sql and the `GRANT postgres TO
   cli_login_postgres` line in roles.sql if they error.
5. Verify: row counts of `transactions`, `fiscal_years`, `auth.users`,
   `storage.objects` match `MANIFEST`'s `COPY` counts; point a local
   `npm run dev` at the scratch stack and open the ledger of the current FY.
6. Re-create what dumps omit: cron job (run the latest scheduling `DO`
   block), Vault secrets, Auth/Storage settings.

Receipts (the DB restore already created `storage.objects` rows, i.e.
metadata without file bodies — a listing of the target therefore shows
objects that have no content, so **never use `--ignore-existing` when
restoring**):
1. Decrypt the generation's `receipts-inventory.txt.gz.age`; every name in
   it must exist in `rclone lsf -R RECEIPTS:` (names only, count compared).
2. Quarterly test: pick 3–5 names referenced by restored `transactions`
   rows, `rclone copy --files-from <list> --ignore-times RECEIPTS:
   LOCAL_S3:receipts` into the scratch stack's bucket (its own S3 endpoint
   and keys from `supabase status -o env`), then open those receipts through
   the local app (signed-URL path) and compare SHA-256 with the downloaded
   decrypted files.
3. Real recovery: after the DB restore, `rclone copy --ignore-times
   RECEIPTS: SUPA_NEW:receipts` (full upload; DB first, objects second, as
   in Supabase's guide), keep the restored project isolated from users
   until a sample of receipts opens through the app.

Hosted disaster recovery (new project) additionally: enable extensions, run
the same psql restore against the new project's pooler URI, `supabase link`
and check `supabase migration list` matches (history comes from
migrations.sql), re-create cron/Vault, update Vercel env and GitHub
environment secrets. Not rehearsed (Free allows only 2 active projects).

Quarterly test (Jan/Apr/Jul/Oct, owner: 会計 with Box access): steps DB 1–5
and Receipts 1–2 on a local machine (the receipts step uploads into the
scratch stack and opens files through the app, so a metadata-only restore
would be caught), record date / dump used / counts /
issues in the log table in `backup-restore.md`, delete the restored
plaintext and the temporary B2 key afterwards.

## 5. 要確認 items

Resolved:

| Item | Result | Source |
|---|---|---|
| Read-only DB role for dump | Not possible with `supabase db dump`: CLI runs `SET ROLE postgres` (local probe, CLI 2.122.1). Raw `pg_dump` with a `pg_read_all_data`+`BYPASSRLS` role is theoretically possible (`postgres` holds `pg_read_all_data` WITH ADMIN locally) but would re-implement the CLI's exclusions; deferred | local probe |
| Dump coverage | auth/public/private/storage metadata in data; migration history needs a 4th dump; Vault/cron not included | local probe; [backup-restore guide](https://supabase.com/docs/guides/platform/migrating-within-supabase/backup-restore) |
| Healthchecks first ping | "New" = no pings yet; alerts only on "down" after a ping is overdue, so a never-pinged check stays silent → arm manually | [docs](https://healthchecks.io/docs/), [pricing](https://healthchecks.io/pricing/) |
| Healthchecks free limits | 20 checks, 100 log entries each, no stated email limit or commercial restriction | [pricing](https://healthchecks.io/pricing/) |
| B2 Object Lock | "No extra cost"; enable at bucket creation to set default retention; governance vs compliance | [object lock](https://www.backblaze.com/docs/cloud-storage-object-lock) |
| B2 hide needs which capability | `writeFiles` (so a no-delete key can still hide) | [b2_hide_file](https://www.backblaze.com/apidocs/b2-hide-file) |
| Vault + pg_net availability | Local: `supabase_vault` 0.3.1, `pg_net` 0.20.4 (`extensions`); pg_net is created by migration `20260401023041` in every environment | local query |
| GitHub env without deployment records | `environment: {name, deployment: false}` (2026-03) | [changelog](https://blog.github.com/changelog/2026-03-19-github-actions-late-march-2026-updates/) |
| Sentry free plan | 1 user, 5k errors, 30-day retention, email alerts | [pricing](https://sentry.io/pricing/) |
| Sentry + Next 16 | `@sentry/nextjs` 11.26.0 peer `next ^16.0.0-0`; `instrumentation.ts` / `instrumentation-client.ts`; `withSentryConfig` from `@sentry/nextjs/config` | `npm view`; [v10→v11 guide](https://docs.sentry.io/platforms/javascript/guides/nextjs/migration/v10-to-v11/interactive/) |
| Pause activity | Official: "sufficient user database activity" over a week; dashboard visits and real app requests count; nothing about pg_cron. A pre-pause email is sent ~1 week ahead | [KB](https://supabase.com/kb/faqs/platform/free-project-pausing), [discussion](https://github.com/orgs/supabase/discussions/51126) |

Still unverified (verify where stated):

| Item | Where it gets verified | Fallback |
|---|---|---|
| Supabase S3 protocol on the Free plan (no official statement either way; third parties say yes) | S3 step in setup; first PR3 run | supabase-js copy script with the service-role key (broader scope; would need a new decision) |
| Minimal B2 capabilities rclone needs for a bucket-restricted key | first PR3 run | add `listAllBucketNames`; anything more (e.g. `readFiles`) needs a plan update and user approval; never `deleteFiles` |
| Whether the weekly dump counts as "activity" against pausing | not verifiable in advance | daily fiscal-year heartbeat detects a pause within ~1 day; resume from the dashboard |
| Healthchecks cron checks with a time-zone field | S5 in the UI | use UTC cron (`17 18 * * 0`, `0 15 * * *`) |
| `anon` SELECT on `net.http_request_queue` on prod (true locally) | read-only query during S6 | accept (R6) |
| Supabase pooler login for custom roles | only relevant to the deferred read-only role | — |
| Sentry 11.x with `next build --webpack` on Next 16.5 | PR5 CI | `@sentry/nextjs@^10.78` |
| Restore of prod `auth`/`storage` data into a local stack of a different version | first quarterly test | document fix-ups in `backup-restore.md` |
| Free-plan Supabase org membership for the club Gmail | S9 | forward the owner's mail |
| Vercel plan | not needed by this design | — |

## 6. Risks

- **R1 Public logs.** Actions logs are world-readable. Mitigations: no
  `set -x`/`--debug`; rclone at NOTICE with counts only; scripts print rule
  names, never content or object names; ping URLs never echoed; no artifacts.
  GitHub masks whole secret values only — never print a substring (e.g. the
  password inside `BACKUP_DB_URL`). Reviewer checks this in PR2/PR3 diffs.
- **R2 Prod `postgres` password in a second place.** Needed because the CLI
  forces `SET ROLE postgres`. Contained by: `backup` env limited to `main`,
  `main` only changes through PRs under the ruleset, no `pull_request`
  trigger in `backup.yml`, actions pinned by SHA, rclone pinned by SHA256.
  The repo-level `SUPABASE_ACCESS_TOKEN` is reachable by any workflow
  already; the backup job does not use it.
- **R3 Storage key scope.** The Supabase S3 key can write and delete every
  bucket. We avoid the service-role key (DB-wide). A compromise could
  delete production receipts but not the backups (no `deleteFiles`, Object
  Lock, hidden versions retained).
- **R4 60-day schedule disable / dropped runs.** Public-repo schedules are
  disabled after 60 days without repo activity, and GitHub can drop
  scheduled runs. Healthchecks `backup-weekly` alerts after 1 day grace;
  runbook: re-enable in the Actions tab and run manually.
- **R5 Project pause.** A paused prod project stops cron, app and backups.
  The daily heartbeat alerts within ~1 day + 2 h; resume in the dashboard;
  the rollover catches up at the next 00:00 JST because it is date-based.
  Spring break (4/1) is the risky window — worth an extra dashboard visit in
  late March.
- **R6 Ping-URL exposure.** Anyone with the URL can send a false "success".
  It lives only in Vault / GitHub secrets. While queued, the URL sits in
  `net.http_request_queue`, readable by `anon` locally but `net` is not an
  API schema and rows last seconds (SQL privilege and API exposure are
  separate questions; prod privileges are checked in S6). Impact: whoever
  obtains the URL can keep sending "success" and mask failures **until the
  URL is rotated** — runbook: regenerate the ping URL in Healthchecks
  ("Change ping URL"), `vault.update_secret` (S6), re-arm.
- **R7 Migration ordering (PR4).** The version must sort after everything on
  `develop`/staging at merge time; rebase the number if another migration
  lands first (CI's `check-migrations.sh` and `db push` reject otherwise).
- **R8 Silent monitoring.** If S6 is skipped, prod never pings and a "new"
  check never alerts. Mitigated by arming each check with a manual ping.
- **R9 Free-tier ceilings.** DB ≤ 500 MB and Storage ≤ 1 GB today; gzip'd
  dumps × ~16 stay small, but receipts on B2 only grow (deletions are never
  propagated, hidden/old versions are kept), so B2 usage can exceed the
  production bucket over the years. B2 75 % alert + caps (a cap hit fails
  the job → `/fail`); when near the limit, decide on archiving old fiscal
  years' receipts to Box or another free store. Sentry 5k errors/month: no tracing, no
  replay, client noise filters.
- **R10 Key loss.** Without the age key or crypt passphrases nothing can be
  restored. Box with 2FA; the quarterly test proves the keys still work.
- **R11 Dump skew.** The four dumps are separate snapshots; a migration
  deployed between them could mismatch schema and data. Unlikely (prod
  deploy needs manual approval, run is Mon 03:17 JST); a restore failure
  would surface in the quarterly test. Receipts are copied after the dump,
  so a receipt referenced by the dump but deleted in the minutes between
  dump and copy (receipt cleanup) is missing from that generation; earlier
  weekly generations still hold it unless it was uploaded and deleted
  within the same week.
- **R12 PII in Sentry.** Error messages can contain e-mail addresses or
  student numbers. `sendDefaultPii: false`, `beforeSend` masking, server-side
  scrubbing; never call `setUser`.

## Addendum (2026-12-11): notes for PR3 from the PR2 review

From the read-only Opus review of PR #226 (PR2). PR3 must:

1. Upload the run directory to `DBDUMPS` only after `copy-receipts.sh` finishes: it adds `receipts-inventory.txt.gz.age` and rewrites `SHA256SUMS`, so an earlier upload would leave a stale `SHA256SUMS` or conflict with an immutable upload. (This changes the step order in the PR3 section above.)
2. Assert in the preflight that `BACKUP_DEST_LOCAL_DIR` is unset (or make `rclone-env.sh` refuse it when the B2 variables are set); otherwise the job would back up to the runner's own disk and still report success.
3. Pass secrets only through `env:` and quote them (`"$BACKUP_DB_URL"`); never interpolate `${{ secrets.* }}` into `run:` text.
4. Fail when the source listing is empty but the destination already has receipts (valid S3 keys of the wrong project would otherwise "verify" an empty set).
