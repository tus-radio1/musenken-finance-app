# PR2 implementation spec: `set_subsidy_status`

Status: binding technical specification, subject only to the user decisions in **Open questions**.  
Destination: `.claude/docs/plans/subsidy-pr2-spec.md`  
Scope: issue #90 series, design §12 item 2; #84 and the subsidy status portion of #65.

## User decisions (2026-12-07, binding)

- **Q1 = A'** (modified A): S → D (領収書提出済 → 受領済) is `allow` (with confirmation). Every other entry into D and every exit from D stays `consult` (blocked). Backward moves of non-paid items are `warn` (reason + confirmation). The matrix in §6 reflects this (S → D = A).
- **Q2 = A**: entry into C/S requires nonblank `receipt_url` and `actual_amount > 0`.
- **Q3 = A**: 会計 may change current-FY items only; admin may change past-FY items with a nonblank reason.
- **Q4 = A**: existing amount editing stays as is in PR2; correction controls are deferred.
- Release in three stages: PR2a (schema + RPC), PR2b (app), PR2c (direct-status-write guard) — PR2c only after PR2b is live and verified in production.

## TL;DR

- Route every subsidy status change through one atomic, audited RPC with dry-run and optimistic concurrency.
- Preserve legacy accounting and never delete or modify transactions during status changes.
- Keep the linked-ledger feature flag false; PR2 rejects linked lifecycle changes until PR6/PR7 extend the RPC.

## Analysis

### 1. Authority and scope

The authoritative design is `.claude/docs/plans/subsidy-ledger-design.md`:

- §0 overrides older recommendations, including the approved rule that moving backward from 受領済 preserves payments (`:35–49`).
- All actual status changes require confirmation; warn never changes transactions; consult is blocked without an agreed procedure (`:288–324`).
- RPCs recheck authorization and business rules, compare expected status/version, and audit atomically (`:344–359`).
- PR2 owns the transition table, dry-run, version and transactional audit (`:475–476`).

**In scope**

1. Legacy-item status transitions, with explicit safety restrictions below.
2. A version column covering all item updates.
3. DB enforcement against direct status updates.
4. Replacement of existing UI status writes, dry-run dialog and Japanese error mapping.
5. Tests, operational checks and manual updates.

**Out of scope**

| Release | Responsibility retained there |
|---|---|
| PR5 | Purchase creation/linking, allocation edits/deletion, combined purchase approval (`design:482–485`). |
| PR6 | Linked receipt verification, filing lock, filing snapshot, linked 未執行 and receipt retention (`design:486–487`). |
| PR7 | Real grant creation/confirmation and linked completion to 受領済 (`design:488–489`). |
| PR8 | Conversion of legacy items (`design:490–491`). |
| Other work | Ledger formula changes, refund workflow, transaction correction workflow and wallet changes. |

PR2 must not create duplicate implementations of PR1 status fixes, #84 rejection enforcement, #94 wallet guards or PR4 link invariants.

### 2. Current-state findings

References in this section describe the checked repository, not a live production inspection.

| Finding | Evidence |
|---|---|
| Ten DB status values exist: `pending`, `accounting_received`, `rejected`, `application_in_progress`, `application_rejected`, `approved`, `receipt_received`, `receipt_submitted`, `unexecuted`, `paid`. | `lib/database.types.ts:488`, `:608`; Japanese meanings in `docs/manual/business-flows/flows.md:200–211`. |
| `subsidy_items` has `ledger_mode` and `filing_locked`, but no `version`. | Complete generated Row/Insert/Update definitions at `lib/database.types.ts:208–217`; PR4 columns at `supabase/migrations/20261208100000_subsidy_pr4_link_foundation.sql:17–21`. |
| Application status changes are restricted to 会計/admin. | `lib/roles/permissions.ts:259–260`; `app/(authenticated)/subsidies/manage/actions.ts:54–61`. |
| Current status action directly updates the table. Only 却下 gets a prior-status predicate; there is no version comparison. | `app/(authenticated)/subsidies/manage/actions.ts:63–90`. |
| Desktop and mobile status controls feed the shared client handler; the handler opens confirmation, then calls the direct-write action. | `manage/_components/manage-desktop-table.tsx:153–165`, `manage/_components/manage-mobile-card-list.tsx:132–146`, `manage/client-page.tsx:170–195` under `app/(authenticated)/subsidies/`. |
| Generic manager item editing strips unknown status keys; its public update shape contains no status. It separately edits 算定額 and actual amount. | `manage/actions.ts:106–136`; `lib/validations.ts:122–141`; `manage/client-page.tsx:251–260`. |
| Applicant creation explicitly starts at `pending`; applicant edit validation strips status. | `app/(authenticated)/subsidies/actions.ts:96–112`, `:183–195`. |
| Applicant editing is limited by the action to own pending/approved items. | `app/(authenticated)/subsidies/actions.ts:199–217`. |
| RLS permits 会計/admin updates and admin ALL operations. Therefore changing only the action does not close the Data API path. | `supabase/migrations/20260320100100_add_rls_policies.sql:138–151`. |
| #84 enforces entry into 却下 only from 受付済, including trusted writers; API inserts already rejected are denied. | `supabase/migrations/20261207100000_issue84_subsidy_rejected_transition.sql:25–48`. |
| The applicant guard compares complete row JSON minus editable allowlists. A version trigger must respect its execution order. | Same migration `:17–24`, `:66–79`. |
| PR4 keeps mode/lock under trusted RPC control and blocks direct linked status/amount/receipt changes. | `supabase/migrations/20261208100000_subsidy_pr4_link_foundation.sql:791–807`. |
| Linked transactions and deferred invariants already exist; transaction-first locking is necessary. | Same migration `:337–340`, `:556–591`, `:740–760`. |
| An existing trigger audits item mutations. Audit source supports `db_trigger` and `db_rpc`. | `supabase/migrations/20261204140000_trusted_audit_row_triggers.sql:1–6`, `:328–330`. |
| Current audit trigger records old/new snapshots and actor from `auth.uid()`. | `supabase/migrations/20261208100000_subsidy_pr4_link_foundation.sql:182–189`, `:256–262`. |
| Definer RPC conventions include empty search path, actor checks, row locks and restricted EXECUTE. | `supabase/migrations/20261025120000_soft_delete_member_rpc.sql:2–15`, `:31`, `:71–72`; `20261204140000_trusted_audit_row_triggers.sql:189–215`. |
| Password-pending checks and filing authorization helpers exist. | `supabase/migrations/20261204120000_temp_password_gate.sql:156–165`, `:181–201`. |
| Wallet authorization is already implemented separately. | `supabase/migrations/20261206140000_issue94_wallet_selection.sql:1–21`. |
| 未執行 already preserves transactions; PR4 counts its positive actual amount as expense without income. | `docs/manual/business-flows/flows.md:184–185`; live aggregation migration `supabase/migrations/20261208110000_subsidy_pr4_budget_usage_dual_mode.sql:31–84`. |
| Feature flag defaults false and explicitly requires PR2/PR5/PR6/PR7 before enabling. | `supabase/migrations/20261208100000_subsidy_pr4_link_foundation.sql:282–305`. |
| DB deployment branches map develop to staging and main to production. | `.github/workflows/deploy-db.yml:5`, `:15–22`. |

## Plan

1. Resolve Q1–Q4 before implementing the final production transition policy.
2. Release PR2a: additive schema, versioning and RPC, compatible with the current app.
3. Release PR2b: RPC-based application paths and documentation.
4. Release PR2c: close direct status writes after PR2b is verified in production.
5. Keep the feature flag false throughout; perform the read-only checks below.

Unanswered questions do not authorize the recommended option. The conservative behavior specified below is implementable, but user-sensitive restrictions must be approved before production release.

## Patch Strategy

### 3. Schema and migration files

Proposed filenames, adjusted upward if another migration lands first:

| Release | Migration | Contents |
|---|---|---|
| PR2a | `20261208120000_subsidy_pr2_status_rpc.sql` | Version column/trigger, private classifier, public RPC, privileges, audit metadata support. |
| PR2c | `20261208130000_subsidy_pr2_status_write_guard.sql` | Direct status update/insert guard; no feature-flag change. |

Add:

```sql
ALTER TABLE public.subsidy_items
  ADD COLUMN version integer NOT NULL DEFAULT 1
  CONSTRAINT subsidy_items_version_positive CHECK (version > 0);
```

Use integer so generated client numbers remain exact. Overflow must abort, never wrap.

Version rules:

- Existing rows and new rows start at 1.
- Every UPDATE that changes any field except `version` or `updated_at` increments exactly once.
- Updates changing only `updated_at` do not increment.
- A caller cannot assign a version. Trusted and API updates both receive the DB-computed value.
- Same-status RPC no-ops issue no UPDATE.
- Soft deletion, receipt edits, amount edits and group changes increment.
- Hard deletion remains outside this version contract.

Create an INVOKER `BEFORE INSERT OR UPDATE` trigger named `zz_subsidy_items_version`, ordered after existing write guards. Its function rejects API-supplied nondefault version on insert and changed version on update, then computes the version. Do not mark it SECURITY DEFINER: otherwise `current_user` no longer identifies API writers.

Existing applicant guards must run before the computed version changes. Verify actual trigger names/order after reset; rename the new trigger if required. Add an explicit order regression test.

Do not modify existing editable-column allowlists merely to let applicants write `version`.

### 4. Exact RPC contract

```sql
CREATE FUNCTION public.set_subsidy_status(
  p_id uuid,
  p_expected_from public.subsidy_status,
  p_expected_version integer,
  p_to public.subsidy_status,
  p_reason text DEFAULT NULL,
  p_approved_amount integer DEFAULT NULL,
  p_dry_run boolean DEFAULT false
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = '';
```

Owner: `postgres`. Revoke all EXECUTE from `PUBLIC`, `anon`, `service_role`; grant EXECUTE only to `authenticated`. Revoke API execution of private classifier/context helpers.

No actor parameter, override parameter, arbitrary patch or transaction identifier. The actor is exclusively `auth.uid()`.

Required nonnull inputs: ID, both statuses, expected version and dry-run. Expected version must be positive. Explicit `NULL` dry-run is invalid.

Normalize reason with `btrim`; empty becomes null; maximum 1,000 characters. Approved amount must be a nonnegative integer within PostgreSQL integer range. Zero is distinct from missing.

`p_approved_amount`:

- May be supplied only when moving from a different status to `approved`.
- Null means reuse the persisted approved amount.
- The effective approved amount must be nonnull for entry into `approved`.
- Other targets cannot alter the amount through this RPC.
- Same-status `approved` plus a nonnull amount is invalid; use the existing amount edit workflow, subject to Q4.

### 5. Authorization

Apply identically to dry-run, execution and same-status requests:

| Actor | Permission |
|---|---|
| Active 会計 | Eligible legacy transitions, subject to Q3 fiscal-year policy. |
| Active admin | Eligible legacy transitions, subject to the same business restrictions. |
| Applicant without 会計/admin | Denied, including own item. |
| 部長、副部長, group manager, other member | Denied unless independently 会計/admin. |
| Tier 7 | Denied even if another role grants management. |
| Password-change-pending, deleted/missing profile | Denied. |
| Anonymous or null UID | Denied. |
| Service role | No EXECUTE grant; no actor substitution. |

After role checks, recheck `can_file_into_group(item.accounting_group_id)`. No applicant ownership requirement for a manager, and no new self-approval prohibition: changing subsidy status is not transaction reimbursement approval.

Nonexistent and soft-deleted items return the same not-found error. Unauthorized actors must not learn the current status/version or item existence.

### 6. Full transition table

Abbreviations:

| Code | DB value | Label |
|---|---|---|
| P | `pending` | 受付中 |
| A | `accounting_received` | 受付済 |
| I | `application_in_progress` | 申請中 |
| R | `rejected` | 却下 |
| X | `application_rejected` | 申請拒否 |
| V | `approved` | 審査通過 |
| C | `receipt_received` | 領収書受領済 |
| S | `receipt_submitted` | 領収書提出済 |
| U | `unexecuted` | 未執行 |
| D | `paid` | 受領済 |

Legacy matrix (Q1 = A', Q2 = A decided):

- `A` = allow, `W` = warn, `C` = consult, `F` = forbidden.
- `N` = allow-class no-op, subject to authorization and exact expected values.
- All A/W mutations require confirmation.
- Every cell has the role restrictions in §5; no applicant status transitions exist.

| From \ To | P | A | I | R | X | V | C | S | U | D |
|---|---|---|---|---|---|---|---|---|---|---|
| P | N | A | W | F | W | W | W | W | W | C |
| A | W | N | A | A | W | W | W | W | W | C |
| I | W | W | N | F | A | A | W | W | W | C |
| R | W | W | W | N | W | W | W | W | W | C |
| X | W | W | W | F | N | W | W | W | W | C |
| V | W | W | W | F | W | N | A | W | A | C |
| C | W | W | W | F | W | W | N | A | A | C |
| S | W | W | W | F | W | W | W | N | W | A |
| U | W | W | W | F | W | W | W | W | N | C |
| D | C | C | C | F | C | C | C | C | C | N |

The matrix follows normal steps and cross-branch warnings in design §7. D restrictions follow Q1 = A': only S → D is allowed; other D entries and all D exits are consult until a correction workflow exists (PR7/PR8). They must not be presented as reversing the approved payment-preservation decision.

**Evaluation precedence**

1. Authorization and input validity.
2. Item existence, filing authorization and fiscal-year policy.
3. Exact expected status/version comparison.
4. Same-status no-op, rejecting supplied amount.
5. Forbidden non-A → R.
6. Linked-item restriction.
7. Legacy consult restrictions.
8. Target preconditions and reason requirements.
9. Matrix allow/warn classification.

**Preconditions and effects**

| Condition | Requirement / effect |
|---|---|
| Any entry into V | Effective approved amount required; set it atomically with status. |
| Any entry into C/S | Q2 = A:  require nonempty stored `receipt_url` and `actual_amount > 0`. |
| Any entry into U | Nonblank reason required. Never delete, unlink, refund or update transactions. |
| Any W transition | Nonblank reason required; show concrete ledger effects. |
| A → R, I → X | Nonblank reason required to retain the rejection decision. |
| Consult/forbidden | No writes regardless of reason or confirmation. |
| All accepted changes | Set only status, optional approved amount, updated timestamp and computed version. |
| Backward/reopen | Preserve approved amount, actual amount, receipt fields, remarks and all transactions. |
| C/S/D/U exit | Never clear receipt fields or `filing_locked`. |
| Legacy filing | Do not set `filing_locked` or create a linked-model filing snapshot. |
| Any transition | No wallet changes, transaction creation/deletion or fiscal/group/applicant changes. |

No implicit amount clearing. Historical incomplete data is not bulk rewritten.

Skipped receipt stages with missing evidence return class `consult` and missing-evidence blockers. Normal V → C with missing evidence remains class `allow` but `can_execute=false`; this distinguishes an ordinary incomplete step from a skipped procedure.

### 7. Linked-item behavior and extension boundary

PR2 allows only authorized exact-version same-status no-ops for `ledger_mode='linked'`.

Every different-status linked request:

- Non-A → R remains `forbidden`.
- All other targets return `consult`, `linked_lifecycle_not_available`, and `can_execute=false`.
- Execution raises the mapped error without modifying the item.
- This restriction applies whether the feature flag is false or accidentally true.

This deliberate restriction avoids interpreting purchases/grants without implementing their full locking and filing rules. Existing linked data remains readable and its guards stay active.

PR6 will extend the same RPC/classifier, not add another status writer:

1. Enable linked nonpayment transitions from the design matrix.
2. Check confirmed purchases, pending purchases and partial-purchase confirmation.
3. Lock transaction rows by ID first, then item rows by ID.
4. Set irreversible `filing_locked` and record filing snapshots.
5. Enable linked 未執行 only with the agreed no-confirmed-grant rules.
6. Preserve submitted history and locks on backward transitions.
7. Implement the accepted postpayment correction state/procedure jointly with PR7.

PR7 alone enables linked completion through `confirm_subsidy_grant`; a status-only call must never invent receipt of money.

### 8. Locking, concurrency and idempotency

PR2 does not read or lock transaction rows. It locks the target item `FOR UPDATE`, then rechecks mode/status/version. Linked transitions are rejected without examining transactions or links.

The RPC changes neither group nor mode, so PR4’s deferred item link invariant, triggered only for those fields, is not newly queued (`20261208100000_subsidy_pr4_link_foundation.sql:755–760`).

**Binding future order:** if transaction reads requiring locks are introduced, lock all relevant transactions in ascending ID order before locking items in ascending ID order. Never acquire transaction locks after the target item lock. PR6 must also handle links added during discovery, with a fresh validation/retry protocol.

Both expected values must match:

```text
stored.status = p_expected_from
AND stored.version = p_expected_version
```

Mismatch raises conflict even if the stored status already equals the requested target. Do not treat a stale retry as success.

Idempotency is state-based, not request-token based:

- A same-state request with current expected values is a no-op.
- It creates no audit record, version bump or timestamp change.
- A retry after a successful mutation using old expected values returns conflict.
- The client refreshes and may recognize the desired state; it must not automatically replay the mutation.

Dry-run takes the same item lock for its short transaction and performs the same checks, but writes nothing. It is advisory; execution repeats all checks. Do not hold a DB transaction open while awaiting confirmation.

### 9. Dry-run and execution JSON

Both modes return this schema for eligible, blocked and no-op business outcomes; authorization/not-found/conflict/input errors raise exceptions.

```json
{
  "schema_version": 1,
  "id": "uuid",
  "ledger_mode": "legacy_virtual",
  "from": "approved",
  "to": "unexecuted",
  "version": 7,
  "result_version": 8,
  "class": "allow",
  "can_execute": true,
  "dry_run": true,
  "applied": false,
  "idempotent": false,
  "reason_required": true,
  "effective_approved_amount": 12000,
  "effects": {
    "transactions": "unchanged",
    "amount_fields": "preserved",
    "receipt_fields": "preserved",
    "filing_locked_before": false,
    "filing_locked_after": false,
    "legacy_ledger_may_change": true
  },
  "warnings": ["legacy_subsidy_income_removed"],
  "blockers": []
}
```

Rules:

- `version` is the version observed before execution; `result_version` is projected/current after execution.
- Blocked/no-op results retain the current version.
- Successful execution returns `dry_run=false`, `applied=true`.
- Exact same-state no-op returns `idempotent=true`, `applied=false`.
- `blockers` contains `{ "code": "...", "field": null | "reason" | "approved_amount" | "receipt_url" | "actual_amount" }`.
- Warning/blocker order is deterministic: transition restriction, amount, receipt URL, actual amount, reason.
- Dry-run with missing reason returns blockers rather than throwing, so the dialog can collect it.
- Execution of a blocked result raises the first blocker’s SQL error.
- Never return transaction data, receipt storage paths or applicant personal information.

Legacy warning keys: `legacy_ledger_recalculated`, `legacy_subsidy_income_removed`, `legacy_expense_may_disappear`, `reopen_item`, `transactions_preserved`. Show relevant keys based on source/target status; include `legacy_ledger_recalculated` for every real legacy change. These are notices, not a second ledger calculation engine.

### 10. Errors and Japanese mapping

Use stable lowercase message keys in PostgreSQL `MESSAGE`; the app maps `(code,message)`, never parses prose.

| SQLSTATE | Message key | Japanese message |
|---|---|---|
| `42501` | `subsidy_auth_required` | ログインし直してください |
| `42501` | `subsidy_status_permission_denied` | ステータスを変更する権限がありません |
| `42501` | `subsidy_password_change_required` | パスワードを変更してから操作してください |
| `42501` | `subsidy_group_filing_denied` | この会計グループでは操作できません |
| `42501` | `subsidy_past_year_denied` | 過去年度の変更には管理者権限が必要です |
| `P0002` | `subsidy_item_not_found` | 対象の申請が見つかりません。再読み込みしてください |
| `55000` | `subsidy_status_conflict` | 申請が更新されています。再読み込みして確認し直してください |
| `22023` | `subsidy_invalid_input` | 入力データが不正です |
| `22023` | `subsidy_approved_amount_required` | 審査通過にするには算定額を入力してください |
| `22023` | `subsidy_reason_required` | 変更理由を入力してください |
| `22023` | `subsidy_receipt_required` | 領収書を登録してから変更してください |
| `22023` | `subsidy_actual_amount_required` | 実経費額を入力してから変更してください |
| `42501` | `subsidy_rejected_from_invalid` | 却下にできるのは受付済の申請のみです |
| `42501` | `subsidy_transition_consult_required` | この変更には会計処理の確認が必要です。現在は実行できません |
| `42501` | `linked_lifecycle_not_available` | この申請の状況変更は、購入・提出・入金処理の対応後に利用できます |
| `42501` | `subsidy_status_rpc_required` | 画面を再読み込みして、状況変更から操作してください |
| `42501` | `subsidy_version_managed_by_database` | 申請の更新情報が不正です。再読み込みしてください |
| `40P01` / `55P03` | Any | 他の操作と競合しました。再読み込みして確認し直してください |

Never raise class-40 SQLSTATEs (`40001`, `40P01`) from RPC code: PostgREST treats them as retryable and, in PostgREST 14, retries without end (local hang observed 2026-12-07). The conflict error therefore uses `55000`.

Unrecognized errors map to 「ステータスの更新に失敗しました」 and are logged server-side with code/key, without exposing raw SQL details. No automatic mutation retry.

### 11. Audit

Retain the existing item row audit trigger. Every actual RPC mutation produces:

1. One existing `db_trigger` UPDATE row with before/after snapshots, including version.
2. One `db_rpc` UPDATE row identifying the operation, actor and reason.

RPC audit row:

- `table_name='subsidy_items'`, `record_id=p_id::text`, `action='UPDATE'`.
- `changed_by=auth.uid()`, `actor_kind='user'`, `source='db_rpc'`.
- A server-generated `operation_id` UUID.
- `old_data`: status, version, approved amount, filing lock.
- `new_data`: resulting values plus an `_rpc` object containing name `set_subsidy_status`, reason, transition class and warning keys.

These two records are intentional: row history and operation rationale. Do not call `logAuditEvent` from the action or disable the trusted trigger. Both records and the mutation must roll back if any audit insert fails.

Dry-run, conflicts, blocked requests and no-ops produce neither record.

### 12. Closing the Data API bypass

PR2c adds an INVOKER guard before privileged early returns:

- For `current_user IN ('authenticated','anon')`, UPDATE with a distinct status raises `subsidy_status_rpc_required`.
- API INSERT must have status `pending`; otherwise raise the same key.
- Unchanged status resent in a generic update remains allowed.
- Definer RPC execution runs as its owner and passes this boundary.
- Keep #84’s every-writer rule and all PR4 guards unchanged.

Do not rely on a client-set GUC or confirmation boolean to authorize status changes.

Do not revoke whole-table UPDATE: applicant receipt/remarks and manager metadata edits still need it. A trigger is chosen over column grants because existing broad table privileges would otherwise require a larger grant migration. Service-role/owner maintenance remains trusted, subject to #84 and PR4 invariants; it is not an application write path.

### 13. Application files

| File | Required change |
|---|---|
| `app/(authenticated)/subsidies/manage/actions.ts` | Replace `updateSubsidyStatus` direct UPDATE with typed RPC call. Accept expected status/version, target, reason, optional amount and dry-run. Keep application role checks; DB remains authoritative. |
| Same file | Preserve generic item editing without status. Return current version after edits or require a full refresh before another status operation. |
| `lib/validations.ts` | Extend status-action schema with the RPC inputs and exact enum reuse; positive integer expected version, integer amount, reason length. |
| New `lib/subsidy-status.ts` | Typed result decoder, stable error/warning mapping. Validate JSON shape at runtime; malformed results fail closed. No independent authorization/classification table. |
| `lib/subsidies-data.ts` | Select and return `version`, `ledger_mode`, `filing_locked`, raw nullable approved amount and fiscal-year ID. Do not convert null approved amount to zero for transition input. |
| `manage/_components/types.ts` | Add these fields to `SubsidyItem`; keep display values separate from nullable persisted amount. |
| `manage/client-page.tsx` | Replace local predicted status writes with authoritative RPC result/refresh. Store expected values from the selected item. |
| New `manage/_components/status-change-dialog.tsx` | Dry-run preview, reason/amount inputs, pending/error states and confirmation. |
| Desktop/mobile list components | Share the same handler and eligibility display; show forbidden targets disabled and consult explanation. |
| `lib/database.types.ts` | Regenerate with pinned Supabase CLI 2.120.0; include version and exact RPC signature. |
| `lib/audit-log-display.ts` | Render operation reason/class for `_rpc` metadata without showing duplicate human-readable “changes” for metadata itself. |

Dialog sequence:

1. Choose target and open preview; do not change the displayed item status.
2. Dry-run using captured expected values.
3. For allow/warn, show source/target, amount, preservation effects, legacy ledger warning and required inputs.
4. Changing inputs invalidates the previous preview; repeat dry-run before enabling confirmation.
5. Consult/forbidden remain blocked with explanation. A missing ordinary precondition can be corrected and previewed again.
6. Confirmation invokes execution with exactly the previewed expected values and inputs.
7. Conflict invalidates the dialog and refreshes data; user confirms anew.
8. Success refreshes items and relevant routes; do not fabricate a local version.

All real changes require confirmation, including allow-class. Reason confirmation is not proof against a malicious client; the RPC enforces policy without trusting it.

Revalidate `/subsidies`, `/subsidies/manage`, `/`, `/ledger`, `/budget` after a real mutation. No revalidation for dry-run/no-op.

Update Japanese documentation:

- `docs/manual/business-flows/flows.md`: transition classes, RPC, concurrency, legacy restrictions, no transaction deletion.
- `docs/manual/business-flows/by-screen.md`: manager desktop/mobile dialog and blocked changes.
- `docs/manual/business-flows/by-role.md`: managers versus applicants, fiscal-year policy.
- `docs/manual/project-status/features.md`: PR2 delivery versus PR5–PR7 pending work and flag false.
- `docs/manual/security/visibility-policy.md`: direct status updates denied, RPC authorization.

## Validation

### 14. Database tests

Add `supabase/tests/database/subsidy_status_rpc.test.sql` and a dedicated version/guard test file.

Required cases:

- Assert exact function signature, owner, SECURITY DEFINER, empty search path and EXECUTE ACL.
- Generate all 100 source/target pairs for valid legacy fixtures; assert baseline classes and no-op diagonal.
- Independently assert ordinary allow, backward/reopen warn, payment consult and invalid rejection forbidden.
- Each target precondition, missing reason, whitespace reason, zero amount, invalid amount and input null.
- Applicant own/other, ordinary member, 部長, 副部長, 会計 own/other, admin, Tier 7 with privileged role, password-pending, missing/deleted actor, anon and service-role privilege checks.
- Group filing and each selected Q3 fiscal-year case.
- Missing/deleted item uses the same error.
- Expected-status mismatch, expected-version mismatch, and stale same-target retry.
- Same-state current request has no timestamp/version/audit change.
- Every actual edit increments once; timestamp-only update does not.
- Applicant receipt/remarks update passes existing guard and increments.
- Version spoof rejected; complete-row payload with unchanged version handled correctly.
- Dry-run writes no item/audit/transaction rows.
- Linked same-state no-op succeeds; all distinct linked transitions blocked, flag false and true.
- Successful execution writes exactly one trigger and one RPC audit row with reason/actor/version.
- Forced audit failure rolls back mutation and version.
- Every transition leaves transaction rows byte-for-byte unchanged; especially U and payment consult.
- PR2c direct API status change denied for 会計/admin; API insert with nonpending status denied.
- Existing #84 trusted-writer rejection invariant retained.
- Existing generic metadata and applicant receipt edits remain usable.

Use a two-session executable concurrency test: both read the same version; first commits a change, second waits then receives conflict. Test metadata edit versus status execution as well. Do not claim sequential pgTAP calls prove concurrency.

### 15. Vitest and E2E

Extend existing `tests/actions/subsidies-update.test.ts`, `subsidy-silent-writes.test.ts` and receipt-path tests:

- Status action issues RPC only; no `.update({status: ...})`.
- Actor/input failures do not call RPC.
- Expected values and zero approved amount are preserved.
- Error-code/key mapping, malformed JSON and no-op results.
- Dry-run does not revalidate; execution does.
- Generic item updates cannot smuggle status.
- Updated item data includes authoritative version and raw nullable amount.

Add dialog tests:

- Allow and warn both require confirmation.
- Warn shows effects/reason; consult/forbidden cannot execute.
- Required amount and missing evidence are explained.
- Input changes invalidate preview.
- Double submit is prevented.
- Conflict refreshes and requires fresh confirmation.
- Desktop/mobile use the same workflow.

Add an E2E manager flow: 受付済 → 申請中, backward warning with reason, invalid 却下 blocked, stale preview conflict. Retain applicant edit and 未執行 transaction-preservation coverage.

Run:

```bash
npm run lint
npm run typecheck
npx vitest run
npm run build
npx supabase db reset --local
npx supabase db lint --local
npx supabase test db --local
npm run db:types
git diff --exit-code lib/database.types.ts
E2E_PORT=3100 npm run e2e
```

Use the repository’s documented local Supabase environment for build/E2E. Run existing audit, definer search-path, visibility, temporary-password, applicant-write, rejection-transition, wallet and PR4 suites unchanged.

This specification was produced by read-only source inspection; no migrations, tests or live production checks were executed.

### 16. Release plan

**Split required: schema → app → enforcement.** PR4’s additive pattern is necessary but two stages alone do not remove the old direct status path safely.

| DB / app state | Result |
|---|---|
| PR2a DB + old app | Compatible; old writes receive versions, RPC is available. Direct status bypass temporarily remains. |
| PR2a DB + PR2b app | New app uses RPC; old cached clients may still use old action deployments. |
| PR2c DB + PR2b app | Final enforced state. |
| PR2c DB + old app rollback | Status changes fail closed. Metadata writes continue. |
| Old DB + PR2b app | Unsupported: missing version/RPC. Prevent through staged release. |

For each stage: develop → staging verification, then main → production DB deployment and read-only verification. PR2c must not merge before PR2b is live and verified. Production rollback target after PR2c is PR2b or newer; use roll-forward for DB issues.

Feature flag remains exactly `'false'`; no stage enables it.

### 17. Production read-only checks

Before PR2a, record:

```sql
SELECT key, value FROM public.system_config
WHERE key = 'subsidy_linked_ledger_enabled';

SELECT ledger_mode, status, count(*)
FROM public.subsidy_items
WHERE deleted_at IS NULL
GROUP BY 1, 2 ORDER BY 1, 2;

SELECT fiscal_year_id,
  count(*) FILTER (WHERE approved_amount IS NULL) AS missing_approved,
  count(*) FILTER (
    WHERE status IN ('receipt_received','receipt_submitted','paid')
      AND (NULLIF(btrim(receipt_url), '') IS NULL
           OR COALESCE(actual_amount, 0) <= 0)
  ) AS incomplete_receipt_stage
FROM public.subsidy_items
WHERE deleted_at IS NULL
GROUP BY 1 ORDER BY 1;

SELECT count(*) FROM public.subsidy_item_links;
```

Also capture item/transaction counts and budget usage per FY/group with the existing authorized read path. These are baselines, not instructions to repair data.

After PR2a:

```sql
SELECT count(*) FILTER (WHERE version IS NULL OR version < 1) AS invalid_versions
FROM public.subsidy_items;

SELECT p.oid::regprocedure, p.prosecdef, p.proconfig, p.proacl
FROM pg_catalog.pg_proc p
JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public' AND p.proname = 'set_subsidy_status';

SELECT tgname, pg_catalog.pg_get_triggerdef(oid)
FROM pg_catalog.pg_trigger
WHERE tgrelid = 'public.subsidy_items'::regclass AND NOT tgisinternal
ORDER BY tgname;
```

Verify zero invalid versions, owner/ACL/search-path correctness, trigger order and flag false. Schema deployment itself must not change item statuses, amounts, transactions, links or budget results.

After PR2b, inspect deployed application version and action error logs without issuing production mutations. After PR2c, inspect guard definitions and privileges; verify RPC and generic edit compatibility in staging, not through a production test UPDATE.

Repeat flag/count/budget baseline reads after each stage, accounting separately for ordinary user activity. Production smoke tests are read-only; do not execute even a rolled-back UPDATE as a “read-only check.”

## Open questions

### Q1. Legacy transitions into/out of 受領済 and ledger-changing backward moves

The payment-preservation decision is approved, but the correction representation is not implemented. Legacy virtual income can disappear when status leaves the synthesis set; preserving transaction rows alone does not preserve that virtual income.

| Option | メリット | デメリット |
|---|---|---|
| **A — Block entry into D and exit from D as consult in PR2; defer correction representation. Recommended for safety.** | Prevents status-only payment claims and loss of apparent income while the procedure is incomplete. | Temporarily restricts existing legacy operation, including normal S → D; requires explicit user approval. |
| B — Permit S → D as allow, other entries as warn; D exits as warn with preserved fields and ledger-impact warning. | Keeps existing operation available and honors free status management immediately. | Virtual income may change without a real payment/refund record; requires explicit acceptance of this legacy accounting behavior. |
| C — Implement durable payment/correction state in PR2 before allowing D changes. | Can preserve received income and represent 修正中 correctly. | Expands schema, aggregation and UI scope beyond PR2; requires a separate detailed correction design. |

For other backward transitions that can change legacy virtual totals, choose whether warning is sufficient (B-style policy) or they must also remain consult until a correction workflow exists. Recommendation: approve warnings for nonpaid items, keep paid transitions blocked until C or PR7/PR8.

### Q2. Evidence preconditions for legacy receipt stages

| Option | メリット | デメリット |
|---|---|---|
| **A — Require receipt URL and positive actual amount for C/S; recommended.** | Provides a concrete minimum check without pretending legacy rows are confirmed transactions. | Historical incomplete items may need correction before moving forward. |
| B — Require receipt URL only. | Smaller workflow change; avoids requiring an amount solely for status progression. | Can mark a receipt submitted while ledger expense remains zero. |
| C — Preserve unrestricted legacy receipt progression, show warning only. | Maximum compatibility with existing data entry order. | Receipt confirmation/submission can be recorded without evidence or amount. |

No option backfills or clears historical data. Linked confirmed-purchase checks remain PR6.

### Q3. Past fiscal-year mutation policy

Existing subsidy manager authorization does not express a fiscal-year restriction (`manage/actions.ts:54–90`); the design requires an explicit RPC past-FY rule (`design:346–351`).

| Option | メリット | デメリット |
|---|---|---|
| **A — 会計 current FY only; admin may change past FY with reason. Recommended.** | Protects closed reports while retaining a correction route. | Restricts 会計 compared with current subsidy behavior. |
| B — 会計/admin both may change past FY with reason. | Preserves operational flexibility. | More users can alter historical virtual ledger totals. |
| C — No past-FY status changes in this RPC, including admin. | Strongest report stability. | Requires a separate correction mechanism even for simple mistakes. |

Unanswered behavior is A, but production release requires confirmation because it changes existing authority. Under A/B, every past-FY actual mutation requires reason regardless of class.

### Q4. Separate legacy amount edits after submission/payment

Generic manager edits currently allow amount updates separately from status (`manage/actions.ts:106–136`; `client-page.tsx:251–260`). PR2’s status safety alone does not close that accounting correction question.

| Option | メリット | デメリット |
|---|---|---|
| **A — Keep existing amount editing in PR2 and explicitly defer correction controls. Recommended for bounded PR2 scope.** | Avoids turning status RPC work into a generic item-edit rewrite; preserves current operation. | Submitted/paid legacy amounts can still change independently; status restrictions are not a complete accounting freeze. |
| B — Block legacy approved/actual amount changes while S/D; reopen or separate correction required. | Prevents direct alteration of submitted/paid figures. | Reopening D itself needs Q1’s agreed workflow; may make necessary corrections unavailable. |
| C — Add an audited amount-correction RPC with reasons and preview now. | Makes amount corrections reviewable and atomic. | Additional RPC/UI policy and tests exceed the defined PR2 status scope. |

No approval is implied. If B/C is selected, revise this specification with the exact correction contract before implementation.

## Risks

| Risk | Impact | Mitigation |
|---|---|---|
| Closing direct writes before app rollout | All status changes from the old app fail. | Three-stage rollout and compatible rollback floor. |
| Version trigger runs before applicant guards | Ordinary receipt/remarks edits fail. | Last BEFORE-trigger ordering and dedicated regression tests. |
| Stale previews or metadata edits | User confirms effects for outdated data. | Version every substantive item edit; recheck both expected values on execute. |
| Legacy virtual ledger effects mistaken for real transaction preservation | Income/expense reports change unexpectedly. | Q1 decision, explicit warnings and no claim that unchanged transactions guarantee unchanged totals. |
| Linked flag enabled prematurely | Items are created without complete lifecycle support. | Flag remains false; linked transitions fail closed even if enabled accidentally. |
| Future item-first transaction locking | Deadlock `40P01`. | PR6 transaction-first, ID-ordered locking and two-session tests. |
| Replacing existing guard bodies loses shipped protections | Applicant bypass, invalid rejection or link corruption. | Add narrow guard; retain #84, PR4 and wallet suites unchanged. |
| Audit metadata duplicated or audit failure ignored | Confusing history or untraceable changes. | Two intentional audit rows, explicit source display, mandatory transaction rollback on failure. |
| Q4 retains existing amount-edit flexibility | Status RPC does not fully freeze historical finances. | Document limitation; resolve in the selected correction workstream. |
| Historical rows fail new preconditions | Some transitions become unavailable. | Read-only inventory before release; no silent migration cleanup. |
