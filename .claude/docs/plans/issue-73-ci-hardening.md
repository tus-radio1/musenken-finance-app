# Issue #73 — CI hardening: e2e as required check, approval on main, DB deploy gated on CI

Status: plan, awaiting user decisions (section 8). Evidence collected 2026-12-11
with GET-only GitHub API calls. Raw run data: `.claude/logs/issue-73-ci-runs.md`
(gitignored). Reviewed read-only by Codex (`gpt-6.1-sol`):
`.claude/logs/codex/20261211T030859Z-issue73-plan-review.md`. Its
corrections are folded in: per-run concurrency key, `set -e` handling, the
`deploy-gate` ordering guard, `config.toml` dropped from the trigger, and
the H2 isolation caveat.

## 1. Current state (evidence)

### 1.1 The issue text is partly out of date

Issue #73 (opened 2026-12-03) says main has classic branch protection with
`required_approving_review_count: 0` and that the ruleset requires only `app`
and `db`. Both statements are no longer true:

- `GET /repos/tus-radio1/musenken-finance-app/branches/main/protection` and
  `.../branches/develop/protection` both return
  `404 {"message":"Branch not protected"}`. Classic protection on main was
  removed on 2026-12-07 at the user's request. User memory also says
  "Do not re-add classic protection", so this plan uses rulesets only.
- `GET .../rulesets` returns one ruleset, `protect-develop-main` (id
  25616515). It is `enforcement: active` and was updated on 2026-12-07.
  `GET .../rulesets/25616515` returns:
  - `conditions.ref_name.include`: `["refs/heads/develop","refs/heads/main"]`
  - rules: `deletion`, `non_fast_forward`,
    `required_status_checks` =
    `[{"context":"app","integration_id":15368},{"context":"db","integration_id":15368},{"context":"e2e","integration_id":15368}]`
    with `strict_required_status_checks_policy: false`,
    `pull_request` with `required_approving_review_count: 0`,
    `dismiss_stale_reviews_on_push: true`,
    `allowed_merge_methods: ["merge","squash","rebase"]`
  - `bypass_actors`: `[{"actor_id":5,"actor_type":"RepositoryRole","bypass_mode":"pull_request"}]`
    (role 5 is repository admin). `current_user_can_bypass: "pull_requests_only"`.

**Completion condition 1 of the issue ("必須チェックに app・db・e2e が入っている")
is therefore already met.** e2e became required on 2026-12-04, according to the
`auto-pr-authorization` memory and the comment at
`.github/workflows/dependabot-auto-merge.yml:3-6`. Item 1 still needs work,
but now the work is making the checks that are already required stable
(section 4).

### 1.2 Environments (`GET .../environments`)

| Environment | protection_rules | deployment_branch_policy | can_admins_bypass |
|---|---|---|---|
| `Production` | `required_reviewers`: user `Yuulis` (id 79734873), `prevent_self_review: false` | `null` (any branch) | true |
| `staging` | none | `null` | true |
| `Preview – musenken-finance-app`, `Production – musenken-finance-app` | none (Vercel-managed) | `null` | true |

`deploy-db.yml:22` uses `environment: production` (lowercase). Environment
names are case-insensitive, and `GET .../environments/production` resolves
to `Production`. Deployment records are written as `production` / `staging`.
The latest successful production deployment is sha `116328c`
(`GET .../deployments?environment=production`).

Secrets (names only): the repo-level secret is `SUPABASE_ACCESS_TOKEN`. The
environment secrets in both `Production` and `staging` are
`SUPABASE_DB_PASSWORD` and `SUPABASE_PROJECT_ID`.

Repository facts: public repo owned by an organization, `default_branch: main`,
`allow_auto_merge: true`. The only collaborator is `Yuulis` (admin). Of the
last 60 merged PRs, 57 were opened by `Yuulis` and 3 by dependabot.

### 1.3 Workflows

- `.github/workflows/ci.yml:3-11`: runs on `pull_request` and `push` to
  `[develop, main]`. Workflow-level `concurrency: ci-${{ github.workflow }}-${{ github.ref }}`
  is set with `cancel-in-progress: true`, so a newer push to develop cancels
  the CI of the previous develop push. Example: run 48594132769 on develop
  `1710193` was cancelled, so that commit has no completed push CI.
- `ci.yml:17-35` `app`: lint, typecheck, `test:coverage`, build.
- `ci.yml:37-59` `db`: `supabase start`, `db reset`, `db lint`, pgTAP, and
  the types-drift check.
- `ci.yml:61-114` `e2e`: `supabase start`, `db reset`, build, `npm run e2e`.
  It has `timeout-minutes: 20`.
- `playwright.config.ts`: `retries: process.env.CI ? 1 : 0`, `workers: 1`,
  `fullyParallel: false`. The projects are desktop, plus tablet and mobile
  for `responsive.spec.ts` only.
- `.github/workflows/deploy-db.yml:3-9`: `on: push` to `[develop, main]`
  with paths `supabase/migrations/**` and `supabase/config.toml`, plus
  `workflow_dispatch`. Nothing waits for CI.
- `deploy-db.yml:14-16`: concurrency group per environment, no cancellation.
- `deploy-db.yml:22`: `environment` is `production` on main and `staging` on
  develop.
- `deploy-db.yml:32-34`: `supabase link`, `db push --dry-run`, `db push --yes`.
- `.github/workflows/dependabot-auto-merge.yml:23-24` runs
  `gh pr merge --auto --merge` for patch and minor Dependabot PRs.
- `.github/dependabot.yml:5,27`: every Dependabot PR targets `develop`.

### 1.4 Concrete evidence that the deploy is not gated on CI

In three cases the staging DB deploy succeeded while the first CI attempt on
the same develop SHA had failed. All three failures were infra, and each run
passed on attempt 2:

| sha | deploy-db | CI push run (attempt 1) |
|---|---|---|
| `28aff04` | success 2026-12-04T12:27 | 47334482730 failed (port 54322) |
| `1c2469d` | success 2026-12-10T06:24 | 48487085612 failed (playwright install) |
| `47230df` | success 2026-12-10T11:20 | 48534424677 failed (port 54322) |

In the opposite direction, deploy run 48473275771 on develop `3a6a59b` failed
with `Found local migration files to be inserted before the last migration on remote database.`
CI was green on that commit. This is the migration timestamp-order class of
bug, which CI cannot see today.

## 2. CI stability data and the e2e verdict

Window: the 200 most recent CI runs, from 2026-12-03T13:49Z to
2026-12-10T16:54Z. The 150-run window requested starts at 2026-12-04T09:07Z.
Cancelled jobs are excluded, because they are `cancel-in-progress` and not
failures. Classes: (a) real regression caught, (b) flaky/infra, (c) test bug.

| Job | Window | Attempts | Failures | Rate | (a) real | (b) infra | (c) test bug |
|---|---|---|---|---|---|---|---|
| app | last 150 | 148 | 1 | 0.7% | 1 (missing migration file after a rename) | 0 | 0 |
| db | last 150 | 147 | 5 | 3.4% | 3 (types drift ×2, pgTAP ×1) | 2 (port 54322) | 0 |
| e2e | last 150 | 146 | 3 | 2.1% | 0 | 3 (port 54322 ×2, playwright apt ×1) | 0 |
| app | all 200 | 195 | 3 | 1.5% | 3 (incl. 2 Dependabot npm ci/typecheck) | 0 | 0 |
| db | all 200 | 194 | 6 | 3.1% | 4 | 2 | 0 |
| e2e | all 200 | 192 | 7 | 3.6% | 2 (Dependabot npm ci / build, both also failed in `app`) | 5 (port 54322 ×4, playwright apt ×1) | 0 |

Reruns: 4 runs in the 150-run window and 5 in the 200-run window had
`run_attempt: 2`. Runs: 48534424677, 48513874947, 48487085612, 47334482730,
47282384238. Every rerun was for an infra failure, and every one passed on
attempt 2.

Hidden flakiness: I downloaded all 185 successful e2e job logs and grepped
them for `flaky` and `retry #1`. There were **0** hits. Over the window the
suite grew from 70 to 174 tests, and the step `npm run e2e` **never failed
once**. The latest run had 174 tests passing in 7.4 min, and the whole e2e
job took 10.6 min against its 20 min timeout.

The infra problem is one root cause shared by `db` and `e2e`: port 54322 was
already taken when `supabase start` ran. It hit 5 of 200 runs (2.5%), and
each time a manual rerun was needed. The likely cause is that ubuntu runners
use the ephemeral port range 32768–60999, which contains the Supabase ports
54320–54329. An outbound connection, typically during image pulls, can take
54322 before Docker binds it. Several public repos reported this in Nov–Dec
2026 and fixed it by moving the ephemeral range and retrying the start.

**Verdict:** keep `e2e` as a required check. It already is required, and
removing it is not justified. The Playwright tests themselves showed no
failures and no retries in 192 attempts. The real stability debt is the
`supabase start` port race, which affects the required `db` check as much
as `e2e`. Fix it before tightening anything else (section 4). It becomes
more expensive once deploys are gated on CI: a red infra run would then
also block the DB deploy until someone reruns it.

## 3. Design per item

### 3.1 Item 1 — e2e required

The ruleset already requires it, so no settings change is needed. The
remaining work is the prerequisite stability fixes in section 4. I also
recommend making Playwright's hidden retries visible. With `retries: 1` in
CI, a test that fails once and then passes is reported as green, so a new
flake would go unnoticed until it fails twice in a row. Option: write the
flaky count to the job summary, from the JSON reporter or by grepping the
list output. I do not recommend `failOnFlakyTests`: today it would only turn
a silent signal into a rerun, and it adds friction while #74 is adding specs.

### 3.2 Item 3 — DB deploy gated on CI (completion condition 2)

Options compared:

| | A. `workflow_run` (CI completed + success) | B. Deploy job inside `ci.yml` with `needs: [app, db, e2e]` (recommended) | C. Keep `on: push`, first step polls the CI result of the same SHA |
|---|---|---|---|
| Same-SHA guarantee | Must check out `workflow_run.head_sha` explicitly. The default checkout is the default branch. | Automatic (`github.sha` of the same run) | Must poll check-runs for `github.sha` |
| Which workflow file runs | **Always the default branch (`main`) copy.** A change merged to develop does not affect staging deploys until it is released to main, which is confusing for a develop-first flow. | The copy on the pushed branch | The copy on the pushed branch |
| Path filter | Not supported on `workflow_run`, so it must be done by hand | Done by hand in a `db-changes` job (also needed for B) | Native `paths` |
| CI rerun to success | Fires another `workflow_run`, which deploys | "Re-run failed jobs" also reruns dependent jobs, so deploy runs after the rerun succeeds | The deploy already finished or failed; it must be re-dispatched by hand |
| Security | Fork PR events also produce `workflow_run`, and a fork branch can be named `main`. Must also require `workflow_run.event == 'push'` and `head_repository.full_name == github.repository`. | Pushes only; no fork surface | Same as today |
| Cost / complexity | Separate run, trigger guards, manual SHA checkout | One extra small job plus a changed concurrency key | Runner minutes spent polling 10+ min; brittle |

**Recommendation: B.** Make the deploy a job of `ci.yml`, inline with no
reusable workflow, which is simpler. Delete `deploy-db.yml`.

```yaml
# ci.yml (sketch)
concurrency:
  # PRs: newest run wins. Pushes to develop/main: one group per run (run_id,
  # not sha: two pushes can share a sha), so a push run that may carry a DB
  # deploy is never cancelled or dropped as pending.
  group: ci-${{ github.workflow }}-${{ github.event_name == 'pull_request' && github.ref || github.run_id }}
  cancel-in-progress: ${{ github.event_name == 'pull_request' }}

jobs:
  # app, db, e2e unchanged (plus section 4 fixes)

  db-changes:
    name: db-changes
    if: github.event_name == 'push'
    runs-on: ubuntu-latest
    permissions:
      contents: read
      deployments: read
    outputs:
      deploy: ${{ steps.decide.outputs.deploy }}
    steps:
      - uses: actions/checkout@v7
        with:
          fetch-depth: 0
      - id: decide
        env:
          GH_TOKEN: ${{ github.token }}
          DEPLOY_ENVIRONMENT: ${{ github.ref_name == 'main' && 'production' || 'staging' }}
        run: scripts/ci/db-deploy-needed.sh

  # Runs only after CI is green. Rejects a run whose commit is no longer the
  # branch tip BEFORE it enters the deploy concurrency group, so a slow, older
  # run can never replace a newer pending deploy (queue order follows CI
  # completion, not commit order).
  deploy-gate:
    name: deploy-gate
    needs: [app, db, e2e, db-changes]
    if: github.event_name == 'push' && needs.db-changes.outputs.deploy == 'true'
    runs-on: ubuntu-latest
    permissions:
      contents: read
    outputs:
      is_tip: ${{ steps.tip.outputs.is_tip }}
    steps:
      - id: tip
        env:
          GH_TOKEN: ${{ github.token }}
        run: |
          tip=$(gh api "repos/$GITHUB_REPOSITORY/git/ref/heads/$GITHUB_REF_NAME" --jq .object.sha)
          if [ "$tip" = "$GITHUB_SHA" ]; then echo "is_tip=true" >> "$GITHUB_OUTPUT"; else
            echo "is_tip=false" >> "$GITHUB_OUTPUT"
            echo "::notice::$GITHUB_SHA superseded by $tip; the newer run deploys (its diff is computed from the last successful deployment)."
          fi

  deploy-db:
    name: deploy-db
    needs: [deploy-gate]
    if: needs.deploy-gate.outputs.is_tip == 'true'
    runs-on: ubuntu-latest
    environment: ${{ github.ref_name == 'main' && 'production' || 'staging' }}
    concurrency:
      group: deploy-db-${{ github.ref_name == 'main' && 'production' || 'staging' }}
      cancel-in-progress: false
    env:
      SUPABASE_ACCESS_TOKEN: ${{ secrets.SUPABASE_ACCESS_TOKEN }}
      SUPABASE_DB_PASSWORD: ${{ secrets.SUPABASE_DB_PASSWORD }}
      SUPABASE_PROJECT_ID: ${{ secrets.SUPABASE_PROJECT_ID }}
    steps:
      - uses: actions/checkout@v7
      # Re-check at execution time (an approval can arrive much later). Fail,
      # never succeed silently: a success would record a deployment for a sha
      # whose migrations were not pushed and cause a false skip later.
      - name: Still the branch tip
        env:
          GH_TOKEN: ${{ github.token }}
        run: |
          tip=$(gh api "repos/$GITHUB_REPOSITORY/git/ref/heads/$GITHUB_REF_NAME" --jq .object.sha)
          [ "$tip" = "$GITHUB_SHA" ] || { echo "::error::superseded by $tip; let the newer run deploy"; exit 1; }
      - uses: supabase/setup-cli@v3
        with:
          version: 2.120.0
      - run: supabase link --project-ref "$SUPABASE_PROJECT_ID"
      - run: supabase db push --dry-run
      - run: supabase db push --yes
```

`scripts/ci/db-deploy-needed.sh` decides whether a deploy is needed by
diffing against the **last successful deployment to this environment**, not
against `github.event.before`:

```bash
#!/usr/bin/env bash
# Decide whether this push must deploy the DB. Compare with the commit last
# deployed successfully to the same environment, so a migration whose own push
# run failed or was skipped is still picked up by the next green push.
set -euo pipefail
# Plain assignments, not `< <(...)`: set -e does not see a failing command
# inside process substitution (Codex reproduced deploy=true on an API error).
deployments=$(gh api "repos/$GITHUB_REPOSITORY/deployments?environment=$DEPLOY_ENVIRONMENT&per_page=30" \
                --jq '.[] | "\(.id) \(.sha)"')
last_sha=""
while read -r id sha; do
  [ -n "$id" ] || continue
  state=$(gh api "repos/$GITHUB_REPOSITORY/deployments/$id/statuses?per_page=1" --jq '.[0].state // ""')
  if [ "$state" = "success" ]; then last_sha=$sha; break; fi
done <<< "$deployments"
deploy=true   # unknown history -> deploy (production still needs approval)
if [ -n "$last_sha" ] && git cat-file -e "${last_sha}^{commit}" 2>/dev/null \
   && git diff --quiet "$last_sha" "$GITHUB_SHA" -- supabase/migrations; then
  deploy=false
fi
echo "deploy=$deploy" >> "$GITHUB_OUTPUT"
```

Notes:

- `DEPLOY_ENVIRONMENT` uses the exact spelling already recorded by
  `deploy-db.yml` (`production` / `staging`). It does not rely on the
  deployments filter folding case.
- The only workflow that may target these environments is this job. Branch
  policies (S4) make that true for other branches.
- `supabase/config.toml` is dropped from the trigger on purpose. `supabase
  db push` applies migrations only; it never syncs hosted Auth, API or
  Storage config. The current path filter already deploys nothing for a
  config-only change: it just runs a no-op push and, on main, asks for a
  pointless approval. Hosted config stays a manual, reviewed change, exactly
  as today. Keeping the file in the trigger would record a "successful"
  deployment for a change that was never applied.
- `db push` skips versions that are already applied. An edit to a migration
  that was already deployed therefore produces a "successful" no-op. H3
  rejects such edits in CI.

Why this design:

- **CI failure blocks the deploy.** `needs` fails closed: if `app`, `db` or
  `e2e` fails or is cancelled, `deploy-db` is skipped. This meets completion
  condition 2.
- **Reruns work.** "Re-run failed jobs" reruns the failed job and the
  dependents it skipped, so a passing rerun deploys automatically. Today a
  rerun does not undo a deploy that already happened.
- **No missed migrations.** Consider migration M merged in push P1, where
  P1's CI fails, and the fix lands in P2 without touching migrations.
  Diffing `before..sha` for P2 would skip M forever. Diffing against the last
  successful deployment includes M.
- **Out-of-order completion is handled.** Queue order follows CI completion,
  not commit order. Without a guard, this sequence is possible: P2 deploys,
  P3 waits with a new migration, then a slow P1 finishes CI and replaces
  P3's pending deploy in the job-level concurrency group. P1 can then fail
  because its checkout lacks P2's migrations, leaving P3 undeployed. Codex
  found this. The `deploy-gate` job admits only the current branch tip into
  the concurrency group, and `deploy-db` re-checks the tip when it actually
  runs. If the tip moved, the job fails and never succeeds as a no-op, so no
  false "success" deployment record is ever written. The newer run deploys
  everything since the last real success.
- **Production behaves as today.** It deploys, and so asks for approval, only
  when `supabase/migrations/**` changed since the last production deploy.
  `config.toml` was in the old path filter but `db push` never applied it.
  See the notes above. Release PRs without migrations create no approval
  request. The first run after the switch diffs against `116328c` (prod) and
  the latest staging deploy, so it is a no-op unless migrations are pending.
- **Push runs are never cancelled mid-deploy.** The workflow concurrency key
  is changed to per-run (`run_id`) for pushes. With
  `cancel-in-progress: false` alone, GitHub still drops a *pending* run when
  a third one queues, and a per-SHA key can collide when develop and main
  get the same SHA. Cost: every
  develop/main push now runs full CI. This is free on a public repo, and
  every develop commit then has a CI result.
- `workflow_dispatch` is removed. A manual retry is "Re-run jobs" on the
  `deploy-db` job of the CI run, which reruns the same green SHA. A dispatch
  path would let a red SHA be deployed, which breaks completion condition 2.
  See Q3. GitHub allows reruns only within 30 days. After that, recovery
  is any new green push to the branch, for example an empty-commit PR:
  `db-changes` diffs against the last real success, so it picks up the
  pending migrations.

Timing change (risk R2): today the staging DB deploy starts about 1 min
after the push. After the change it starts after CI, about 10–11 min at
current e2e size. Vercel still deploys the app on push without waiting. On
production nothing changes structurally: the DB already waits for the
user's approval while Vercel deploys immediately. The approval request now
appears about 10 min later.

### 3.3 Item 2 — "approval required on main"

Constraint: `Yuulis` is the only collaborator and the author of the PRs that
Claude Code opens with the user's token. GitHub never lets an author approve
their own PR. Dependabot PRs target `develop` only, so a main-only rule never
touches them or `dependabot-auto-merge.yml`.

| Option | What changes | Effect on the release PR develop→main | Effect on `gh pr merge` by Claude | Effect on Dependabot | Value |
|---|---|---|---|---|---|
| **A. Keep 0 approvals; record the decision** (recommended) | No ruleset change. Write the decision and the compensating controls into `.claude/docs/DESIGN.md` and `docs/manual/dev-environment/ci-cd.md`. The controls are required checks, Production environment approval for DB, and Codex/Claude review before PR. | None | None | None | Honest about solo development; zero friction. Revisit when a second maintainer joins. |
| B. New ruleset `main-review` (main only, 1 approval) with admin bypass | POST a ruleset (section 6, S2-B) | Cannot be satisfied by a review, so every release needs `gh pr merge --admin` | Needs `--admin`, which the auto-mode classifier is likely to block more often. **`--admin` also bypasses required checks unless S3 removes the bypass from `protect-develop-main`.** | None (develop only) | Ceremony only: nobody actually reviews. Adds an audit trail of bypasses. |
| C. 1 approval on main, no bypass, PRs opened by a separate identity (GitHub App or machine user), Yuulis approves in the UI | Create a GitHub App or bot account, give Claude its token, then S2-B without bypass actors | Each release (~25/week recently) waits for the user's click | Claude can no longer finish releases alone, which changes the `auto-pr-authorization` memory | None | Real human gate on main. Highest operating cost; token management. |
| D. CODEOWNERS + `require_code_owner_review` on main | Add `.github/CODEOWNERS` (`* @Yuulis`) | Same self-approval deadlock as B | Same as B | None | Useful only once there is a second owner. |

**Recommendation: A**, plus one independent hardening item (Q4). Today the
admin bypass on `protect-develop-main` lets the user's token run
`gh pr merge --admin` and merge a red PR into develop or main. That
undermines the "required checks" guarantee more than the missing approval
does. Removing the bypass (S3) makes app/db/e2e binding for everyone. As an
admin, the user can still edit the ruleset in an emergency.

### 3.4 Related hardening found during the investigation (optional, in scope only if the user agrees)

- **H1 Deployment branch policies.** `Production` and `staging` have
  `deployment_branch_policy: null`, so a workflow on any branch could target
  them. Production still needs approval; staging does not. Restrict
  Production to `main` and staging to `develop` (S4).
- **H2 `SUPABASE_ACCESS_TOKEN` is a repo-level secret.** Every job on every
  same-repo branch can read it, including jobs with no environment that need
  no approval. It is a Supabase personal access token with Management API
  access to the production project, so it sidesteps the Production
  environment gate. Move it into the `Production` and `staging` environment
  secrets (S5). Fork PRs and Dependabot runs do not receive it today, so the
  exposure is limited to someone who can push to the repo. **This reduces
  exposure; it does not isolate production.** The same account-wide PAT
  would sit in the `staging` environment, which needs no approval, and
  would still reach production through the Management API. Full isolation
  needs a credential that cannot touch production in staging. Two ways to
  get it: put the two projects in different Supabase organizations or
  accounts with separate tokens, or use a project-scoped credential if
  Supabase offers one. That is out of scope for #73 and is noted in Q7.
- **H3 Migration timestamp-order guard.** This is the `3a6a59b` failure
  class. In the `db` job, on `pull_request`, fail if a migration file added
  by the PR sorts before the newest migration on `origin/$GITHUB_BASE_REF`.
  It makes the manual check in the `migration-timestamp-order` memory
  automatic. Because `strict_required_status_checks_policy` is false, the
  base can still move after CI ran, so the guard is a strong net, not a
  proof. The memory routine stays. The same step also enforces migration
  immutability, which is needed because `db push` silently skips versions
  that are already applied:
  - fail if the PR modifies, renames or deletes a migration file that exists
    on the base branch (`git diff --diff-filter=MRD origin/$GITHUB_BASE_REF...HEAD -- supabase/migrations/`);
  - fail on a duplicate version prefix.

## 4. Prerequisite flake fixes (PR-A)

1. **Supabase start port race (required, before PR-B).** Add
   `scripts/ci/supabase-start.sh`, used by both `db` and `e2e` in place of
   the raw `supabase start -x ...` step. It does three things:
   - reserves the Supabase ports from the ephemeral pool, keeping any
     existing reservation:
     `cur=$(sysctl -n net.ipv4.ip_local_reserved_ports); sudo sysctl -w net.ipv4.ip_local_reserved_ports="${cur:+$cur,}54320-54329"`.
     This beats shrinking `ip_local_port_range`, which would also work, as
     in the public fixes, but reduces the whole pool. It affects only *new*
     allocations: a socket that already holds the port is not evicted,
     hence the retry below;
   - makes up to 3 attempts of `timeout 300 supabase start -x <same list>`.
     Before each cleanup it prints the diagnostic
     `ss -tanp | grep -E ':5432[0-9]\b' || true`. Cleanup is
     `timeout 60 supabase stop --no-backup || true`, which is fine for the
     disposable CI DB, followed by a 10 s sleep;
   - exits non-zero after the third failure.

   Root cause confidence: medium-high. The error string matches and the
   public reports match, but no failing run captured `ss` output; the
   diagnostic fixes that next time.

   Expected effect: about 2.5% of runs no longer need a manual rerun.
2. **Playwright browser install (cheap).** Retry
   `npx playwright install --with-deps chromium` once after 15 s. One apt
   failure occurred on image 20261207.23.1; the same image passed 12 times.
3. **`e2e/transaction-wallets.spec.ts` `recordContainer` (lines 14-25, used
   at 28 and 84) — test bug (c), latent.** It assumes the new row is on
   `/applications` page 1. `LIST_PAGE_SIZE = 50` (`lib/list-query.ts:10`),
   sorted by `date desc, created_at desc` (`lib/applications-data.ts:48-55`).
   It never failed in CI, where the DB is fresh and the run order is fixed.
   It does fail locally when the accounting user has accumulated rows, and
   it will start failing in CI as soon as specs that run earlier insert
   more than about 50 visible rows with later dates. #74 adds exactly such
   specs. Fix: navigate to `/applications?q=${encodeURIComponent(description)}`
   before locating the row. The `q` filter already exists; see
   `e2e/list-filters.spec.ts:126`.
4. **Flaky visibility (optional, recommended).** Add a step that writes the
   Playwright flaky count to `$GITHUB_STEP_SUMMARY`, so `retries: 1` no
   longer hides new flakes.
5. **Unidentified vitest flake under heavy local load.** It was not seen in
   CI: `app` had 0 non-real failures in 195 attempts. It is not a
   prerequisite. Track it, and fix it if it appears in CI.

## 5. PR split and order

| # | Kind | Content | Depends on |
|---|---|---|---|
| PR-A | repo → develop → release to main | Section 4 items 1-4 | — |
| PR-B | repo → develop → release to main | `ci.yml` concurrency key + `db-changes` + `deploy-gate` + `deploy-db` jobs, `scripts/ci/db-deploy-needed.sh`, delete `deploy-db.yml`, update `docs/manual/dev-environment/ci-cd.md`, `docs/manual/project-status/testing-ci.md`, `roadmap.md`, `features.md` | PR-A merged, so infra flakes do not block deploys |
| PR-C (optional, Q5) | repo | H3 migration-order and immutability guard in the `db` job | — (can ride with PR-B) |
| S2/S3 | GitHub settings | Item 2 per Q2/Q4 | User approval; S3 any time |
| S4 | GitHub settings | H1 branch policies | After PR-B is on main, or any time; both old and new deploys run from develop/main refs |
| S5 | GitHub settings (user must enter the secret value) | H2 move `SUPABASE_ACCESS_TOKEN` | Any time; verify with the next deploy |
| Docs | repo | DESIGN.md entry recording the item-2 decision (via `/design-tracker`) | Q2 |

PR-B rollout notes. Each branch runs its own workflow files on push. After
PR-B merges to develop, staging deploys are gated, while main still runs
the old `deploy-db.yml` until the release PR merges. There is never a double
deploy: on each branch the old file is deleted in the same commit that adds
the new job. A release that carries PR-B together with a migration deploys
through the new path. The first run diffs against `116328c`.

Process change for Claude, which the caller should update in memory and
STATE:

- After a main merge, the production approval request now appears in the
  **CI** run as job `deploy-db`, about 10 min after the merge. It no longer
  appears in "Deploy Supabase".
- DB-first releases, where a migration PR precedes the code that needs it,
  must wait for that CI run's `deploy-db` to succeed before the dependent
  code PR is merged.

### Ordering vs. #74

#74 adds Action tests, coverage thresholds, a mobile Playwright project for
the expense and receipt-upload flows, and E2E for subsidy, budget and
member creation. e2e is already required, so any flake #74 introduces blocks
every merge to develop/main, including Dependabot auto-merge. After PR-B it
also blocks the DB deploy.

- **Land PR-A before #74's E2E PRs.** A clean infra baseline lets new
  failures be attributed to the new specs. PR-A item 3 removes the page-1
  assumption that #74's extra rows would trigger.
- #74 can run in parallel with PR-B; they touch different parts of
  `ci.yml`. If both edit `ci.yml`, merge PR-B first. It is smaller and changes
  concurrency semantics that #74 should build on.
- Ask #74 to follow the existing isolation pattern: unique descriptions,
  rows found through `?q=`, no page-1 assumptions, and rows cleaned up after
  each test. New specs should pass `npx playwright test <spec> --repeat-each=3`
  locally before the PR.
- Budget: e2e is 10.6 min against a 20 min timeout at 174 tests with
  `workers: 1`. If #74 pushes the job past about 15 min, raise
  `timeout-minutes` or shard. Do not parallelize workers without an
  isolation review.

## 6. Exact settings commands and rollback

All of these are writes. **Do not run any of them without the user's
explicit approval of the matching Q.** Repo: `tus-radio1/musenken-finance-app`.

S0 — snapshot first (read-only):

```bash
R=repos/tus-radio1/musenken-finance-app
mkdir -p .claude/logs/settings-backup
gh api $R/rulesets/25616515 > .claude/logs/settings-backup/ruleset-25616515.json
gh api $R/environments/Production > .claude/logs/settings-backup/env-Production.json
gh api $R/environments/staging > .claude/logs/settings-backup/env-staging.json
```

S1 — item 1: no change. Verification only:

```bash
gh api $R/rulesets/25616515 --jq '[.rules[]|select(.type=="required_status_checks")|.parameters.required_status_checks[].context]'
# expect ["app","db","e2e"]
```

S2-A — item 2 option A: no API call (documentation only).

S2-B — item 2 options B/C: new main-only review ruleset. For C, use
`"bypass_actors": []`.

```bash
gh api -X POST $R/rulesets --input - <<'JSON'
{
  "name": "main-review",
  "target": "branch",
  "enforcement": "active",
  "conditions": {"ref_name": {"include": ["refs/heads/main"], "exclude": []}},
  "bypass_actors": [{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "pull_request"}],
  "rules": [{"type": "pull_request", "parameters": {
    "required_approving_review_count": 1,
    "dismiss_stale_reviews_on_push": true,
    "require_code_owner_review": false,
    "require_last_push_approval": false,
    "required_review_thread_resolution": false,
    "allowed_merge_methods": ["merge", "squash", "rebase"]
  }}]
}
JSON
# note the returned .id
```

Rollback: `gh api -X DELETE $R/rulesets/<id returned above>`

S3 — remove the admin bypass from `protect-develop-main` (Q4). Rules and
conditions are sent back unchanged from the S0 snapshot.

```bash
jq '{name, target, enforcement, conditions, rules, bypass_actors: []}' \
  .claude/logs/settings-backup/ruleset-25616515.json \
  | gh api -X PUT $R/rulesets/25616515 --input -
gh api $R/rulesets/25616515 --jq '{bypass_actors, current_user_can_bypass}'   # expect [] and "never"
```

Rollback:

```bash
jq '{name, target, enforcement, conditions, rules, bypass_actors}' \
  .claude/logs/settings-backup/ruleset-25616515.json \
  | gh api -X PUT $R/rulesets/25616515 --input -
```

If the PUT returns 422 because of a read-only field echoed from GET, drop
that field from `rules[].parameters` and retry. The PUT is atomic, so a
rejected call changes nothing.

S4 — deployment branch policies (H1, Q6). Every existing protection field
is sent explicitly so that none is reset. The documented PUT body accepts
only `wait_timer`, `prevent_self_review`, `reviewers` and
`deployment_branch_policy`. `can_admins_bypass` is not settable here, so it
is left out of the payloads below. After each call, re-check the
environment with GET and confirm `can_admins_bypass` is still `true`.

```bash
gh api -X PUT $R/environments/Production --input - <<'JSON'
{"wait_timer": 0, "prevent_self_review": false,
 "reviewers": [{"type": "User", "id": 79734873}],
 "deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}
JSON
gh api -X POST $R/environments/Production/deployment-branch-policies -f name=main -f type=branch

gh api -X PUT $R/environments/staging --input - <<'JSON'
{"wait_timer": 0, "reviewers": [],
 "deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}
JSON
gh api -X POST $R/environments/staging/deployment-branch-policies -f name=develop -f type=branch

gh api $R/environments/Production --jq '{protection_rules: [.protection_rules[].type], deployment_branch_policy}'
```

Rollback, which keeps the reviewers:

```bash
gh api -X PUT $R/environments/Production --input - <<'JSON'
{"wait_timer": 0, "prevent_self_review": false,
 "reviewers": [{"type": "User", "id": 79734873}], "deployment_branch_policy": null}
JSON
gh api -X PUT $R/environments/staging --input - <<'JSON'
{"wait_timer": 0, "reviewers": [], "deployment_branch_policy": null}
JSON
```

S5 — move `SUPABASE_ACCESS_TOKEN` to environment secrets (H2, Q7). **The
user runs this, because the value must not pass through an agent.**
`gh secret set` prompts for the value.

```bash
gh secret set SUPABASE_ACCESS_TOKEN --env Production --repo tus-radio1/musenken-finance-app
gh secret set SUPABASE_ACCESS_TOKEN --env staging    --repo tus-radio1/musenken-finance-app
# after the next staging and production deploy succeed:
gh secret delete SUPABASE_ACCESS_TOKEN --repo tus-radio1/musenken-finance-app
```

Rollback: `gh secret set SUPABASE_ACCESS_TOKEN --repo tus-radio1/musenken-finance-app`
(the user re-enters the value). An environment secret overrides a repo
secret of the same name, so both can coexist during the transition.

## 7. Risks and blast radius

- **R1 Deploy silently not happening.** A bug in `db-deploy-needed.sh` that
  outputs `false` would leave migrations undeployed while the app code that
  needs them ships through Vercel. Mitigations:
  - the script fails open (`deploy=true` when history is unknown);
  - an API error fails `db-changes` loudly, through plain assignments
    rather than process substitution, and `deploy-db` is then skipped
    visibly in the run. During a GitHub API outage this means "no deploy
    until rerun"; it never means a silent skip;
  - PR-B acceptance includes a staging dry run with a real migration;
  - after each main merge, Claude checks that `deploy-db` ran or was
    correctly skipped.
- **R2 Longer DB-behind-app window on staging.** The gap grows from about
  1 min to about 10–11 min. It grows further if CI fails, until a rerun.
  On production the approval wait already dominates. Mitigation: the
  existing DB-first release discipline; Q8 offers gating Vercel too, which
  is out of scope by default.
- **R3 More CI runs.** Per-run concurrency for pushes means more runs.
  Minutes are free on a public repo, but runner queueing can make the
  develop CI wait longer.
- **R4 Rerunning an old deploy after a newer one succeeded.** `db push` from
  an older checkout fails with remote versions missing locally. It fails
  safe, but is confusing; documented.
- **R5 Pending deploy superseded.** Mitigated by `deploy-gate` and the tip
  re-check described in section 3.2. The job-level concurrency group cancels
  an older *pending* `deploy-db` when a newer one queues. That run shows
  "cancelled". Because only tip commits enter the group, the replacing job
  is always newer.
- **R6 S3 (no bypass).** If CI is broken by a GitHub outage, nobody can
  merge a hotfix until the user edits the ruleset. This is an intentional
  trade-off.
- **R7 S4/S5 misconfiguration.** It breaks the next DB deploy with a clear
  error ("branch not allowed" or "Access token not provided"). Data is not
  harmed; recover with the rollback commands.
- **R8 #74 flakes.** e2e is required, so they would block every merge. See
  section 5.

Blast radius: CI workflow, DB deploy path to staging and production, and
merge permissions. No application code or data changes. Settings changes
are reversible with the S0 snapshot.

## 8. User decisions

- **Q1 e2e as a required check.** It is already required since 2026-12-04.
  (a) keep it required with the PR-A stability fixes, or (b) drop it to
  advisory. **Default: (a).**
- **Q2 Approval on main.**
  - (A) keep 0 approvals and record the decision;
  - (B) 1 approval with admin bypass, merged with `--admin`;
  - (C) 1 approval, no bypass, Claude opens PRs through a bot or App and the
    user approves each release;
  - (D) CODEOWNERS.

  **Default: (A).**
- **Q3 Manual DB deploy path.** (a) remove `workflow_dispatch`. Manual
  retry is "Re-run jobs" on the CI `deploy-db` job within 30 days; after
  that, any new green push. (b) keep a dispatch entry that first verifies
  the app/db/e2e check-runs succeeded for the SHA and that the SHA is the
  branch tip. **Default: (a).**
- **Q4 Admin bypass on `protect-develop-main`.** (a) remove it (S3) so
  required checks bind everyone, or (b) keep it. **Default: (a).**
- **Q5 Migration timestamp-order guard (H3) in CI.** (a) add it to PR-B or
  as PR-C, or (b) keep it a manual memory routine. **Default: (a).**
- **Q6 Deployment branch policies (H1, S4).** (a) Production=main and
  staging=develop, or (b) leave unrestricted. **Default: (a).**
- **Q7 Move `SUPABASE_ACCESS_TOKEN` to environment secrets (H2, S5).** The
  user runs the commands. This reduces exposure but does not isolate
  production, because the same account-wide PAT sits in `staging`.
  (a) yes now, and track full isolation (separate Supabase org or token for
  staging) as a follow-up; (b) no. **Default: (a).**
- **Q8 Vercel app deploy.** (a) leave Vercel deploying on push and accept
  the longer DB-behind-app window, or (b) gate Vercel production on CI too,
  as a separate issue. **Default: (a); open a follow-up issue only if a
  DB-behind-app incident occurs.**
- **Q9 Playwright flaky visibility (section 4 item 4).** (a) add the job
  summary, (b) `failOnFlakyTests`, or (c) nothing. **Default: (a).**

## 9. Acceptance checks for implementation

PR-A:

- `actionlint .github/workflows/ci.yml` (if available) and
  `bash -n scripts/ci/supabase-start.sh`
- the CI run on the PR is green, and the `db` and `e2e` logs show the
  `ip_local_reserved_ports` line and `attempt 1/3`
- `npx playwright test e2e/transaction-wallets.spec.ts --repeat-each=3`
  passes locally against a local DB already holding more than 50 visible
  rows for the accounting user
- `npm run lint && npm run typecheck`

PR-B:

- `bash -n scripts/ci/db-deploy-needed.sh`. A unit-style check runs the
  script with a stubbed `gh` on a temp repo and covers four cases:
  - no deployment history → `deploy=true`;
  - last success sha with no migration diff → `false`;
  - a migration diff → `true`;
  - an unknown sha → `true`;
  - a failing deployments-list call → the script exits non-zero (no
    `deploy=` line);
  - a failing statuses call → non-zero;
  - 30 non-success records → `true`;
  - only an `inactive` or `failure` latest status → keeps searching older
    records.
- a deliberately red push run (an infra failure or a real one) followed by
  "Re-run failed jobs" to green → `deploy-gate` and `deploy-db` run and
  deploy in the rerun
- two develop merges in quick succession where the first carries a
  migration → the older run's `deploy-gate` reports `is_tip=false`, and the
  newer run deploys the migration
- after the develop merge, with no migrations: the CI push run shows
  `db-changes` `deploy=false` and `deploy-db` skipped
- the first develop merge that has a migration: `deploy-db` runs only after
  app/db/e2e succeed, and the staging deployment record gets the new sha
- a negative test (on a throwaway branch configured like develop, or by
  observing a real red run): when any of app/db/e2e fails, `deploy-db` is
  `skipped` and no deployment record is created
- `git ls-files .github/workflows/deploy-db.yml` is empty

Settings (after each S-step): the verification `gh api` line shown with
that step returns the expected value. Issue #73 completion conditions:

- `gh api $R/rulesets/25616515 --jq '...contexts'` returns
  `["app","db","e2e"]`
- the evidence of a red push run with `deploy-db` skipped is linked in the
  issue close comment
