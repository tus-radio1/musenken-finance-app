# Issue #74: Action tests, coverage floor and E2E scope (plan)

Status: proposal for user approval (2026-12-11). Read-only investigation; no
source, test or config was changed. Raw data (per-file coverage, uncovered
lines, action inventory, E2E timing per spec) lives in
`.claude/logs/issue-74-coverage.md` (gitignored).

Issue #74 was written on 2026-12-03 against 631 Vitest tests and 5 E2E specs.
Since then the three named Actions got unit tests (2026-12-03/04) and 14 E2E
specs were added. The issue is therefore **largely obsolete as written**; what
remains is (a) the coverage include/threshold change, (b) a narrower set of
unit-test gaps (unauthenticated paths, the un-mocked admin gate, downstream
error mapping), and (c) three E2E flows: member add by 会計, budget edit, and
expense + receipt on a phone-sized device.

## 1. Issue claims vs. current state

| # | Claim in #74 | Verdict | Evidence (current tree) |
|---|---|---|---|
| C1 | `vitest` has 631 tests | Obsolete | Now `Test Files 102 passed (102)`, `Tests 1637 passed (1637)` (run on 2026-12-11). |
| C2 | Coverage include is `lib/**`, threshold `lines: 40` | **Still true** | `vitest.config.mts:13` `include: ["lib/**"]`, `:14` exclude `lib/database.types.ts`, `:15` `thresholds: { lines: 40 }`. Measured lib lines = 93.55%. |
| C3 | No test references `addMember` / `resetPasswordMember` / `updateUserPassword` | **Obsolete** | `tests/actions/members-add-member.test.ts:99-250` (10 cases, added 9b3eb52 2026-12-04, the BUG-01 = #62 fix); `tests/actions/members-password-flags.test.ts:80-220` (2 addMember + 7 reset cases, 552a1ae 2026-12-03); `tests/actions/settings-update-password.test.ts:60-175` (10 cases). Also `tests/actions/members-update-member.test.ts:216-730` covers updateMember/retireMember/deleteMember (~35 cases). |
| C3' | (same) for E2E | Partially true | Reset and forced change are covered in E2E: `e2e/password-change.spec.ts:59,108,141,179-182` (admin reset via `/members/manage`). **`addMember` has no E2E**; member edit/retire UI has none either. |
| C4 | Playwright has only `Desktop Chrome` 1440x1000 | Partially true | `playwright.config.ts:27-45` now has `desktop`, `tablet` (iPad gen 7 on Chromium) and `mobile` (Pixel 7), but tablet/mobile run only `responsive.spec.ts` (`:7` `RESPONSIVE_SPEC`, `:36`, `:42`). Five specs switch to phone width inside the desktop project with `setViewportSize` (`transfer-edit-delete.spec.ts:147`, `subsidy-purchase.spec.ts:127-133`, `subsidy-conversion.spec.ts:95`, `transfer-audit-logs.spec.ts:79`, `subsidy-grant.spec.ts:660`). **Expense submission with receipt upload is never run at phone width** (`e2e/support.ts:158-180` `submitExpense` asserts a desktop table row). |
| C5 | `e2e/` has only expenses, login, member-soft-delete, permissions, transfer-audit-logs; no subsidy/budget/member-add | Partially true | 19 specs now. Subsidy apply → approve → receive is covered by `subsidy-purchase` (12 tests), `subsidy-grant` (16), `subsidy-lifecycle` (6), `subsidy-status` (3), `subsidy-conversion` (13). **Budget editing has no E2E** (only `/budget` overflow in `responsive.spec.ts:40` and the Tier 7 redirect in `permissions.spec.ts:190`). **Member add by 会計 has no E2E.** |
| C6 | Suggested include `app/**/actions.ts` | Needs correction | That glob misses 6 Server Action files named `*-actions.ts`: `app/receipt-upload-actions.ts` and `app/(authenticated)/subsidies/{grant,purchase,purchase-search,conversion,correction}-actions.ts`. Use `app/**/*actions.ts` (matches all 14 `"use server"` action files). |

New findings not in the issue:

- **N1** `lib/auth/permissions.ts` is at 31.57% lines. `verifyAdmin` (`:40-50`)
  is the only gate of `resetPasswordMember`
  (`app/(authenticated)/members/manage/actions.ts:579`), yet it has no direct
  test: every member action test replaces the module with `vi.mock`
  (`members-add-member.test.ts:43-46`, `members-password-flags.test.ts:27`).
  The pure role predicates are tested (`tests/lib/roles-permissions.test.ts`),
  the async wrapper (lookup failure → `ROLE_LOOKUP_ERROR`, non-admin message)
  is not.
- **N2** `verifyClubTransactionPermission` (`lib/auth/permissions.ts:72-85`) is
  referenced nowhere (dead code).
- **N3** Exported Server Actions with no caller in `app/`, `components/` or
  `lib/`: `fetchMySubsidyItems` and `fetchPendingSubsidyItems`
  (`app/(authenticated)/subsidies/actions.ts:125,147`), `fetchAllSubsidies`
  (`app/(authenticated)/subsidies/manage/actions.ts:30`). An exported function
  in a `"use server"` file is still a callable POST endpoint. All three require
  a session and read through the caller's RLS client, so this is attack
  surface, not a known hole. Recorded for a decision (Q7), not fixed here.
- **N4** Unit tests mock Supabase, so an RLS / RPC-authority regression of the
  BUG-01 kind (#62: 会計 could create the Auth user but not the profile) cannot
  be caught by Vitest at all. pgTAP covers the RPCs
  (`supabase/tests/database/privileged_mutation_rpcs.test.sql` mentions
  `initialize_member`), but only an E2E covers the seam Action → Auth admin
  API → operator-JWT RPC → password reveal UI. That is the strongest argument
  for the member-add E2E.

## 2. Coverage measurements

All three runs after `npm ci` (node_modules was stale against the 2026-12-10
lockfile), Vitest 5.1.2 + `@vitest/coverage-v8` 5.1.2, reports written to the
session scratchpad (the pre-existing, gitignored `coverage/` from 2026-12-04
was left untouched). v8 coverage is deterministic for identical code.

A. Current config (`npx vitest run --coverage`):

```
Statements   : 91.89% ( 2313/2517 )
Branches     : 84.6% ( 1901/2247 )
Functions    : 94.94% ( 563/593 )
Lines        : 93.55% ( 1915/2047 )
```

B. Widened, issue's intent with the glob fixed
(`--coverage.include='lib/**' --coverage.include='app/**/actions.ts' --coverage.include='app/**/*-actions.ts'`):

```
Statements   : 88.54% ( 3511/3965 )
Branches     : 82.55% ( 2834/3433 )
Functions    : 93.58% ( 656/701 )
Lines        : 91.21% ( 3032/3324 )
```

C. Recommended include
(`--coverage.include='lib/**' --coverage.include='app/**/*actions.ts' --coverage.include='app/api/**/route.ts'`):

```
Statements   : 88.55% ( 3536/3993 )
Branches     : 82.58% ( 2850/3451 )
Functions    : 93.59% ( 658/703 )
Lines        : 91.22% ( 3057/3351 )
```

Per group (from run C):

| Group | Statements | Branches | Functions | Lines |
|---|---|---|---|---|
| `lib/**` | 91.90% | 84.60% | 94.94% | 93.55% |
| `app/**/*actions.ts` (14 files) | 82.73% | 78.67% | 86.11% | 87.47% |
| `app/api/receipts/route.ts` | 89.29% | 88.89% | 100% | 92.59% |

Weakest action files (lines %): `subsidies/purchase-search-actions.ts` 0
(no test imports it), `subsidies/conversion-actions.ts` 51.35
(`searchConversionPurchases` untested), `subsidies/actions.ts` 78.4 (N3 dead
fetchers), `budget/actions.ts` 86.91. The privileged member and settings files
are already 92.85% and 88.63%. Full table: log section 2.

## 3. Design: Action tests

The three Actions named in the issue already have authorised / denied /
validation / downstream-failure cases. The remaining gaps are concentrated in
three shapes: **unauthenticated sessions**, **fail-closed role lookups**, and
**RPC error-code mapping**. Line numbers below are uncovered statements from
the run-B json report.

### 3.1 Mock pattern to copy

- Member actions: `tests/actions/members-add-member.test.ts:1-97` —
  `vi.hoisted` mock fns; `vi.mock` of `server-only`, `next/cache`,
  `@/utils/supabase/server` (`createAdminClient` → `adminDb.client`),
  `@/lib/auth/context`, `@/lib/auth/permissions`; dynamic `await import` of
  the action after the mocks; `createSupabaseMock(resolver)` from
  `tests/helpers/supabase-mock.ts:52` with `writesTo()` (`:123`) to assert
  that nothing was written; `adminDb.authAdmin.*` to assert Auth admin calls.
- Rate limiter / client IP: `tests/actions/members-password-flags.test.ts:17-45`.
- Settings: `tests/actions/settings-update-password.test.ts:1-58`
  (`createClient` mocked to expose `auth.getUser/updateUser/refreshSession/signOut`).
- Budget: `tests/actions/budget-actions.test.ts:106-130` mocks only the auth
  context and keeps the **real** `lib/roles/permissions` predicates — prefer
  this for permission-bearing cases, because it exercises the real gate.

AAA layout and `test_{target}_{condition}_{expected}`-style titles per
`.claude/rules/testing.md`; every negative case asserts **both** the returned
error and the absence of side effects (no `authAdmin.createUser/updateUserById`,
`writesTo(...)` empty, no `rpc` call).

### 3.2 P1 — privileged actions (in scope)

| Action (file:line) | Already covered | New cases |
|---|---|---|
| `addMember` (`members/manage/actions.ts:209`) | 会計/admin success, denied, invalid grade, duplicate, RPC fail + rollback, rollback fail (`members-add-member.test.ts:100-236`) | unauthenticated → no `createUser` (`:220`); generic `createUser` error → `ユーザー作成に失敗しました`, no RPC (`:271`); rollback `deleteUser` **throws** → marker logged (`:67`); `createUserSchema` refusal (`:228`) only if reachable — check first, do not contort input to hit dead code |
| `updateMember` (`:307`) | ~20 role/permission/email cases (`members-update-member.test.ts`) | invalid input (`:318`); unauthenticated (`:323`); current-role read error (`:82-83`, `:338`) and role-by-id read error (`:98-99`, `:344`) → `ロールの更新に失敗しました` with no RPC and no Auth write |
| `retireMember` (`:440`) | protected target, RPC path, retry, OB role (`members-update-member.test.ts:393,499-542`) | invalid id (`:443`); unauthenticated (`:447`); denied (`:452`); target role lookup fails → `ROLE_LOOKUP_ERROR`, fail closed (`:461`); OB role fetch error (`:474-475`); non-admin + non-delegable OB role → `PROTECTED_ROLE_ERROR` (`:478`); RPC `42501` mapping (`:489`) |
| `deleteMember` (`:507`) | ban order, self, denied, ban failure (`members-update-member.test.ts:383-606`) | invalid id (`:510`); unauthenticated (`:514`); non-admin target lookup fails → fail closed (`:527`) |
| `resetPasswordMember` (`:556`) | success, audit fail, Auth fail, self, non-admin, invalid, rate limit (`members-password-flags.test.ts:130-215`) | unauthenticated (`:576`) |
| `updateUserPassword` (`settings/actions.ts:27`) | 10 cases incl. expiry boundary and concurrent reissue | generic Auth error → `パスワードの更新に失敗しました` (`:72-73`); admin re-read error → flag-clear error (`:86-87`); sign-out failure after refresh failure still reports the documented result (`:114`); user without student number skips the initial-password check (`:23`) |
| `verifyAdmin` / `verifyManageMembersPermission` (`lib/auth/permissions.ts`) | none (always mocked) | new `tests/lib/auth-permissions.test.ts`: mock only `@/lib/roles/access` `getUserRoleAccess`, keep real `lib/roles/permissions`. admin → `{ok:true}`; 会計 → `管理者権限が必要です`; lookup failure → `ROLE_LOOKUP_ERROR` for both helpers (`:31-32`, `:61`); pre-fetched `access` skips the lookup |

Implementation shape: put the guard-order cases that are identical across
actions in one table-driven file, `tests/actions/members-guards.test.ts`,
using `it.each` over `addMember / updateMember / retireMember / deleteMember /
resetPasswordMember` × {invalid input, unauthenticated, permission denied}.
Each row asserts the error and that `adminDb.calls`, `adminDb.authAdmin.*`
and `userDb` RPCs were not touched. Action-specific downstream cases go into
the existing per-action files.

### 3.3 P2 — budget actions (in scope, smaller)

`budget/actions.ts` lines 55, 59, 72-73, 94-95, 112, 116, 137-140, 156, 160,
175, 192, 196, 234, 238, 263-266: invalid input and unauthenticated for each of
the 5 actions, plus RPC error-code mapping (`P0002`, `42501`, `23505`, other).
Follow `budget-actions.test.ts:106-130`; use `it.each` per action for the
code→message tables.

### 3.4 P3 — optional, not required by #74

`purchase-search-actions.ts` (0%), `searchConversionPurchases`,
`fetchProfilesList`, `signOut` (`app/actions.ts:232`). Defer unless Q1 = (c).

## 4. Design: coverage config change

```ts
// vitest.config.mts (sketch)
// Floors = floor(measured) - COVERAGE_MARGIN_PCT, measured on <date> after the
// PR's own tests (see PR body). v8 is deterministic, so the margin is for
// churn, not noise: 2 points = ~40 lib lines or ~25 action lines of new
// untested code, while deleting the test file of a ~100-line action module
// (~5 points of the action group) still fails.
coverage: {
  provider: "v8",
  include: ["lib/**", "app/**/*actions.ts", "app/api/**/route.ts"],
  exclude: ["lib/database.types.ts"],
  thresholds: {
    statements: 86, branches: 80, functions: 91, lines: 89,
    "lib/**": { statements: 89, branches: 82, functions: 92, lines: 91 },
    "app/**/*actions.ts": { statements: 80, branches: 76, functions: 84, lines: 85 },
  },
},
```

- Numbers above are `floor(run C) - 2` today. PR1 re-measures **after** its own
  new tests and applies the same rule, so the committed floors will be equal
  or higher; the PR body quotes the summary line it used.
- Margin rule, written once in a comment (no unexplained numbers):
  `MARGIN = 2` percentage points. Rejected: 1 point (a single 25-line helper
  without tests fails CI), 5 points (deleting a whole action test file passes).
- Per-glob thresholds so a drop in actions is not hidden by the larger `lib`
  pool. Vitest semantics to respect: glob entries **do not inherit** top-level
  metrics (set all four), and globally counted files include glob-matched ones.
- No threshold glob for `app/api/**/route.ts` (27 lines; one line = 3.7
  points). It is covered by the global floor only.
- `autoUpdate` is not used: it rewrites the config file during a run.
- CI already runs `npm run test:coverage` (`.github/workflows/ci.yml:29`);
  widening the include did not measurably change run time (~30 s locally).

## 5. Design: E2E scope

### 5.1 CI time baseline

`Run npm run e2e` step, last 10 successful `ci.yml` runs (2026-12-10):
4.52–7.42 min, median 5.87 min; whole e2e job 7.1–10.6 min. Latest main run
(48598522676): 179 tests, `174 passed (7.4m)`, 5 skipped. Per project: desktop
134 tests / 372 s (functional specs excluding responsive: ~356 s for 116
tests, ~3.1 s/test), tablet 19 / 24 s, mobile 21 / 30 s.

### 5.2 Mobile project options

| Option | Change | CI cost | Notes |
|---|---|---|---|
| A. All specs on `mobile` | drop `testMatch` from `mobile` | **+~6 min** (~356 s), step roughly doubles | Most specs locate desktop table rows (`support.ts:93` `transactionRow`); a large rewrite. Not recommended. |
| **B. Dedicated mobile spec** (recommended) | new `e2e/mobile-expenses.spec.ts`; `mobile.testMatch = [RESPONSIVE_SPEC, MOBILE_SPEC]`; `desktop.testIgnore = MOBILE_SPEC` | **+~15 s** (expense specs run ~2–6 s/test) | Real Pixel 7 emulation (isMobile, touch, DPR). Keeps the existing "functional on desktop only" comment true. |
| C. `@mobile` tag + project `grep` | tag tests, `mobile.grep: /@mobile/` | same as B | More flexible later; needs re-tagging `responsive.spec.ts` (Playwright 1.65.2 supports tags). |
| D. `setViewportSize` in desktop project | inline, like 5 existing specs | same as B | No device emulation; already the dominant pattern. |

Mobile spec content (option B): applicant (`memberA`) opens `/applications`
at Pixel 7 size, uses the mobile "新規申請" entry, fills the form, attaches
`e2e/fixtures/receipt.png` and `receipt.pdf` through the hidden file input
(same `aria-labelledby` locator as `support.ts:170-173`), submits, finds the
card by `?q=<token>` (not by position), opens the signed receipt. Optionally a
second test: 会計 approves the card with a wallet (already in
`responsive.spec.ts:170`, so skip unless cheap).

### 5.3 Missing flows

| Flow | Status | Proposal |
|---|---|---|
| Subsidy 申請 → 承認 → 受領 | Covered (C5) | none; record in PR body that issue item 4's subsidy part is satisfied |
| Member add by 会計 | **Missing** | new `e2e/member-add.spec.ts` (desktop): 会計 adds a member via the dialog, sees the initial password and expiry, the row appears (search by student number), DB has the profile + 仮部員 role + forced-change flags; a fresh anonymous context logs in with the revealed password and is confined to `/settings`. ~5–8 s. |
| Budget edit | **Missing** | new `e2e/budget.spec.ts` (desktop): 会計 edits the current-year budget of a throwaway group, sees the amount after reload, DB row matches. ~5–8 s. |
| Member edit / retire UI | Missing, lower value | optional; unit + pgTAP cover authority, member-soft-delete covers the destructive path |
| Fiscal year / group creation UI | Missing | **skip**: creating a fiscal year mutates shared state (`is_current`, new budget rows) that other specs read |

Estimated total addition (B + two flows): **+20–30 s** on the Playwright step
(~+6% of the median).

### 5.4 Data-isolation rules for every new E2E (required by #73)

1. Unique data per test: `uniqueDescription(label)` for every text; member
   student numbers drawn from a **reserved range 9800000–9899999** (password
   change uses 9600000–9699999, soft delete 9700000–9799999, fixtures
   9900001+). Pick a number not already present in `profiles` before use.
2. Seed inside the test with `localAdmin()` / `seedExpense()`, never depend on
   or mutate global seed rows (no edits to `E2E Team` / `E2E Open` budgets,
   no role changes on fixture users). Budget E2E inserts its own group.
3. Locate rows by search URL (`?q=` from #85) or by unique text filters, never
   by page position. Known violation to avoid copying:
   `e2e/transaction-wallets.spec.ts:14-24` `recordContainer` assumes the row is
   on `/applications` page 1 (owned by #73 per its stability item).
4. Cleanup in `test.afterEach` (not `afterAll`), throwing on error (pattern:
   `list-filters.spec.ts:21-33`): soft-delete transactions/subsidy items
   (`deleted_at`); for members, ban + soft-delete, never delete the Auth user
   (`password-change.spec.ts:35-43`); for groups (no `deleted_at` column),
   set `is_active = false`.
5. Logins of new accounts use a fresh context with a random
   `x-forwarded-for` (`password-change.spec.ts:46-51`), because
   `loginRateLimiter` is per IP (`app/login/actions.ts:29`).
6. No fixed sleeps; `expect.poll` for DB state.
7. Before the PR: each new spec passes `--repeat-each=5 --retries=0` locally.
   CI's `retries: 1` (`playwright.config.ts:13`) would otherwise hide a flake
   as "flaky".

## 6. PR split and order (and #73)

- **PR1 (unit + config)**: §3.2 P1 and §3.3 P2 tests, `tests/lib/auth-permissions.test.ts`,
  then the §4 config with floors re-measured on this branch. No E2E, no
  dependency on #73; can merge first.
- **PR2 (E2E)**: `member-add.spec.ts`, `budget.spec.ts`, `mobile-expenses.spec.ts`
  and the `playwright.config.ts` project change. `Closes #74`.
- Ordering vs. #73: #73 plans to make `e2e` a required check after checking
  stability. Recommended: land #73's flake fix (`recordContainer`) first or in
  parallel, then PR2, then let #73's stability window (consecutive green
  develop runs with zero "flaky") include PR2's specs before `e2e` becomes
  required. This way a new flaky spec cannot block every merge on day one.

## 7. Risks

- **Threshold too tight** after unrelated work: a PR adding ~25+ untested
  action lines fails `app` CI. Mitigation: the margin rule is documented; the
  fix is a test, not lowering the floor (lowering needs a stated reason).
- **Glob-threshold misconfiguration** (e.g. a glob that matches nothing) passes
  silently. Mitigation: acceptance check below forces a failure once to prove
  the gate is live.
- **E2E leaves Auth users / groups behind** locally (CI DB is fresh each run).
  Mitigation: §5.4 cleanup and reserved ranges; collisions are checked before use.
- **New E2E flakes** once `e2e` is required (#73): blocks all merges.
  Mitigation: §5.4 rule 7, ordering in §6.
- **Mobile layout differences** (card vs. table) make the mobile spec brittle
  if it reuses desktop helpers. Mitigation: dedicated card locator, filter by
  the unique token.
- Blast radius: PR1 touches only `tests/**` and `vitest.config.mts`; PR2 only
  `e2e/**` and `playwright.config.ts`. No production code changes in either.

## 8. User decisions

- **Q1 — scope of the unit-test work.** The three named Actions are already
  tested. (a) **P1 + P2 (§3.2, §3.3)** — recommended; (b) config + E2E only,
  no new unit tests; (c) P1 + P2 + P3 (all action files to ≥ ~90%).
- **Q2 — coverage include.** (a) the issue's `app/**/actions.ts` (misses 6
  files); (b) **`lib/**` + `app/**/*actions.ts` + `app/api/**/route.ts`** —
  recommended; (c) all of `app/**` (pages/components drop the totals sharply
  and mostly measure UI that Vitest does not render).
- **Q3 — threshold shape and margin.** (a) **per-glob + global, all four
  metrics, `floor(measured) - 2`** — recommended; (b) one global `lines`
  floor only, as today; (c) margin 1 or 5 instead of 2.
- **Q4 — mobile E2E.** (a) all specs on Pixel 7 (+~6 min); (b) **dedicated
  mobile spec via `testMatch`/`testIgnore`** — recommended (+~15 s);
  (c) `@mobile` tag + project `grep`; (d) `setViewportSize` inside desktop.
- **Q5 — new E2E flows.** (a) **member add by 会計 + budget edit (+ mobile
  expense from Q4)** — recommended; (b) also member edit/retire UI;
  (c) also fiscal-year/group creation (not recommended, shared state).
- **Q6 — subsidy flow in issue item 4.** (a) **treat as satisfied by the 5
  existing subsidy specs** — recommended; (b) add one end-to-end happy-path
  spec anyway.
- **Q7 — dead code found (N2, N3).** (a) remove the 3 unused exported Server
  Actions and `verifyClubTransactionPermission` inside PR1; (b) **file a
  separate issue, keep #74 test/config-only** — recommended; (c) leave as is.
- **Q8 — order vs. #73.** (a) **#73 flake fix → #74 PR2 → #73 required-check
  switch after a green window that includes PR2** — recommended; (b) #73
  required check first, #74 E2E after.
- **Q9 — PR split.** (a) **2 PRs (unit+config, E2E)** — recommended;
  (b) one PR; (c) 3 PRs (unit, config, E2E).

## 9. Acceptance checks for implementation

PR1:

```bash
npm run lint && npm run typecheck
npx vitest run tests/actions/members-guards.test.ts tests/lib/auth-permissions.test.ts \
  tests/actions/members-add-member.test.ts tests/actions/members-update-member.test.ts \
  tests/actions/members-password-flags.test.ts tests/actions/settings-update-password.test.ts \
  tests/actions/budget-actions.test.ts
npm run test:coverage        # exit 0 with the new floors; quote the summary in the PR body
# Prove the gate is live (expect a non-zero exit and a threshold error, then discard):
npx vitest run --coverage --coverage.thresholds.lines=99; test $? -ne 0
git diff --stat              # only tests/** and vitest.config.mts
```

PR2 (local Supabase running, `npm run build` done):

```bash
npx playwright test e2e/member-add.spec.ts e2e/budget.spec.ts --project=desktop --repeat-each=5 --retries=0
npx playwright test e2e/mobile-expenses.spec.ts --project=mobile --repeat-each=5 --retries=0
npx playwright test --list | grep -c "\[desktop\] › mobile-expenses"   # expect 0
npm run e2e                  # full suite green, no "flaky"
git diff --stat              # only e2e/** and playwright.config.ts
```

Both: CI `app`, `db`, `e2e` green; PR2 e2e step stays within ~+30 s of the
5.9-min median.
