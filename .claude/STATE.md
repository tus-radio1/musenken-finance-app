# Agent State

## Main Agent

Claude Code

<!-- Default only: each session's main agent is decided by its entry point (`claude` or an interactive `codex`); see root AGENTS.md. -->

## Repository Identity

<!-- Managed by /init. Re-run /init to refresh. -->

_Not initialized yet. Run `/init` to populate._

Macro requirements and design live in [docs/DESIGN.md](docs/DESIGN.md).

## Progress Tracker

Rolling progress summary (latest 5 checkpoints): [PROGRESS.md](../PROGRESS.md)

<!-- Working state below is maintained by workflow skills and manual notes. -->

<!-- Existing CLAUDE.md content preserved by scripts/install.sh. -->

# CLAUDE.md — Claude Code Orchestrator Contract

Claude Code in this repository acts as an **orchestrator, not an implementer**.
Top priorities are "conversation quality" and "context conservation".

## 1) Mission

- Organize, prioritize, and build consensus on user requests
- Delegate to appropriate agents (Codex / Opus Subagents / Antigravity)
- Integrate results, make decisions, and present next actions

## 2) Non-Goals (things Claude should NOT do directly)

- Large-scale implementation (guideline: implementations exceeding 10 LOC)
- Large-scale investigation (cross-codebase analysis, web research) → delegate to Opus subagents
- Sequential reading of lengthy logs / large numbers of files

The above must always be delegated.

## 3) Routing Policy

- **Planning** → Claude leads and finalizes; consult Codex (sol, high effort) as a design consultant for complex/high-stakes design (architecture, data model, security-sensitive)
- **Implementation** → Codex subagent (via `general-purpose` or direct `codex exec`)
- **Code review** → Claude subagents: Sonnet by default, Opus for high-risk changes; `/codex:review` as an additional cross-tool lane for high-risk diffs
- **External research, broad analysis** → `general-purpose` subagent (Opus); Antigravity may assist in the information-gathering phase as needed
- **Multimodal input (PDF, images, etc.)** → Claude handles directly (Opus 4.7+ has strong multimodal capabilities); delegate large-scale analysis to the `general-purpose` subagent
- **Error root cause analysis** → `codex-debugger`
- **Cross-model second opinion (high-stakes design/plan verification, tiebreaks)** → Antigravity CLI (`agy`, Gemini 3.x)
- **Minor fixes (single file, small changes)** → Claude handles directly

Model/effort lane map (SSOT, incl. Codex-side sol/terra/luna routing): `.claude/rules/model-routing.md`.
Codex delegation detail (when to delegate, triggers, prompt contract): `.claude/rules/codex-delegation.md`.
Antigravity delegation detail (second-opinion policy, prompt contract): `.claude/rules/antigravity-delegation.md`.

## 4) Delegation Trigger

Delegate when any of the following apply:

1. Output is likely to exceed 10 lines
2. Need to read 3 or more files
3. Web information or up-to-date information needs to be verified

Codex-specific triggers (multi-file changes, design decisions, trade-off analysis, unclear root cause): see `.claude/rules/codex-delegation.md` — Delegation Decision.

## 5) Execution Patterns

### A. Foreground (wait for result)
Use when the next step depends on the result. Request a 3–5 bullet summary as the return format.

### B. Background (parallel work)
Continue user interaction while processing in the background. Launch independent tasks concurrently.

### C. Save-to-file (large output)
Save results exceeding 20 lines to `.claude/docs/` and return only a summary to the conversation.

## 6) Output Contract to User

- Lead with the conclusion, then rationale, then next actions
- Make uncertainty explicit (distinguish between speculation, unverified, and needs confirmation)
- Always show executed commands, changed files, and test results

## 7) Quality Gates (before final response)

- Change intent matches the user's request
- Diff files have been self-reviewed
- At least one executable test/check has been run
- If failures exist, clearly state the cause and blast radius

## 8) Language Protocol

See `.claude/rules/language.md` (SSOT): think in English, respond to the user in Japanese, code/identifiers/commands in English.

## 9) Repository Conventions

- Python environment uses `uv` (do not use `pip` directly)
- Existing rules in `.claude/rules/` take highest priority
- Research notes are stored in `.claude/docs/research/` (keep empty when distributing templates)
- Document map: `CLAUDE.md` = orchestrator contract; `.claude/docs/DESIGN.md` = 要件定義書 (macro requirements/design); `PROGRESS.md` = micro work progress (latest 5 checkpoints); `docs/manual/<theme>/` = Japanese spec/status summaries (`.claude/rules/manual-docs.md`).

# ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
# @orchestra:template-boundary
# ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

## Repository Identity

<!-- Managed by /init. Re-run /init to refresh. -->

_Not initialized yet. Run `/init` to populate._

Macro requirements & design live in **[.claude/docs/DESIGN.md](.claude/docs/DESIGN.md)** (要件定義書).
Keep this section thin — a brief identity line + pointer. Thick content belongs in DESIGN.md.

# ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
# @orchestra:repo-boundary
# ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

<!-- Working state below: appended by /feature, /design-tracker, /checkpointing, and manual notes. -->

## Progress Tracker

Rolling progress summary (latest 5 checkpoints): [PROGRESS.md](./PROGRESS.md)

## Current Work: P2 release (Codex handoff)

<!-- Maintained by the Claude main agent as a rate-limit fallback. If Claude is unavailable, a Codex session can resume from here. The main agent commits this file on the PR branch right before each push. Last updated: 2026-10-24. -->

**Status (2026-10-25):** P2 is complete; #52–#57 merged to develop and staging DB deploys succeeded. Release PR #58 (develop → main) opened. On merge: approve the Production `Deploy Supabase` immediately (#57 code calls new RPCs `soft_delete_member`/`claim_receipt_cleanup`); then smoke-check login, expense + receipt upload, club-ledger transfer, audit-log page.
**User decisions (2026-10-25):** transfers approved at creation; financial_accounts UI deferred; audit-log viewer = admin + 会計; existing 58 orphaned receipt files (~11.8 MB) are KEPT (no prod deletion) — only prevent new ones. Recorded in roadmap.md via PR docs/p2-wrapup.
**Next:** after release, ask the user what to do next (remaining ideas: UI stage 4 optional items, R6 multi-step write RPCs, e2e as a required check, main-PR review requirement, Speed Insights measurement).
**Authorization (user):** after verification, push + open PRs without asking; still ask before merges, prod deploy approval, remote data writes. Merged branches/worktrees may be deleted.
**Routing rule (user):** clear-spec / simple tasks → Codex Luna xhigh (`--model "${CODEX_MODEL_LUNA:-gpt-6-luna}" --config model_reasoning_effort=xhigh`); design / review / debugging → Sol. Implementers must not touch `.claude/STATE.md` (not even revert it).

**Binding permission decisions (P1):** approvers = admin + 会計, never own rows, past fiscal years admin-only; admin may change own rows via edit form (audited, fail-closed); budget edit: admin always, 会計 current FY only; leaders cannot approve or edit others' rows; 部長/副部長 read the club ledger read-only. Details: `.claude/docs/plans/p1-typed-permissions.md` §10, `.claude/docs/plans/accounting-role-split.md`.
**Known residual issues:** non-admin `deleteMember` 0-row/auth-cascade problem; admin can self-approve in two logged steps; orphaned storage files; `TransferForm` not mounted; no `financial_accounts` / audit-log UI.

**Environment notes:**
- Prefix commands with `export PATH=/home/yuulis/.nvm/versions/node/v24.21.0/bin:$PATH` (else node v18 + Windows codex shim → "Missing optional dependency @openai/codex-linux-x64").
- Supabase CLI 2.121.0; project is linked, so always `--local`; never `db push`/`--linked`. Slim stack: `supabase start -x studio,logflare,vector,realtime,mailpit,imgproxy,edge-runtime`. Keep Docker load low: no restarts, few E2E runs.
- E2E: export env from `supabase status -o env` without printing keys (API_URL → NEXT_PUBLIC_SUPABASE_URL + SUPABASE_URL, ANON_KEY → NEXT_PUBLIC_SUPABASE_ANON_KEY, SERVICE_ROLE_KEY → SUPABASE_SERVICE_ROLE_KEY); port 3000 is another project's dev server → `E2E_PORT=3100`.
- Prod ref `csphhemmhzayyhlasirc`, staging ref `gygyuqivcvwgvyuekqvy`; prod DB deploys (main) need approval by Yuulis.
- Roadmap (Japanese): `docs/manual/project-status/roadmap.md`.


## Current Work: Issue #61 dependency security + package updates (Codex handoff)

<!-- Maintained by the Claude main agent. Last updated: 2026-12-03. -->

**Status (2026-12-04):** Steps A+B DONE + verified (lint, typecheck, 701 unit tests, build, npm audit 0 incl. dev, E2E 70/70). PR to develop opened. Kept: ESLint 9 (Next plugins peer ranges), TypeScript 5 (typescript-eslint lacks TS7), Supabase CLI 2.120.0 (v3 needs --remote on db push, rejects [inbucket]) — follow-up candidates.
**User decisions (2026-12-03):** migrate zod to v4 in THIS PR (with @hookform/resolvers); include MAJOR upgrades too (lucide-react 1, react-day-picker 10, TypeScript 7, ESLint 10, vitest 5, @supabase/ssr 0.12, etc.); add `.github/dependabot.yml` (weekly npm + github-actions).
**Next:** after merge, release to main with user approval; Issue #61 closes on main merge. Follow-up: Supabase CLI v3 migration ([inbucket]→[local_smtp], --remote, --yes).
**Acceptance:** `npm run lint && npm run typecheck && npm run test && npm run build`; `npm audit --omit=dev` has no critical/high; E2E (`E2E_PORT=3100 npm run e2e`) once at the end.
**Closes:** #61 (put `Closes #61` in a commit message).


## Current Work: Subsidy PR1 — status fixes (Codex handoff)

<!-- Maintained by the Claude main agent. Last updated: 2026-12-04. -->

**Branch:** `fix/subsidy-pr1-status` (from develop 10812e2). Design: `.claude/docs/plans/subsidy-ledger-design.md` §12 item 1; gaps G1/G3/G4/G6/G7 in `.claude/docs/research/subsidy-status-gap-2026-12.md`.
**Status (2026-12-04):** implemented (Codex Luna) + verified by main: pgTAP 434, unit 713, lint/typecheck/build, E2E 70/70 (build must be run with local Supabase env exported). Commit d9a6cb0; PR to develop opened. Remaining before release: prod read-only count of `receipt_received` per FY.
**Scope:** (1) #83 validation enum from DB enum + consistency test; (2) add `receipt_received` to legacy ledger/budget filters; (3) stop deleting transactions on 未執行 (part of #90); (4) #91 備考 editable in 審査通過 (server, UI, DB guard); (5) #92 RLS: applicant may update only `pending` (all applicant columns) and `approved` (receipt_url + remarks); (6) 却下 only from 受付済 (UI + server); (7) confirmation dialog before status change.
**User decisions (2026-12-04):** legacy 未執行 virtual-expense rule is NOT in PR1 (PR4; #90 stays open). Prod read-only count of `receipt_received` per FY: Claude runs it — Supabase MCP returned Unauthorized, still pending before release.
**Closes:** #83, #91, #92. Refs #84, #90.
**Acceptance:** `npm run lint && npm run typecheck && npm run test && npm run build`; `npx supabase db reset` then `npx supabase test db`; E2E once at the end (`E2E_PORT=3100 npm run e2e`).

## Current Work: Issue #62 + GHSA-3q6h-chcv-26c9 profile writes (Codex handoff)

- Status: implementing (Codex Luna xhigh, prompt in session scratchpad `luna-impl.md`).
- Branch: `fix/issue-62-ghsa-3q6h-profile-writes` (from develop 98a440f).
- Decisions: (A) drop `profiles_update_own` via new migration `20261204110000_drop_profiles_update_own.sql` + pgTAP `profiles_self_update.test.sql`; code-compatible, ships with code in one release. (B) `addMember` writes `profiles` / `user_roles` with service role after permission check; on profile/role failure delete the created Auth user (compensating rollback). New test `tests/actions/members-add-member.test.ts`.
- Acceptance: `npm run lint && npm run typecheck && npx vitest run && supabase db reset --local && supabase test db --local && supabase db lint --local`.
- Remaining after merge: read-only check for orphan Auth users without profiles (issue #62 item 3); close GHSA after prod release.

## Current Work: Issue #98 temp-password token hook (Codex handoff)

<!-- Maintained by the Claude main agent. Last updated: 2026-12-04. -->

- Branch: `fix/issue-98-temp-password-token-hook` (from develop 2e8aa90). Design analysis: `.claude/logs/codex/20261204T064921Z-issue98-design.md`.
- Status (2026-12-04): implemented (Codex Luna) + verified by main: lint, typecheck, vitest 729, build, pgTAP 525, db lint, E2E 70/70. PR to develop opened. Hook error observed locally: HTTP 403, msg `temp_password_expired` (login matches status+message only).
- Next: after develop merge, user enables the hook on staging Dashboard (Authentication → Hooks → Customize Access Token → Postgres `public.custom_access_token_hook`) and verifies; same for production after the main release.
- User decisions (2026-12-04): (1) in-window must-change users are denied ALL data via PostgREST (restrictive RLS on the 11 user-facing public tables + gate in user-callable SECURITY DEFINER RPCs); expired users are refused token issue/refresh by a Custom Access Token hook. (2) Up to 1h residual validity of JWTs issued before a reissue is accepted (no auth.users lookup in RLS).
- Binding design: RLS gate reads `auth.jwt()->'app_metadata'->'must_change_password'` (strict JSON true); no extra custom claim. Hook `public.custom_access_token_hook(jsonb)`, executable only by `supabase_auth_admin`. `/settings` layout + page must render without DB reads for must-change users. Settings action must refresh the session after clearing flags on every success path.
- Release: migration + code ship together; after each DB deploy the user enables the hook in the Dashboard (Authentication → Hooks) for staging, then production. Enabling before the function exists breaks sign-in.
- Acceptance: `npm run lint && npm run typecheck && npx vitest run && npm run build`; `supabase db reset --local && supabase test db --local && supabase db lint --local`; E2E once (`E2E_PORT=3100 npm run e2e`).
- Closes: #98.

## Current Work: Audit log PR2 — attribution + coverage (Codex handoff)

<!-- Maintained by the Claude main agent. Last updated: 2026-12-04. -->

- Done (2026-12-04): #130 (PR #132/#133) and GHSA-vr88 PR1 (PR #134/#135) released to production and verified read-only; #130 and GHSA-vr88-3rgj-h5qg closed.
- PR1 recap: shared trigger `private.audit_row_change()` on transactions/subsidy_items/budgets/user_roles/profiles; `audit_logs` has `source`/`actor_kind`/`operation_id`; API roles cannot write audit_logs; service-role writes recorded as `changed_by NULL, actor_kind 'service'`. Specs: `.claude/logs/codex/*ghsa-vr88-design-sol.md` (full design), `.claude/logs/codex/20261204T085929Z-ghsa-vr88-pr1-spec.md` (PR1).
- PR2 (user said go, 2026-12-04). Spec (binding): `.claude/logs/codex/20261204T100115Z-audit-pr2-spec.md`, split into PR2a (branch `fix/audit-log-coverage` from develop 0bc77be: record_id TEXT, 5 more tables, actor_label + system fiscal-year RPC, Edge Function auth) then PR2b (9 user-JWT RPCs). User decisions 2026-12-04: multi-step DB workflows are atomic (all-or-nothing); Auth metadata failure after update_member keeps DB changes and returns a retry error. prod `system_config` is empty → full snapshots OK. Scope: replace human-initiated service-role DB writes (members, budgets/groups, applicant subsidies, fiscal-year Edge Function) with narrow user-JWT RPCs so the trigger attributes the actor; audit more tables (financial_accounts, accounting_groups, fiscal_years, roles, system_config); `record_id` → TEXT. Spec by Sol (effort low) first, then Luna xhigh implements.
- User decisions carried over: fail closed; profiles snapshots keep id/name/grade/deleted_at values only; migration + code ship together.
- Acceptance: `supabase db reset --local && supabase db lint --local --fail-on error --level error && supabase test db --local`; `npm run lint && npm run typecheck && npx vitest run && npm run build`; E2E once (`E2E_PORT=3100 npm run e2e`).
- PR2a status (2026-12-04): implemented (Luna) + reviewed twice (Sol low) + verified by main: pgTAP 671, vitest 734, lint, typecheck, build, E2E 70/70 (pre-cron-change tree), local before/after record_id migration check (7 rows identical). Commit 9f107fa; PR to develop opened. Fiscal-year rollover moved to pg_cron SQL (`private.rollover_fiscal_year()`, decision: `.claude/logs/codex/20261204T103649Z-audit-pr2a-cron-decision.md`); Edge Function `update-fiscal-year` source + deploy step removed.
- PR2a release follow-ups (need user OK): delete the hosted Edge Function `update-fiscal-year` on staging and production; optionally run `SELECT private.rollover_fiscal_year();` on staging to exercise system attribution; Vault `project_url` / `service_role_key` only removable after checking other consumers. Verify cron job (owner postgres, `0 15 31 3 *`, new command) read-only after each deploy.
- PR2b next: branch `fix/audit-log-attribution` from develop after PR2a merges; spec section "PR2b" in `.claude/logs/codex/20261204T100115Z-audit-pr2-spec.md`.
- PR2a released (2026-12-04): PR #136 → release PR #137; production deploy verified read-only (cron job owner postgres, new command, tz GMT, record_id text, 10 triggers, private fn ACLs). Hosted Edge Function `update-fiscal-year` deleted on staging and production (user OK). Staging rollover run by the user in the SQL Editor returned true; 2 system-attributed audit rows, no leftover context.
- PR2b status: branch `fix/audit-log-attribution`; implemented (Luna) + Sol low review (no privilege escalation; test gaps closed by Luna) + verified by main: pgTAP 849, vitest 737, lint, typecheck, build, E2E 70/70. Not fixed by decision: (1) ambiguous RPC response after commit in addMember → compensation deletes the Auth user, which cascades profiles/user_roles (consistent, operator retries); (2) admin self-demotion + Auth sync failure → that admin cannot re-save; another manager can. After release: close nothing (no issue); clean up branches/logs.

## Current Work: Issues #63 / #64 / #65 remaining gaps (Codex handoff)

<!-- Maintained by the Claude main agent. Last updated: 2026-12-04. -->

**Branch:** `fix/issue-63-65-fiscal-year-audit` (from develop 28aff04 = main after #139).
**Gap analysis (Sol low):** `.claude/logs/codex/20261204T124933Z-issues-63-65-gap.md`. Most of #64/#65 was resolved by PR #136/#138.
**Already settled (do not reopen):** 未執行 no longer deletes transactions (Subsidy PR1, user decision; virtual-expense rule tracked in #90). Member Auth sync after the DB RPC is non-atomic by user decision (DB commits, Auth failure returns a retry error).
**Remaining scope:** (#63) same-day `is_current` switch when a year whose period contains today is created late; daily idempotent catch-up cron; rollover no-op when already current; partial unique index on `is_current`; docs for switch/recovery/verification (`cron.job_run_details`). (#64) audit event for `resetPasswordMember` with actor (no secrets), audit written before the Auth call (fail closed); fix stale `docs/manual/project-status/features.md:207`. (#65) pgTAP repeat-call / no-double-audit assertions; docs on member DB-atomic + Auth retry guarantee.
**Status (2026-12-04):** spec `.claude/logs/codex/20261204T125224Z-issues-63-65-spec.md` (Sol low); implemented (Luna xhigh); Sol low review = ship (`.claude/logs/codex/20261204T134122Z-issues-63-65-review.md`; main fixed the wrong-period snapshot ordering). Verified by main: pgTAP 929, vitest 744, lint, typecheck, build, E2E 70/70. Migration `20261204170000_close_fiscal_year_and_password_audit_gaps.sql` aborts if >1 current year and requires cron.timezone UTC/GMT (prod GMT). Release: code first, then migration (reset fails closed until the RPC exists). After prod deploy: read-only check cron job `0 15 * * *` + current year.
**Closes (planned):** #63, #64, #65.
**Acceptance:** `npm run lint && npm run typecheck && npm run test && npm run build`; `npx supabase db reset` then `npx supabase test db`; E2E once at the end (`E2E_PORT=3100 npm run e2e`).

## Current Work: GHSA-7pq8-h3hf-r6x2 read visibility (Codex handoff)

<!-- Maintained by the Claude main agent. Last updated: 2026-12-04. -->

- Branch: `fix/ghsa-7pq8-read-visibility` (from develop b66479a). Brief (Sol low): `.claude/logs/codex/20261204T141958Z-ghsa-7pq8-brief.md`.
- **Owner decisions (binding, 2026-12-04):**
  - A: open groups (`type` general / NULL): every non-deleted transaction (all statuses, all fields) readable by active members (Tier 1-6).
  - B: restricted groups (non-null type other than general/club): admin, 会計, 部長, 副部長, plus users holding a role linked to that group. A creator keeps READ on their own rows after losing membership (no access to others' rows).
  - C: `subsidy_items`: full rows readable by the applicant, by anyone who can read the group's transactions (same rule as A/B/club), and by admin/会計. No column projection.
  - D: `profiles` / `user_roles`: readable by all active members (Tier 1-6), student IDs included (keep current directory). Document this as policy. Tier 7 sees only own rows.
  - E: `/api/receipts` signs only when the path is referenced by a `transactions.receipt_url` / `subsidy_items.receipt_url` / `subsidy_items.evidence_url` row the caller can read through their RLS client. Unreferenced paths / deleted rows → deny.
  - F: Tier 7 (仮部員・OB・OG): may log in, change password, settings, home. No ledger, no directory, no others' applications, no new applications/edits. Tier 7 overrides other roles. Own existing applications (and their receipts) read-only.
  - G: historical years use current membership (no membership history).
- Spec (binding, Sol low): `.claude/logs/codex/20261204T144949Z-ghsa-7pq8-spec.md`.
- Prod role inventory (read-only, 2026-12-04): Tier 7 names in prod are `OB・OG` (type general, 46 users) and `仮部員` (0 users); no separate `OB`/`OG`. No Tier 7 user holds another role. Tier 7 users' rows: 20 transactions all `refunded`, 13 subsidies all `paid` → no open claims affected.
- Status (2026-12-05): implemented by Luna xhigh (run hit the 3600s timeout before reporting; work was complete). Verified by main: lint, typecheck, vitest 753, db reset, db lint, pgTAP 1035, db:types no drift, build, E2E 76/76 (export SUPABASE_URL/NEXT_PUBLIC_SUPABASE_URL/NEXT_PUBLIC_SUPABASE_ANON_KEY/SUPABASE_SERVICE_ROLE_KEY from `npx supabase status -o env` — `--local` returns nothing), git diff --check. Sol low review: ship (`.claude/logs/codex/20261204T160245Z-ghsa-7pq8-review.md`). Commits 862ae26 (DB), 18fe2d6 (docs), 2575223 (app). PR to develop next.
- Release: code and migration ship together. New `/api/receipts` fails closed (502) until `can_read_receipt` exists, so approve the Production DB deploy right after the main merge. After prod deploy: read-only check that the restrictive policies and `can_read_receipt` exist, then close GHSA-7pq8.

## Current Work: Issue #94 wallet selection (Codex handoff)

<!-- Maintained by the Claude main agent. Last updated: 2026-12-06. -->

- Branch: `fix/issue-94-wallet-selection` (from develop b5f7593).
- Owner decisions (binding, 2026-12-03, issue comment): only 会計 and admin may choose / correct the wallet (金庫 / 口座), at register, edit, and approve. Applicants' forms never show the selector. Wallet master UI (#81) out of scope.
- Spec (binding, Sol low): `.claude/logs/codex/20261206T131031Z-issue94-spec.md` sections 1-7 (+ docs bullet of 8).
- User decision (2026-12-06): #94 only. Spec section 8 (cumulative per-wallet balances across groups/years) is OUT — that is #67, still undecided. Do not change balance computation.
- Release: app first, then DB migration right after (old applicant forms resending a stale wallet would be rejected by the new DB guard).
- Status (2026-12-06): Luna xhigh implemented (uncommitted; migration `20261206140000_issue94_wallet_selection.sql`, pgTAP `transaction_wallet_permissions.test.sql`, E2E `e2e/transaction-wallets.spec.ts`). Luna reported vitest 773, pgTAP 1053, build, targeted E2E pass. Diff checked by main (no out-of-scope files; validation test flip on empty wallet ID is intentional per spec §3; pgTAP fixture in accounting_role_split now uses default cash). Main full re-check passed (lint, typecheck, vitest 773, db reset, db lint, pgTAP 1053, build, E2E 86 passed / 4 skipped; types drift only the known CLI 2.121 vs 2.120 view nullability, file untouched). Sol low review = fix-first (`.claude/logs/codex/*issue94-review.md`): edit-path approve with inactive wallet / reject+wallet change; DB guard skips active check on wallet-unchanged approval. Luna fix done; main re-check passed (vitest 775, pgTAP 1065, build, E2E 86/4 skipped). Sol re-review: one remaining must-fix — DB guard must reject direct UPDATE to `rejected` combined with a wallet change. Luna fix2 done (DB guard rejects rejected+wallet change, 42501); main re-check: db reset, db lint, pgTAP 1069, vitest 775, lint, typecheck pass (fix2 is DB-only, so build/E2E not re-run after it; E2E 86/4 skipped passed before fix2). Committed and PR to develop opened. Next: wait for ALL CI incl. e2e, merge to develop, open/update release PR to main; prod DB deploy approval is the user's (approve after the Vercel deploy finishes). After prod: read-only check of guard_transactions_write, then close #94 via main merge.
- Acceptance (expected): `npm run lint && npm run typecheck && npx vitest run && npm run build`; if a migration is added, `supabase db reset --local && supabase db lint --local && supabase test db --local`; E2E once (`E2E_PORT=3100 npm run e2e`).
- Closes: #94.

## Current Work: Issue #84 subsidy status enforcement + meanings (Codex handoff)

<!-- Maintained by the Claude main agent. Last updated: 2026-12-07. -->

- Branch: `fix/issue-84-subsidy-status` (from develop d7f3fc1). Gap analysis (Sol low): `.claude/logs/codex/20261206T153014Z-issue84-gap.md`.
- Already done in PR1 (#122): rejected-only-from-accepted in UI + server action, confirmation dialog on every UI status change, applicant restrictions, 未執行 no longer deletes transactions.
- User decisions (2026-12-07): (1) PR scope = DB guard for rejected-only-from-accepted (also binds 会計/admin) + status descriptions matching flows.md and shown on screen + fix summaries/headings + flows.md update. (2) Home "this fiscal year" subsidy aggregate: terminal states paid/rejected/application_rejected/unexecuted count as 完了; the other 6 count as 申請中. (3) Transaction `refunded` label/description change is a separate issue #146 (label only, no enum change; new label still undecided) — NOT in this PR.
- Owner decisions carried over (2026-12-03): 会計/admin may otherwise change status freely incl. backwards (confirm + audit); applicant may delete own pending application.
- Acceptance: `npm run lint && npm run typecheck && npx vitest run && npm run build`; `supabase db reset --local && supabase db lint --local && supabase test db --local`; E2E once (`E2E_PORT=3100 npm run e2e`).
- Status (2026-12-07): implemented (Opus: DB guard migration `20261207100000_issue84_subsidy_rejected_transition.sql` + pgTAP; Sonnet: status descriptions/guide/summaries/docs). Main fixed flows.md gap table (8 resolved / 2 remain → #90). Verified by main: lint, typecheck, vitest 781, db reset, db lint, pgTAP 1097, build, E2E 86 passed / 4 skipped. Committed; PR to develop opened. Release: migration is compatible with current code (action already enforces the rule) → ships together.
- Routing (user, 2026-12-07): Claude subagents; Sonnet for simple work.
- Closes: #84.

## Current Work: Issue #90 subsidy ↔ ledger, PR4 link foundation (Codex handoff)

<!-- Maintained by the Claude main agent. Last updated: 2026-12-07. -->

- Branch: `feat/subsidy-pr4-link-foundation` (from develop 7d6d3f4). Design: `.claude/docs/plans/subsidy-ledger-design.md` (§0 decisions, §12 PR breakdown). PR1 (#122) and PR3 (#94) done; #84 added a DB guard for 却下 (no `set_subsidy_status` RPC yet).
- User decisions (2026-12-07): (1) no interim minimal fix — proceed with the full Option A from PR4 onward; #90 stays open until the series lands. (2) Legacy virtual items in 未執行 count as an expense only when `actual_amount > 0` (no fallback to requested_amount). (3) That rule applies to ALL fiscal years (no cutoff year).
- Tape-measure double count RESOLVED (2026-12-07, user ran it in prod SQL Editor, verified read-only by main): subsidy item 637dcf86-… (巻き尺, 未執行) `actual_amount` 2198 → 0; the club-fee transaction 07bbf27d-… (-2,198, refunded) stays. FY2026 未執行 with actual > 0 is now 10 items, 43,837 yen.
- Prod read-only counts (2026-12-07): 未執行 FY2025 4 (all actual 0, no receipt); FY2026 27 (11 with actual, sum 46,035; 2 have a receipt file but actual 0 → 会計 should enter actual amounts). Only 4 transactions have `subsidy_item_id` (all FY2025 paid items).
- Routing (user, 2026-12-07, latest): subagents = Codex — Luna xhigh for implementation, Sol low (read-only) for spec/design/review. (PR4 spec and the PR4 implementation run started before this were Claude Opus.)
- Status (2026-12-07): implemented by Opus (started before the Codex routing switch): 4a `eb38b79` (schema migration 20261208100000 + types + pgTAP), 4b `a4760d9` (get_budget_usage migration 20261208110000 + ledger TS + badge + docs). Main verified: verify_delegation clean; lint, typecheck, vitest 820, db reset, db lint, pgTAP 1331, build pass; E2E 86 passed/4 skipped (implementer run; CI e2e is the gate). Codex Sol low final review = ship (`.claude/logs/codex/20261207T040807Z-pr4-final-review.md`); spec lock-order line fixed (transactions → items).
- 4b RELEASED (2026-12-07): #153 → develop, release #154 → main; prod Deploy Supabase approved + success; prod read-only check OK (last migration 20261208110000, get_budget_usage handles unexecuted, flag false, 0 links). PR4 complete; #90 stays open. Branches deleted. NEXT: PR2 (`set_subsidy_status` RPC with version + audit, design §12 item 2), parallel with PR5; route via Codex (Sol low spec/review, Luna xhigh implement).
- PR5 (2026-12-08): spec `.claude/docs/plans/subsidy-pr5-spec.md` (decisions Q1=A, Q2=A, Q3=B, Q4=C). Implemented by Claude Opus (5a/5c with Codex review) then fixes by Codex Luna; reviews Opus ship + Codex Sol ship. Commits on feat/subsidy-pr5-purchase-path: 8b3cdc6 PR5a (migration 20261208140000), 0cfbb68 PR5b (app), 388d059 PR5c (migration 20261208150000 direct-write guards). Main verified: lint, typecheck, vitest 969, pgTAP 1717. 5a RELEASED (2026-12-08): #161 → develop, #162 → main, prod approved + success, prod read-only OK (last 20261208140000, 0 invalid tx versions, 5 RPCs definer/search_path/authenticated-only, flag false, 0 links, distributions unchanged). 5b RELEASED (2026-12-08): #163 → develop, #164 → main, Vercel Production success (no DB change). 5c: #165 merged to develop, staging deploy success (last 20261208150000, guard subsidy_purchase_direct_write_guard present, flag false). 5c RELEASED (2026-12-08): release #166 → main, prod approved + success; prod read-only OK (last 20261208150000, guard present, flag false, 0 links, tx/item distributions unchanged). PR5 COMPLETE. NEXT: PR6 (receipt check, filing lock + snapshot, linked 未執行; plus the Q1 correction RPC) — spec via Codex Sol. Q1 reading CONFIRMED by user (2026-12-08): FIRST attachment of an unlinked refunded expense is allowed (UI warning + checkbox), later allocation changes blocked. OPEN (user asked 2026-12-08): correction procedure for a mistaken allocation on a refunded purchase — none in-app yet; must exist before the flag is turned on (proposal: admin-only audited correction RPC, in PR6). DECIDED A (user, 2026-12-08): build an admin-only, audited correction RPC (unlink / re-allocate a refunded linked purchase; reason required; only while the item is not filing-locked and has no confirmed grant) in PR6; it is a precondition for turning the flag on. Prod soft-deleted transactions = 0 (5b adds deleted_at filters).
- PR6 (2026-12-08): spec `.claude/docs/plans/subsidy-pr6-spec.md` written by Claude Opus (subagents = Claude since PR6 start; tell Claude subagents NOT to call Codex). Decisions (user, 2026-12-08): Q1=A (no extra receipt filing after 領収書提出済), Q2=B (admin may self-correct; admin is normally 1 person; audit + dry-run carry `self_involved`, UI warns), Q3=A (linked item with purchases cannot go back to 受付中). Stages: 6a migration 20261208160000 (filings table, set_subsidy_status + p_partial_purchase_confirmed, correct_linked_purchase_allocation), 6b app, 6c migration 20261208170000 (Data API guard). Flag stays false. 6a IMPLEMENTED (user said go 2026-12-08) by Claude Opus: commit c72495f on feat/subsidy-pr6a-schema (migration 20261208160000_subsidy_pr6_lifecycle.sql, 3 new pgTAP files, scripts/test-subsidy-lifecycle-concurrency.sh, 4 PR2 assertions replaced by design). Main verified: pgTAP 1957 (needs db reset first: concurrency scripts leave linked data that breaks subsidy_links_schema/privileged_mutation tests), lifecycle concurrency 16 PASS, lint, typecheck, vitest 969. Opus review: ship (.claude/docs/reviews/pr6a-review.md). Staging + prod pre-check OK (0 linked items, 0 links, flag false). FOLLOW-UPS: S1 correction RPC cannot handle soft-deleted union item (allow removal-only pairs or block soft-delete of linked items with refunded links) — fix in 6b/6c; S2 6c requested_amount guard is a hard prerequisite for flag on (C→S snapshot partial ack); S3 6b decoder must accept new linked warning/blocker enums; N3 S→C also requires evidence+fresh ack (deviation, keep). 6a RELEASED (2026-12-08): #167 → develop (CI db first failed: md5 of PR2 classifier depended on local CRLF checkout; fixed by hashing replace(prosrc,E'\r','')), staging OK, release #168 → main, prod approved + success; prod read-only OK (last 20261208160000, both RPCs definer/search_path=''/authenticated-only, filings RLS on, ACL authenticated=r service_role=r, 0 filings, 0 locked, 0 linked items, 0 links, flag false). Prod baseline (corrected, 2026-12-08 after 6a): tx 283 (pending 52, approved 51, refunded 174, received 4, rejected 2; 0 soft-deleted); items FY2025 paid 33, unexecuted 4, application_rejected 3, pending 2; FY2026 rejected 18, unexecuted 27, paid 13, approved 5, pending 4 (no item writes since 2026-12-07 03:28 UTC; earlier baseline in notes lacked pending). 6b IMPLEMENTED by Claude Opus: commit 79612d7 on feat/subsidy-pr6b-app (40 files; vitest 1021, pgTAP 1957, build, E2E 105/4 local — local build/E2E may have picked non-overridden vars from .env.local via Next auto-load; CI E2E is the authoritative run). Main verified lint/typecheck/vitest 1021. Opus review: ship (.claude/docs/reviews/pr6b-review.md). FOLLOW-UPS before flag on (plan: fold into 6c PR): F1 linked-status-preview shows pending purchases also as 確認できない (display invalid_count - pending_count); T1 dialog-level tests (status dialog linked branch: partial checkbox invalidation, filing checkbox reset, double submit; CorrectAllocationDialog add-item + conflict refresh); N1 correction dialog in-flight guard; N6 partial label should key off partialPurchaseConfirmed; N8 会計区分 vs 会計グループ wording; N5 edit lock should consider links of any role; plus 6a S1/S2/N1. 6b RELEASED (2026-12-08): #169 → develop (CI incl. e2e green), release #170 → main, Vercel Production success (sha 0e96a43); prod DB unchanged (last 20261208160000, flag false, 0 links, 0 linked items, 0 filings). 6c IMPLEMENTED on feat/subsidy-pr6c-guards: 646b939 (migration 20261208170000_subsidy_pr6_linked_item_guards.sql: guard_subsidy_items_linked_content, private.subsidy_item_has_active_links, soft_delete_subsidy_item refuses active links, set_subsidy_status N1 audit), 107faaa (app F1/T1/N1/N5/N6/N8), ae15efd (SF2 message → 未執行 first, N1 label, N4 audit label via partial_purchase_confirmed_input, pgTAP N5, spec). DECIDED S1=A (user, 2026-12-08): block soft-delete of linked items with active links (deviation from original spec §7, now recorded in spec). Main verified: pgTAP 2015, vitest 1044, lint, typecheck; implementer E2E 107/4 with all app env vars exported (no .env.local values). Opus review: ship (.claude/docs/reviews/pr6c-review.md). 6c RELEASED (2026-12-08): #171 → develop, staging OK, release #172 → main, prod approved + success, Vercel success; prod read-only OK (last 20261208170000, guard_subsidy_items_linked_content enabled, 1 set_subsidy_status overload, definer/search_path='' on set_subsidy_status/soft_delete_subsidy_item/subsidy_item_has_active_links, flag false, 0 links/linked items/filings; items unchanged vs corrected baseline; tx 303 = +25 user-created in 24h, 0 non-user tx audit rows). PR6 COMPLETE. NEXT: PR7 (grants; Q4=C — only 支援課 confirmed amount, no auto proportional expected grant) — start only on user go-ahead; subagents = Codex. PR7 CHECKLIST: N2 — classifier O6 ignores grant links (item with only a rejected grant link can reach 受付中 → update_own_subsidy_item could change group/amount); count all links in O6 or check subsidy_item_has_links in that RPC. Subagents switched back to Codex (user, 2026-12-08). Older .sh scripts fail in CRLF checkout (core.autocrlf=true) — consider .gitattributes `*.sh text eol=lf` separately.
- PR7 (2026-12-08/09): branch feat/subsidy-pr7-grants. Spec `.claude/docs/plans/subsidy-pr7-spec.md` by Codex Sol (commit 9b47911); user decision Q1=A (admin `void_subsidy_grant` in scope); Sol spec review fix-first → 3 fixes applied (complete-existing validation, `historical_grant_link_count`, replay versions). 7a IMPLEMENTED by Codex Luna xhigh (resumed after a user pause): 048ea2f (migration 20261208180000_subsidy_pr7_grants.sql: create/confirm/cancel/complete/void grant RPCs, aggregates incl. historical_grant_link_count, set_subsidy_status/classifier update, N2, grant revision guard; pgTAP subsidy_grant_rpc/lifecycle; scripts/test-subsidy-grant-concurrency.sh LF via .gitattributes) + 13a5297 (Sol review fixes: dry-run blockers, 23505→55000 on create UUID collision, explicit reason_required, mixed-history test, SQLSTATE asserts). Sol re-review: ship. Main verified: pgTAP 2152, grant concurrency 17, status/purchase/lifecycle concurrency PASS (LF copies; status script needs rg → not installed here, ran with grep), types identical to 2.120.0 output, lint, typecheck, vitest 1044. 7a RELEASED (2026-12-09): #173 → develop (CI green), staging OK, release #174 → main, prod approved + success; prod read-only OK (last 20261208180000, 5 grant RPCs + set_subsidy_status definer/search_path=''/authenticated-only (1 overload), guard_subsidy_items_grant_revision enabled, flag false, 0 links/linked items/filings, tx 303, items 109 incl. 8 soft-deleted — item counts match baseline when deleted rows are included; last item audit 2026-12-07 03:28). Subagents switched to CLAUDE (user, 2026-12-09): opus for spec/review/difficult impl, sonnet simple. 7b IMPLEMENTED by general-purpose-opus on feat/subsidy-pr7b-app: 79f7932 (app: grant actions/dialogs/history/preview, lib/subsidy-grant.ts + subsidy-grant-data.ts, status hints, audit labels, manuals, Vitest + e2e/subsidy-grant.spec.ts), 45e5f01 (.gitattributes `supabase/**/*.sql text eol=lf` — CRLF checkout broke local db reset on the 7a migration's $old$ anchors), 50a7a09 (review fixes S1 create never rotates UUID on failure/conflict, S2 修正中 wording incl. installments, N2, N6). Opus review `.claude/docs/reviews/pr7b-review.md`: fix-first (S1,S2) → fixed. Main verified: lint, typecheck, vitest 1113, pgTAP 2152, build, E2E 121/4 (pre-fix full run) + grant spec 14 after fix (implementer). Implementer disclosed one `grep ... .env.local | head -0` (no output) — reported to user. DECIDED (user, 2026-12-09): partial-installment badge = A (keep 修正中). Deferred to 7c: N1 app/actions.ts:472/601/913 check only purchase links (pending grant wallet/description editable via direct server action). 7b RELEASED (2026-12-09): #175 → develop (CI incl. e2e green), release #176 → main, Vercel Production success (sha d747f83); prod DB unchanged (last 20261208180000, flag false, 0 links). 7c IMPLEMENTED by general-purpose-opus on feat/subsidy-pr7c-guards: c5fc87e (migration 20261208190000_subsidy_pr7_grant_write_guards.sql: trigger a_guard_subsidy_grant_direct_writes + private.transaction_has_any_grant_link; API roles may change only remarks on grant rows; DELETE refused; key 42501 subsidy_grant_rpc_required_for_write; post-condition DO block; pgTAP subsidy_grant_write_guards (T5 expectation in subsidy_links_guards changed intentionally); grant concurrency races 16-17; app/actions.ts N1 refuses grant-linked rows), 81be1d5 (review S1 column ACL + permissive FOR ALL checks, N1 comment, N4 tests). Opus review `.claude/docs/reviews/pr7c-review.md`: ship. Main verified: pgTAP 2398, grant concurrency 19, lint, typecheck, vitest 1125; implementer E2E 121/4 (1st run 2 flaky timeouts in subsidy-status.spec.ts, rerun clean). 7c RELEASED (2026-12-09): #177 → develop (CI green), staging OK, release #178 → main, prod approved + success, Vercel success (sha 53dee77); prod read-only OK (last 20261208190000, a_guard_subsidy_grant_direct_writes enabled and first, helper definer/search_path=''/owner postgres, no API write on subsidy_item_links, flag false, 0 links/linked items/filings, tx 303, items 109, last item audit 2026-12-07 03:28). PR7 COMPLETE. NEXT: PR8 (current-FY migration: read-only inventory, preview, convert_subsidy_to_linked; then flag-on readiness) — start only on user go-ahead; subagents = Claude. Open nits carried: 7b N3/N5/N7, 7c N2/N3 (see reviews).
- PR8 (2026-12-09): spec `.claude/docs/plans/subsidy-pr8-spec.md` by general-purpose-opus; Opus spec review `.claude/docs/reviews/pr8-spec-review.md` fix-first (S1 no FK on conversions, S2 7c N1/N4 already fixed, S3 inventory RLS) → applied. DECIDED (user, 2026-12-09): Q1–Q7 = A (Q1 after per-item comparison `.claude/logs/pr8/item-comparison.md`, local only). Prod inventory FY2026 (67 items incl. 6 soft-deleted): convertible 5 (4 審査通過 no purchase −63,300 予算残; 巻き尺), reimbursement_not_filed 10 (かわロボ), paid 13, rejected 17, unexecuted_no_purchase 16. KHR-3HV 3 items share one ¥186,450 経費申請 (allocate 136,400/34,100/15,950; convert all 3 before refund). Prod data fix (user-run, 2026-12-09 15:51 JST, option B): refunded 経費申請 フライスの小型集塵ユニット ¥30,300 (金庫) linked via transactions.subsidy_item_id to its paid legacy item → removed a ¥30,300 double count in 備品購入費; verified (FK set, version 2, V3 double counts 0, audit UPDATE actor unknown, FK rows 5); options doc `.claude/logs/pr8/frais-double-count-options.md`. 8a IMPLEMENTED by general-purpose-opus (classifier: 提出済/受領済/却下 classified before legacy FK check, per main request), migration 20261209100000_subsidy_pr8_conversion.sql + pgTAP subsidy_conversion_rpc/inventory + scripts/test-subsidy-conversion-concurrency.sh; Codex Sol (medium) review ship, nits N1 (fixed 1.2 s wait in concurrency script) and N2 (pin SQLSTATE/key on execution paths of some tx blockers) carried to 8b (`.claude/docs/reviews/pr8a-review.md`). Main verified: pgTAP 2702, conversion concurrency 17, grant 19, types identical, lint, tsc, vitest 1125. 8a RELEASED: #179 → develop (CI incl. e2e green), staging OK, release #180 → main, prod approved + success; prod read-only OK (last 20261209100000, flag false, 0 conversions/links/linked items/filings, tx 303, items 109, FK rows 5, RPCs definer/search_path=''/authenticated-only, conversions table RLS on + no API write, last item audit 2026-12-07 03:28). Subagent routing: Codex until 2026-12-09 19:20 JST, then Claude. NEXT: 8b (app: 移行 screen + preview, linked-item edit dialog fix R5, audit labels, manuals + flag-on runbook in Japanese, nits 7b N3/N5/N7, 7c N3, 8a N1/N2), then 8c (readiness R1–R11, staging rehearsal Q7, user flips flag). 8b IMPLEMENTED (Codex Luna) on feat/subsidy-pr8b-app: e501d9a (app), 10c22b4 (Opus review `.claude/docs/reviews/pr8b-review.md` fix-first S1 E2E/S2 Vitest), 9f8f631 (tests + nits N1–N7/N10 by Luna, 2 rounds; Sol re-review F1–F5 fixed; main fixed R2-1 attachment E2E and reverted a loosened status-display assertion; R2-2 grant-spec flag reset left as is, pre-existing from PR7). Main verified: pgTAP PASS, vitest 1157, lint, tsc, build, full E2E 135/4 skipped/1 failed (my own -0 bug, fixed) + conversion+grant E2E after reset ×2 = 58 passed. 8b RELEASED (2026-12-10): #181 → develop (CI incl. e2e green, merge 5a52c4a), staging read-only OK (last 20261209100000, flag false, 0 conversions/linked), release #182 → main (CI green, merge 30453dd), no DB deploy run (app only), Vercel Production success (sha 30453dd); prod read-only OK (last 20261209100000, flag false, 0 conversions/links/linked items, items 109, tx 303). Subagent routing: CODEX (Luna xhigh impl, Sol low read-only review). 8c READINESS (2026-12-10, main, read-only): R1 OK (8a+8b live, prod last 20261209100000, Vercel 30453dd); R2 OK now (flag false, 0 links/linked/filings/conversions, last item audit 2026-12-07 03:28 UTC; re-run right before flip); R4 OK (exactly 1 active bank wallet 銀行口座 f4f5e744); R3 inventory §4.3(2) unchanged vs 12-09 (67 = convertible 4 approved_no_purchase −63,300 + 1 unexecuted_with_candidate; needs_manual_action 10 reimbursement_not_filed −43,837 expenses; paid 13; soft_deleted 6; rejected 17; unexecuted_no_purchase 16; possible_double_count 0); R6 OK (#181/#182 CI incl. subsidy E2E with local flag on); R10 OK (§14 nits closed in 8a/8b; 8b N8/N9/N11 accepted); R11 OK (closed in 6c per PR6 line). OPEN for user: R3 decision on the 10 かわロボ reimbursement_not_filed items, R5 prod UI check by 会計 (flag off: inventory + preview visible, execute disabled), R7 announcement, R8 staging rehearsal — staging DB has 0 subsidy items, 1 tx, 2 profiles (needs test data first), R9 rollback SQL review. DECIDED (user, 2026-12-10): R8 = A (seed staging with rehearsal data via user-run SQL, user flips staging flag, 会計 converts on the staging Preview app, main runs V1–V9; seed SQL + Japanese runbook `docs/manual/subsidy-migration/staging-rehearsal.md` delegated to Codex Luna, proven locally first); かわロボ 10 items = A (members file 経費申請, 会計 converts each right after filing; legacy until then). Staging app = Vercel Preview of develop, stable alias https://musenken-finance-app-git-develop-musenken-finance-app.vercel.app (Vercel Authentication first; log in as Staging Admin 0e2a1d02 — the 会計 profile 9701edd2 is the non-login system user). R8 STAGING REHEARSAL DONE (2026-12-10): user seeded 8 [リハーサル] items + 2 tx (SQL Editor 'enable RLS' appended an ALTER after COMMIT → harmless 42P01; runbook now says Run without RLS), flipped staging flag 03:30 UTC, converted 6 items in the UI (shared receipt 136,400/34,100/15,950 = 186,450 fully allocated), soft-deleted 未執行・返金申請なし, paid item stays legacy. V1–V9 all OK (6 conversions = 6 audit rows, V3–V6 0 rows, V8 only the paid item left). Deviation: user entered 実経費額 on the 3 shared items before converting (temporary double count, resolved by conversion; flag-on runbook now says do not enter 実経費額 before converting). Staging flag left 'true'. 8c PROD DONE (2026-12-10): R5/R7/R9 done by user; R2 re-run OK; user flipped prod flag 03:56:21 UTC; V8 baseline saved; 会計 converted 5 items (Bambu −7,500 income, KHR-3HV ×3 −40,900/−10,200/−4,700 income, 巻き尺 with refunded ¥2,198 tx) — KHR items were converted WITHOUT the shared ¥186,450 tx, then linked via 「既存の経費申請を紐付け」 136,400/34,100/15,950 (fully allocated, tx still approved). Prod V1–V9 all OK (5 conversions = 5 audit rows, V3–V6 0 rows, V7 FY2025 42 legacy, V8 diff = converted amounts; items 109, tx 303, linked 5, links 4). Released #187 (docs/STATE) + Dependabot #186 via release #188 → main (CI incl. e2e green, merge 2e9904e, Vercel Production success); #90 CLOSED. PR8 COMPLETE. Operational follow-up (会計): convert each of the 10 かわロボ reimbursement_not_filed items right after its 経費申請 is filed. Lesson: shared-receipt items can be converted without attachment and linked afterwards; runbook already warns not to enter 実経費額 before converting. NEXT: none for PR8.

- PR2 (2026-12-07): spec `.claude/docs/plans/subsidy-pr2-spec.md` with user decisions Q1=A' (only S→D into/out of 受領済), Q2=A, Q3=A, Q4=A; conflict SQLSTATE 55000 (40001 makes PostgREST 14 retry forever). Branch `feat/subsidy-pr2-status-rpc`: a5c62c4 PR2a (migration 20261208120000 RPC+version) + d74f36e (types regenerated with CI's CLI 2.120.0; local 2.121.0 output differs on one pre-existing line), da27b8f PR2b (app dialog), f7012e6 PR2c (migration 20261208130000 direct-status guard), 1d43949 spec. Implemented by Codex Luna xhigh; Sol review fix-first → fixed (dialog stale preview + dry-run conflict) → ship. Main verified: lint, typecheck, vitest 831, db reset, pgTAP 1451 (2a alone 1433). Luna E2E 89/4 skip (local env). 2a RELEASED (2026-12-08): #155 → develop, release #156 → main, prod Deploy Supabase approved + success; prod read-only OK (last migration 20261208120000, 0 invalid versions, RPC definer + search_path "" + EXECUTE authenticated only, flag false, status distribution unchanged). 2b RELEASED (2026-12-08): #157 → develop, release #158 → main, Vercel Production success (no DB change). 2c: #159 merged to develop, staging DB deploy success (last migration 20261208130000, guard trigger a_guard_subsidy_items_status_write present, flag false). 2c RELEASED (2026-12-08): release #160 → main, prod Deploy Supabase approved + success; prod read-only OK (last migration 20261208130000, guard present, flag false, 0 links, status distribution unchanged). PR2 COMPLETE. NEXT: PR5 (purchase path; lock tx then items, two-session tests, close update_own_subsidy_item receipt_url for linked). Release: 2a = branch feat/subsidy-pr2a-rpc PR #155 → develop → main → prod; then 2b; 2c only after 2b live in prod. Note: build/E2E must use `supabase status --output env` values (an exploratory Luna run hit the external Supabase Auth via .env.local; login failed, no writes).
- 4a RELEASED (2026-12-07): #151 → develop, release #152 → main; prod Deploy Supabase success; prod read-only check OK (links table, 2 cols, all legacy_virtual, flag false, last migration 20261208100000). 4b pre-checks OK (0 legacy tx on 未執行 items; FY2026 10 items / 43,837; other FY 0).
- Release plan: PR-A = branch `feat/subsidy-pr4a-schema` (up to eb38b79) → develop → main → Production DB approval (user). Then PR-B = this branch (4b) → develop → main, only after (1) 4a is live in prod and (2) [DONE 2026-12-07] user confirmed: all 10 かわロボ班 items are NOT reimbursed yet and actual amounts are correct → no double count; future club-fee reimbursement uses the tape-measure procedure (normal expense + item actual → 0) or PR5 linking. Before 4b prod deploy: read-only prod checks from spec §7.
- PR5/PR6 notes: RPCs lock transactions then items (id order); add two-session concurrency tests; close `update_own_subsidy_item` receipt_url path for linked items (PR5).
- Spec decisions (user, 2026-12-07): Q2 = A (PR2 next, parallel with PR5; flag on only after PR2+PR5+PR6+PR7). Q1 = A (`[未執行] 品名`, 備考「支援金の対象外（未執行）。購入額を班の支出として計上」, badge 「支援金対象外（未執行）」). Legacy 未執行 rows are display-only (no 5-stage approval); future reimbursement via PR5 link + PR8 conversion; interim cases use the tape-measure procedure.
- RELEASE GATE for 4b (reimbursement check): cleared 2026-12-07 — see Release plan.
- Data cleanup DONE (user ran it, main verified read-only 2026-12-07): 2 FY2026 未執行 items (9357c228-…, 31a76e70-…) receipt_url NULL, both objects deleted from bucket `receipts`, evidence_url kept. Tape-measure receipt file stays.
- Note: Supabase MCP on prod is read-only (UPDATE rejected); prod data writes must be run by the user.

## Current Work: Issue #69 direct receipt upload (Codex handoff)

<!-- Maintained by the Claude main agent. Last updated: 2026-12-10. -->

- Branch: `fix/issue-69-direct-receipt-upload` (from origin/develop). The PR8 8c branch `chore/subsidy-pr8c-readiness` still holds 4 unpushed handoff/runbook commits; it is untouched.
- User decision (2026-12-10): fix via browser-direct upload to Storage with a server-issued signed upload URL (Issue's mid-term option), keeping the 10 MB limit. No interim 4 MB fix.
- Routing: Codex (Sol read-only for spec/review, Luna xhigh for implementation). Spec call raised to effort medium because the change is security-sensitive.
- Spec: `.claude/docs/plans/issue69-direct-upload-spec.md` (Sol, effort medium). User chose MINIMAL scope (2026-12-10): signed upload URL issuance + direct browser upload + server completion check (size/MIME via storage metadata) + bucket reconciliation migration + SSOT test + retire `uploadReceiptAction`/`bodySizeLimit`. DEFERRED to a new follow-up issue: upload-intent table, DB attachment metadata guard, automatic orphan cleanup job, content inspection.
- Prod fact (read-only, 2026-12-10): prod bucket `receipts` has `file_size_limit = NULL` (staging 10485760); MIME list matches. The reconciliation migration is a release gate.
- Status (2026-12-10): DONE on branch — commits a8d2e20 (bucket migration 20261210130000), dcdea59 (issue/complete actions), 5ec6e63 (client direct transfer), afa1feb (review fixes: protected mismatch cleanup, generation-owned pending paths, stale-state checks, CSP localhost dev-only, tests), 413843d (re-discard after a cancelled transfer settles). Sol reviews: FIX-FIRST → FIX-FIRST (regression) → SHIP (`.claude/logs/codex/*-issue69-rereview2.md`). Main verified on 413843d: lint, typecheck, vitest 1178, db reset, db lint, pgTAP 2712, build, E2E desktop 99 passed / 2 skipped. Follow-up hardening issue #183 (intents, DB attachment guard, orphan cleanup, magic bytes). Next: PR → develop, CI, merge, release PR → main, user approves Production Deploy Supabase, read-only check prod bucket file_size_limit = 10485760, exact-10MiB PDF check on a deployed environment (Issue acceptance), then close #69.
- Acceptance: npm run lint; npm run typecheck; npm test; supabase db reset --local; supabase db lint --local --fail-on error --level error; supabase test db --local; npm run build; npm run e2e -- --project=desktop.
- 2026-12-10: #184 merged to develop (3a6a59b). User verified on staging: an exactly 10,485,760-byte PDF uploaded and attached to a transaction (main confirmed read-only). Staging Deploy Supabase FAILED: #189 (Issue #67) applied 20261210120000 first, so 20261210100000 sorted before the remote head. Fix: renamed to 20261210130000 on branch `fix/issue-69-migration-order`. Next: PR → develop, staging deploy success, release PR → main (#184 + #189 + #190), Production approval, verify prod bucket limit, close #69.



## Current Work: Issue #66 fiscal year required on transactions (Codex handoff)

<!-- Maintained by the Claude main agent. Last updated: 2026-12-10. -->

- Branch: `fix/issue-66-fiscal-year-required` (from develop c472d64).
- Read-only check (2026-12-10): `transactions.fiscal_year_id IS NULL` = 0 rows in prod (303 total) and staging (4 total); column is nullable in both.
- User decision (2026-12-10): fix `updateTransaction` + `create_transfer` to fail when no fiscal year matches, AND add `NOT NULL` on `transactions.fiscal_year_id` (new migration must sort after 20261210130000).
- Status (2026-12-10): DONE on branch. New migration 20261210140000_require_transaction_fiscal_year.sql (create_transfer raises 22023 when no FY covers the date; NULL-row precheck; SET NOT NULL). create/update actions return 「取引日に対応する会計年度がありません」 (no FY) or 「会計年度の取得に失敗しました」 (lookup error). Removed pgTAP fixture T21 (FY-less expense; unreachable now). Opus review: SHIP. Main verified: lint, typecheck, vitest 1199, db reset, db lint, pgTAP 2747, build, E2E desktop 135 passed / 4 skipped / 2 failed (subsidy-status.spec.ts, passed 3/3 on rerun → flaky).
- Next: PR → develop, CI, merge, staging deploy, release PR → main, Production approval, close #66.
- Closes: #66.

## Current Work: Issue #68 student number change → Auth email (Codex handoff)

<!-- Maintained by the Claude main agent. Last updated: 2026-12-10. -->

- Branch: `fix/issue-68-student-number-email` (from develop 1c2469d).
- Problem: `updateMember` (app/(authenticated)/members/manage/actions.ts) updates profiles + user_metadata but not the Auth email, so login (deriveEmail(student_number, true)) only works with the old number.
- Design (Opus, 2026-12-10): `.claude/docs/plans/issue-68-student-number-email.md`. Duplicate email on `updateUserById` returns 500 (not `email_exists`), so pre-check before any write. Order: pre-checks → Auth email update (`email_confirm: true`) → `update_member` RPC → revert email if RPC fails → existing metadata sync. Sync when current email != deriveEmail(new, true) (case-insensitive), via `planLoginEmailSync` in lib/account.ts.
- User decisions (2026-12-10): D1 non-student accounts untouched; D3 initial password unchanged; D5 no new-number notice; D4 keep non-admin managers' permission as is; D2 after prod release, read-only prod query for members whose email mismatches their number (SELECT only).
- Status (2026-12-10): Sonnet implemented (actions.ts updateMember + helpers, lib/account.ts planLoginEmailSync, tests). Main verified: lint, typecheck, vitest 1233 passed. Opus review: SHIP with 2 minors (test must enforce `.neq("id", userId)` on the duplicate lookup; log RPC error as {code,message} only) → fixed by Sonnet (stub models neq; RPC log {userId,code,message}). Main verified: lint, typecheck, vitest 1236 passed, build OK. No DB change (no db reset/pgTAP needed).
- Next: PR → develop, CI incl. e2e, merge, release PR → main, then D2 read-only prod query.
- Closes: #68.

## Current Work: Issue #87 member lifecycle roles (Codex handoff)

<!-- Maintained by the Claude main agent. Last updated: 2026-12-10. -->

- Branch: `fix/issue-87-member-lifecycle-roles` (from develop ed12e1a).
- Findings (2026-12-10, read-only): prod has exactly one `仮部員` and one `OB・OG` (type general, global); no `OB`/`OG`. Staging has none → `initialize_member` / `retire_member` currently fail there with P0002. Improvement 3 (error on missing role) already done by the 2026-12-04 RPCs; app maps P0002 to on-screen errors.
- Scope: migration `20261210150000_ensure_member_lifecycle_roles.sql` inserts `仮部員` / `OB・OG` (general, global) only when no row with that name exists (prod no-op); pgTAP `member_lifecycle_roles.test.sql`. No app/seed changes.
- Acceptance: `supabase db reset --local && supabase test db --local && supabase db lint --local --fail-on error --level error`.
- Closes: #87.
- Status (2026-12-10): DONE. PR #199 → release PR #200; staging + production deploys succeeded; prod read-only check: one row each, migration recorded. #87 closed; branch deleted.

## Current Work: Issue #70 rejection reason + member search combobox (Codex handoff)

<!-- Maintained by the Claude main agent. Last updated: 2026-12-10. -->

- Two parallel branches from develop ef41901, each in its own worktree (Sonnet implementers):
  - `fix/issue-70-rejected-reason`: rejection reason REQUIRED (trimmed, max 500) from both the approval dialog and the edit form (new `components/transaction/rejected-reason-field.tsx`, not admin-fields.tsx); shown as 「却下理由」 in the applicant's expense list and the ledger detail; E2E 承認・却下 asserts it. No migration. Closes #70.
  - `feat/member-search-combobox`: shadcn Command (cmdk) combobox for all 4 member pickers (ledger edit 申請者/承認者, subsidy edit 申請者, subsidy filter 申請者, audit-log 操作者); shared `buildMemberOptions` puts 「会計」 first (after 「(未設定)」/「すべて」 sentinels); IME Enter must not select.
- User decisions (2026-12-10): reason required; combobox applies to all 4 pickers.
- Status (2026-12-10): both implemented; worktrees were cut from main 10fc40e, so main rebased each onto develop ef41901 → combobox 87fa2fc, #70 e19fe98. Main verified both: lint, typecheck, vitest (combobox 1258, #70 1284). Combobox added deps cmdk + dev jsdom/@testing-library. #70 assumption: legacy rejected rows with NULL reason must get a reason when edited; admins may edit the reason of an already-rejected row.
- Opus reviews: #70 FIX-FIRST (legacy NULL-reason rejected rows uneditable) → fixed 709ec2f: reason required only on transition INTO rejected (client onSubmit + server isStatusChanged); empty reason on unchanged rejected row keeps stored value; vitest 1304. Combobox SHIP w/ minors → fixed 9c0e205 (highlight current selection, JP a11y labels, NFKC search, audit page uses await getAccountingUserId(), form keyed by params, jsdom pinned 27.0.1 for Node 22); vitest 1261.
- Known follow-up (pre-existing, not fixed): subsidies manage client-page reads accounting id from NEXT_PUBLIC env/fallback, not DB system_config.
- E2E (local, all projects): #70 709ec2f 139 passed / 4 skipped; combobox 9c0e205 137 passed / 4 skipped.
- 2026-12-10: PR #201 (#70) CI green, merged to develop (5a28c0e) with user OK (auto-mode classifier blocks `gh pr merge` without explicit user approval). PR #202 (combobox) rebased onto 5a28c0e; vitest 1329. Next: #202 CI → merge (ask user), release PR develop → main, Production approval, close #70.
