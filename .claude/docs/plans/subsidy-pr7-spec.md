# PR7 spec — 支援課 payment (grants)

Date: 2026-12-08. Issue: #90, Option A, design §12 item 7.  
Destination: `.claude/docs/plans/subsidy-pr7-spec.md`.  
Status: implementation contract. **User decision (2026-12-08): Q1 = A** — `void_subsidy_grant` is in scope.  
**User decision (2026-12-09): 7b badge = A** — items with partial installments (received > 0, not paid, never 受領済) keep the same 修正中 badge (`correction_in_progress` rule unchanged); help text and manuals explain both cases. No separate installment badge.

This document specifies three releases: **7a DB → 7b app → 7c Data API guards**. It records real subsidy income, supports installments and allocations across several items, and completes linked items only through an explicit grant operation. One 会計/admin may both register and confirm a payment.

**No automatically calculated expected grant is stored or displayed.** PR5 Q4 = C supersedes the proportional formula and subtraction-based 受領見込み in the original design. The feature flag remains `'false'` throughout PR7 and is enabled only after PR8 and its release checks.

This specification was prepared through read-only source inspection. No files were modified, database operations performed, or tests executed.

## Decisions for the user

**Decided (user, 2026-12-08): Q1 = A.** Assumptions §1.4 (one group per grant transaction; no zero-yen completion; a paid item must move back to 領収書提出済 before a new grant) were presented to the user without objection. The rest of the document supplies complete behavior for either choice.

### Q1. Correcting a grant that was confirmed by mistake

This concerns a **recording error**: for example, confirming a duplicate entry or entering the wrong amount. An actual repayment to the university is a separate operation and never uses this correction.

| Option | Behavior | Pros | Cons |
|---|---|---|---|
| **A. Admin may invalidate a mistaken confirmation, with a required reason and explicit acknowledgment — recommended** | Implement `void_subsidy_grant` as specified in §5.5. Preserve the transaction and links as rejected history, remove their contribution to received income, and reopen affected completed items. | Mistakes can be repaired without SQL intervention. The original record, reason, actor and financial effect remain auditable. Works when there is only one admin. | An admin can reduce recorded income. The dialog must distinguish a recording error from an actual repayment, and reopening may require items to be completed again. |
| B. No invalidation of confirmed grants in PR7 | Omit `void_subsidy_grant` and its UI. Confirmed grants remain immutable; corrections require an individually reviewed later change. Pending grants can still be cancelled. | Smallest correction surface. A confirmed income cannot disappear through an ordinary application operation. | A mistaken confirmation cannot be repaired in the app, and reports remain incorrect until a separate correction is approved and implemented. |

**Recommendation: A.** Mistyped amounts and duplicate confirmations need a bounded recovery procedure. Restrict it to admin, require a reason, preserve the original links, and never describe it as a refund.

**Implementation selection:** Sections mentioning `void_subsidy_grant` apply only to A. Under B, remove that RPC, its action/dialog/audit label and its dedicated tests; retain the rejection of every other attempt to undo a received grant. No schema or other API signature depends on Q1.

## 1. Authority, scope and assumptions

### 1.1 Binding inputs

1. Installments are allowed.
2. One 会計/admin confirmation is sufficient. Grant confirmation permits the creator and an item applicant to confirm; purchase self-approval rules remain unchanged.
3. The default grant wallet is 口座.
4. Existing past-year data is untouched by the migrations.
5. Moving backward from 受領済 preserves the recorded income and displays 修正中. A university repayment is separate.
6. PR5 Q4 = C: only actual amounts communicated by 支援課 are entered. No proportional grant, rounded expected amount, or calculated outstanding entitlement is produced.
7. Linked S → D (`receipt_submitted → paid`) requires a grant operation; a status-only call cannot complete the item.
8. Filing locks are irreversible. Grant operations never modify purchase allocations or filing snapshots.
9. Purchase correction refuses items with a confirmed grant. Linked items with active links cannot be soft-deleted.
10. `system_config.subsidy_linked_ledger_enabled` stays `'false'` through PR7.

Sources: `.claude/docs/plans/subsidy-ledger-design.md:33`, `.claude/docs/plans/subsidy-pr5-spec.md:12`, `.claude/docs/plans/subsidy-pr6-spec.md:15`.

### 1.2 Scope

PR7 delivers:

- Pending grant creation, received confirmation, pending cancellation, and explicit item completion.
- Multiple grant transactions per item.
- One grant transaction allocated across several items in the same accounting group.
- Short payments, over-payments and recording-error correction according to Q1.
- Backward moves from linked 受領済 without reversing money.
- Grant history, received totals, correction badges, audit display and manuals.
- N2: prevent return to 受付中 when **any historical link**, including a rejected grant link, exists.
- Closing remaining direct grant transaction writes after the application is deployed.

### 1.3 Non-goals

| Owner | Deferred work |
|---|---|
| PR8 | Legacy inventory, conversion previews, `convert_subsidy_to_linked`, operational flag-on readiness. |
| Separate operation | Actual repayments to the university, purchase returns, bank reconciliation and transfer handling. |
| Later feature | Recording an independently notified future entitlement, attaching an already-existing ordinary income as a grant, automatic bank import, batch cross-group registration. |
| Existing separate issues | General ledger status aggregation defects and cumulative wallet reporting defects unrelated to grant handling. |

PR7 does not rewrite legacy accounting, backfill grants, convert items, unlock filings, or manufacture transactions for old 受領済 items.

### 1.4 Assumptions decided here

These are routine implementation choices, not additional user questions.

- **One transaction belongs to one group.** Different applicants may share a grant transaction if all their items belong to the same group. Applicant identity is not the recipient account.
- A bank lump sum spanning groups is entered as separate group transactions. The dialog explains reconciliation against the bank total. PR7 does not promise an atomic cross-group batch. This preserves PR4 I4 rather than relaxing it.
- An item may receive several installments. No installment automatically completes it.
- A completed item cannot receive a new grant until it is moved back to 領収書提出済 through the status RPC.
- Grant drafts are immutable business records. Correct a pending amount, date, wallet or allocation by cancelling and registering a replacement. There is no `update_subsidy_grant`.
- A zero-yen transaction is never created. An item with positive confirmed grant history can be completed later without another payment through `complete_subsidy_grant_items`.
- An item with no positive received grant cannot become 受領済 in PR7. A decision that no grant will be paid remains a status/consult matter; it is not represented by fabricated zero income.
- Actual over-payment is recorded accurately, with acknowledgment and reason; it is not capped to 算定額 or purchase total.
- Grant evidence is optional. Existing receipt ownership, validation, serving and retention rules apply when evidence is attached.
- No new `receipt_date` or `actual_amount` writes are made on linked subsidy items. Transaction dates and allocations are authoritative.

## 2. Current implementation and required deltas

| Finding | Evidence and implication |
|---|---|
| Grant links already exist, with positive integer allocations and no purchase-only metadata. | `supabase/migrations/20261208100000_subsidy_pr4_link_foundation.sql:44`, `:61`. Reuse the table; do not add a second allocation model. |
| Grant allocations must exactly equal the positive income transaction amount; linked items must share its group. | Same migration, `:538`, `:605`, `:613`. Keep deferred invariants. |
| The PR4 transaction guard freezes core fields even for trusted RPCs when an item is filing-locked. | Same migration, `:476`, `:505`. Pending grant editing/deletion cannot simply bypass this guard. Cancellation changes approval metadata only. |
| Grant approval changes are already prohibited through the Data API. | Same migration, `:499`. 7c closes remaining fields and applies a closed allowlist. |
| PR6 O1 blocks every lifecycle change when a live non-rejected grant exists; O4 blocks entry/exit from paid. | `supabase/migrations/20261208160000_subsidy_pr6_lifecycle.sql:348`, `:363`. Replace these overlays with the precise rules in §6. |
| O6 checks only purchase links. | Same migration, `:371`. Fix it to count historical links of both roles, including rejected/deleted transaction history. |
| PR6c already protects group/applicant/FY/requested amount for any linked item with links, but an applicant definer RPC can bypass an API-only guard. | `supabase/migrations/20261208170000_subsidy_pr6_linked_item_guards.sql:90`, `:105`. N2 must be fixed in the lifecycle classifier rather than relying on the API guard. |
| Filing freeze compares complete item JSON with an exclusion list. | `supabase/migrations/20261208160000_subsidy_pr6_lifecycle.sql:114`. A grant revision column must be explicitly permitted as database-managed metadata. |
| Purchase correction currently refuses every live non-rejected grant. | Same migration, `:1189`. Retain this conservative rule; confirmed grants remain a mandatory blocker. |
| Budget income already counts grant transactions only at `received`, using `EXISTS`. | `supabase/migrations/20261208110000_subsidy_pr4_budget_usage_dual_mode.sql:51`, `:78`. No accounting formula change is needed. |
| Linked items produce no virtual ledger rows; grant filtering already exists in TS aggregation. | `lib/ledger-subsidy.ts:130`; `lib/ledger.ts:147`. Add regression coverage and display data without adding rows. |
| Status UI restrictions currently stop all grant-linked changes, and decoders use closed warning enums. | `lib/subsidy-status.ts:10`, `:61`, `:102`. Update both DB classification and client hints together. |
| Manager detail currently exposes purchase details and only a grant-link count. | `lib/subsidy-filing-data.ts:65`. Add actual grant history and aggregate evidence; a link count is not a received amount. |
| Audit display recognizes purchase RPCs through `_rpc` metadata. | `lib/audit-log-display.ts:136`. Extend that convention for grant operations. |
| Receipt cleanup includes transactions, deleted evidence and immutable filing paths. | `lib/receipt-storage.ts:9`, `:24`. Preserve references on cancelled/voided grant rows. |

The latest `set_subsidy_status` body is the PR6c definition at `supabase/migrations/20261208170000_subsidy_pr6_linked_item_guards.sql:195`, not the earlier PR6a body. Start from the latest definition so its effective partial-purchase acknowledgment audit fix is retained.

## 3. Data model and versioning — 7a

### 3.1 Migrations

Proposed filenames, moved forward if necessary to preserve migration ordering:

| Stage | Migration | Contents |
|---|---|---|
| 7a | `20261208180000_subsidy_pr7_grants.sql` | Grant revision, private request storage/helpers, grant RPCs, linked classifier/status extension, N2, narrowly scoped freeze-guard adjustment. |
| 7c | `20261208190000_subsidy_pr7_grant_write_guards.sql` | Remaining direct grant-write closure. |

Use explicit `BEGIN`/`COMMIT`. Never edit released migrations. Neither migration changes the feature flag or existing business rows.

### 3.2 Transaction and link representation

A new grant is:

```text
transactions:
  id                    = client UUID
  transaction_kind      = income
  amount                 = positive integer yen
  date                   = actual payment date entered by manager
  fiscal_year_id         = FY containing date, resolved in DB
  accounting_group_id    = common group of every allocated item
  financial_account_id   = explicitly selected active wallet
  approval_status        = pending
  created_by             = auth.uid()
  approved_by / approved_at / rejected_reason = NULL
  subsidy_item_id / transfer_id / deleted_at  = NULL

subsidy_item_links:
  transaction_id         = above transaction
  subsidy_item_id         = each selected item
  role                   = grant
  allocated_amount       = actual amount assigned to that item
  actual_quantity / actual_unit_price / purchase_note = NULL
  created_by             = auth.uid()
```

Description is entered by the manager, defaulting to 「支援課入金」. `remarks` and optional `receipt_url` are transaction metadata, never expected-entitlement fields.

Keep all PR4 constraints:

- Allocation values are integer yen, `1..2147483647`.
- Sum allocations in `bigint`; require equality to transaction amount and amount within the existing transaction limit.
- No duplicate item IDs or mixed purchase/grant roles.
- No transfer, legacy subsidy FK, legacy-mode item or deleted item.
- All linked items share the transaction’s nonnull group.
- Quantity/unit-price/purchase-note fields are forbidden in grant inputs.
- Links remain attached after cancellation or invalidation.

No cap is imposed against `requested_amount`, `approved_amount` or confirmed purchases. Those are comparisons for review, not permission to misstate money actually received.

### 3.3 Grant revisions

Add:

```sql
ALTER TABLE public.subsidy_items
  ADD COLUMN grant_revision integer NOT NULL DEFAULT 0
  CONSTRAINT subsidy_items_grant_revision_check CHECK (grant_revision >= 0);
```

Purpose: every grant change visible to an item invalidates previously fetched item versions, including a pending grant and an installment that leaves item status unchanged.

Rules:

- Insert requires `grant_revision = 0`.
- API roles and `service_role` cannot directly change it.
- Only owner-executed trusted RPC code increments it.
- Existing item version trigger produces the version; clients never supply a replacement version.
- Add `grant_revision` to the filing-freeze metadata exclusion list, preserving every other comparison.
- In a grant mutation, update each affected item **once**, combining `grant_revision + 1` and any status change. This yields one item version bump.
- No separate completion column is added. Completion is the current `paid` status plus audited explicit completion; correction state is derived.

For status-only completion using existing income, increment `grant_revision` and update status in the same statement. Ordinary backward status changes use the existing status version bump without changing grant revision.

No transaction grant-revision column is necessary: PR7 does not perform allocation-only updates. Approval changes already bump the transaction version.

### 3.4 Private create-idempotency records

Create `private.subsidy_grant_requests` using the PR5 request-table pattern:

```text
transaction_id uuid PRIMARY KEY
actor_id uuid NOT NULL
request_payload jsonb NOT NULL
result_payload jsonb NOT NULL
created_at timestamptz NOT NULL DEFAULT now()
```

Owner `postgres`; no privileges for PUBLIC, anon, authenticated or service_role. No client read API.

Store normalized business input, excluding expected versions, after successful creation in the same transaction. Normalize optional nulls, trim strings and sort allocations by item UUID.

A replay must match actor and business payload, pass current authorization/visibility checks, and return the saved original result with `replayed:true`. It does not recreate a cancelled/voided grant. On replay, transaction/item states and versions are historical creation-result values, not current values. The application must branch on `replayed` before using these fields, discard them as mutation expectations, and fetch authoritative current transaction/item state. Confirmation, cancellation, void and completion controls remain disabled until that refresh succeeds.

Reserve the UUID/resolve competing creates before item locks, following the PR5 create pattern. A UUID already used by another transaction or different payload gives `55000 subsidy_grant_idempotency_conflict`. A failed create leaves no reservation, transaction, link, revision or audit.

### 3.5 Aggregate definitions

For each item:

| Field | Definition |
|---|---|
| `received_total` | Sum grant allocations where transaction is live, positive income and `approval_status = 'received'`. |
| `pending_grant_total` | Sum grant allocations where transaction is live and `approval_status = 'pending'`. |
| `confirmed_grant_count` | Count matching received grant transactions, not merely links. |
| `pending_grant_count` | Count matching pending grant transactions. |
| `historical_grant_link_count` | All historical grant links, regardless of transaction rejection/deletion. Distinct from the existing `set_subsidy_status.linked.grant_link_count`, which keeps its PR6 meaning (live, non-rejected grant links). |
| `correction_in_progress` | `received_total > 0 AND status <> 'paid'`. |
| `club_burden` | Confirmed purchase allocation total minus received total. Do not clamp negative results. |
| `expected_grant` | **Absent.** Do not calculate or serialize it. |

Amounts use `bigint` in SQL aggregation. Application decoders require safe integer values and reject malformed results.

`pending_grant_total` is entered actual payment awaiting internal confirmation. Label it 「入金確認待ち」, never 「受領見込み」.

## 4. Common RPC contract

### 4.1 Exact public signatures

All return `jsonb`. No overloaded alternatives are introduced.

```sql
public.create_subsidy_grant(
  p_transaction_id uuid,
  p_grant jsonb,
  p_allocations jsonb,
  p_expected_items jsonb
)

public.confirm_subsidy_grant(
  p_transaction_id uuid,
  p_expected_tx_version integer,
  p_item_completions jsonb,
  p_expected_items jsonb,
  p_reason text DEFAULT NULL,
  p_overpayment_confirmed boolean DEFAULT false,
  p_dry_run boolean DEFAULT false
)

public.cancel_subsidy_grant(
  p_transaction_id uuid,
  p_expected_tx_version integer,
  p_expected_items jsonb,
  p_reason text,
  p_dry_run boolean DEFAULT false
)

public.complete_subsidy_grant_items(
  p_expected_items jsonb,
  p_reason text DEFAULT NULL,
  p_dry_run boolean DEFAULT false
)
```

Q1 A only:

```sql
public.void_subsidy_grant(
  p_transaction_id uuid,
  p_expected_tx_version integer,
  p_expected_items jsonb,
  p_reason text,
  p_recording_error_confirmed boolean,
  p_dry_run boolean DEFAULT false
)
```

### 4.2 Ownership, permissions and input grammar

Every public mutation RPC:

- Owner `postgres`, `SECURITY DEFINER`, `SET search_path = ''`.
- Schema-qualified references.
- Revoke EXECUTE from PUBLIC, anon and service_role; grant to authenticated only.
- Actor from `auth.uid()`, never from input.
- Require an active, nondeleted authenticated profile.
- Deny password-change-pending and Tier 7 users even if they also hold a privileged role.
- Require 会計/admin; `void_subsidy_grant` requires admin.
- Recheck item and transaction visibility equivalent to current restrictive RLS.
- Require `can_file_into_group` for every affected group.
- Missing, deleted or unreadable targets share not-found behavior.
- 会計 may act only when every touched item FY and transaction FY is current. Admin may maintain past-FY records with a reason; no migration changes historical records.
- Create with any noncurrent touched FY requires admin and `p_grant.reason`.
- Null required scalars, unknown JSON keys, duplicate IDs, empty required arrays and malformed types fail before writes.

Input shapes:

```json
{
  "p_grant": {
    "date": "2026-12-08",
    "amount": 12000,
    "accounting_group_id": "uuid",
    "financial_account_id": "uuid",
    "description": "支援課入金",
    "receipt_url": null,
    "remarks": null,
    "reason": null
  },
  "p_allocations": [
    {"subsidy_item_id": "uuid", "allocated_amount": 12000}
  ],
  "p_expected_items": [
    {"id": "uuid", "status": "receipt_submitted", "version": 7}
  ],
  "p_item_completions": [
    {"subsidy_item_id": "uuid", "complete": false}
  ]
}
```

Details:

- `p_grant`: date, amount, group, wallet and description required. Optional receipt/remarks/reason default null.
- Description: trimmed nonblank, maximum 1000 characters.
- Remarks/reason: maximum 1000 characters; required reasons must be trimmed nonblank.
- Date: strict ISO calendar date; exactly one fiscal-year range must contain it.
- Wallet: nonnull active account; the DB never silently chooses a wallet.
- Allocations: nonempty, strict objects, positive integer amounts.
- Expected items: exact unique set required by the operation, with positive integer versions and DB status enum values. No missing or extra IDs.
- Confirm completions: exact set of target grant items, with an explicit JSON boolean for each. No implicit “all complete”.
- Complete-existing RPC: nonempty expected item set; all listed items are explicitly selected for completion.
- Receipt: optional valid object path owned by the actor when creating; preserve existing storage-object existence/cleanup-claim checks and receipt authorization. Do not accept arbitrary remote URLs.

Reuse applicable PR5 parsing/visibility helpers only where semantics match. Grant parsing must not inherit purchase-only receipt requirements or purchase statuses.

### 4.3 Locking and revalidation

The global order remains **transactions by UUID → items by UUID**.

Single-transaction grant operations:

1. Validate authentication and input.
2. Lock target transaction `FOR UPDATE`. Create inserts/reserves its UUID before item locks.
3. Discover its current allocated items.
4. Lock the exact item union `FOR UPDATE ORDER BY id`.
5. In separate statements after any wait, re-read links, current item versions/statuses and grant aggregates.
6. Verify discovered target links are unchanged; compare exact expected versions/statuses.
7. Mutate, bump each affected item once, audit, return.

Do not acquire sibling transaction locks after item locks. Other grant writers serialize through the same item version/revision; sibling aggregates are read after item locking.

`complete_subsidy_grant_items` and linked status changes:

1. Discover all transactions linked to selected items, including purchase and grant history.
2. Lock discovered transactions in UUID order using the lifecycle pattern.
3. Lock selected items in UUID order.
4. Re-read the transaction-ID/link set and expected item states.
5. If discovery changed, fail `55000`; do not extend the transaction lock set while holding items.

No grant RPC calls the public status RPC while holding item locks. Extract a private status-writing helper for grant completion/reopening, callable only internally after the required locks/checks. It updates status and revision in one item update and supplies the audit metadata described below.

Catch engine `deadlock_detected` and `serialization_failure` at an outer mutation subtransaction boundary; roll back all mutation work and raise `55000 subsidy_grant_conflict`. Normal concurrency paths must not rely on this fallback. Never intentionally raise class 40.

### 4.4 Result shape

All grant RPCs use:

```json
{
  "schema_version": 1,
  "operation": "confirm_subsidy_grant",
  "transaction_id": "uuid",
  "transaction_version": 2,
  "approval_status": "received",
  "dry_run": false,
  "applied": true,
  "noop": false,
  "replayed": false,
  "operation_id": "uuid",
  "items": [
    {
      "id": "uuid",
      "status": "receipt_submitted",
      "version": 8,
      "received_total": 12000,
      "pending_grant_total": 0,
      "correction_in_progress": true
    }
  ],
  "warnings": [],
  "blockers": [],
  "can_execute": true,
  "reason_required": false,
  "old_receipt_url": null,
  "new_receipt_url": null
}
```

Rules:

- Complete-existing uses null transaction ID/version/status.
- Dry-run returns projected item/transaction states, `applied:false`, `operation_id:null`; no writes, audit, idempotency reservation or storage cleanup.
- Authentication, visibility, malformed inputs and version conflicts raise errors even in dry-run.
- State/business blockers in dry-run return `can_execute:false` with the stable error keys in `blockers`.
- Executing a blocked mutation raises the corresponding SQL error.
- A dry-run is never authorization to skip real-call checks.
- Creation has no DB dry-run; its UI shows a local allocation preview and execution validates atomically.
- Create replay returns the saved result except `replayed:true`; original operation ID is preserved. Its states and versions are historical creation-result values, never mutation expectations (§3.4).
- Other successful operations do not use replay. A stale repeated request conflicts. Complete-existing with fresh expectations on an already-paid item is an invalid source state, not a false success.
- Versions for applied results come from DB `RETURNING`.

Warning enum:

```text
grant_short_final_payment
grant_over_approved_amount
grant_over_purchase_total
grant_payment_preserved
grant_confirmation_invalidated
grant_items_reopened
grant_zero_additional_payment
grant_past_year_change
```

Blocker entries are `{code:string, field:string|null, subsidy_item_id:uuid|null}`. Fields are limited to `reason`, `item_completions`, `overpayment_confirmed`, `recording_error_confirmed`, or null.

### 4.5 Transactional audit

Keep trusted row audits for transaction/link/item mutations. Add semantic `db_rpc` audit:

- One transaction-level event for create/confirm/cancel/void, using table `transactions` and its ID.
- One item-level event per actual grant-driven status change, using table `subsidy_items`.
- Complete-existing emits item-level events only.
- All semantic rows in one operation share the generated `operation_id`.
- `_rpc.name` identifies the public operation; item events also identify the grant-driven transition.
- Include actor, reason, self-involvement, transaction before/after version and approval state, unchanged amount/date/wallet, allocations, expected/current item states, completion flags, received totals before/after, and warning/acknowledgment values.
- `self_involved` means actor created the grant or is applicant of any affected item. It is informational, never a grant self-confirmation blocker.
- Include filing IDs used to establish submitted state; do not copy all filing snapshots into audit metadata.
- Do not emit extra `set_subsidy_status` semantic events for grant-driven changes.
- Any audit failure rolls back all business changes and request records.
- Never use app-side best-effort audit as the operation’s acceptance record.

## 5. Grant operations

### 5.1 `create_subsidy_grant`

Preconditions:

- Feature flag true for a **new** create. A previously successful idempotent replay remains available with flag false after reauthorization.
- Every item: nondeleted, `linked`, current status exactly `receipt_submitted`, `filing_locked = true`, with at least one filing record.
- All items have the supplied group.
- Every expected item matches.
- Payment date/FY and wallet are valid.
- Allocations exactly equal amount.

Existing received installments are allowed. Existing pending grants are also allowed: installments may be recorded independently. The UI shows them clearly; completion rules prevent leaving a pending sibling behind.

Mutation:

1. Insert pending income.
2. Insert grant links.
3. Increment each allocated item’s `grant_revision` once.
4. Write audit and idempotency record.
5. Return pending transaction and item states.

No item becomes paid. Budget income and wallet balance remain unchanged.

Create does not compare payment amount to a computed entitlement. UI may show raw 算定額 and recorded totals for review, but may not prefill allocations from a formula.

### 5.2 `confirm_subsidy_grant`

Preconditions:

- Target is a live positive income with grant links only, no transfer or legacy FK, approval exactly `pending`.
- Transaction and exact expected allocated-item states match.
- Every allocated item remains `receipt_submitted`, filing-locked, with a filing record.
- Feature flag need not be true: maintenance must remain available after flag rollback.
- The creator may confirm. No second user is required.

For each item calculate projected received total including this transaction.

Completion semantics:

- `complete:false`: keep `receipt_submitted`.
- `complete:true`: move to `paid`.
- A selected completion requires no **other** live pending grant for that item.
- Final total below `approved_amount`: require reason and warning `grant_short_final_payment`.
- Final total equal to `approved_amount`: no amount-difference reason required.
- Final total above `approved_amount`: require reason and explicit `p_overpayment_confirmed = true`.
- Any projected received total above confirmed purchase total also requires the same overpayment acknowledgment and reason, even for a nonfinal installment.
- An overpayment comparison against 算定額 applies to every installment, not just final completion.
- Missing `approved_amount`, malformed purchase evidence, or invalid received history is a consult blocker; do not silently treat unknown values as zero.
- Passing `p_overpayment_confirmed = true` when no overpayment warning exists is invalid input, preventing stale acknowledgment reuse.
- No amount is clamped.

Mutation:

```text
transaction:
  pending → received
  approved_by = actor
  approved_at = now()
  rejected_reason = NULL

each allocated item:
  grant_revision += 1
  status = paid only where explicitly complete=true
```

One transaction version bump and one version bump per allocated item. All statuses, revisions and audits commit atomically.

The UI offers 「分割入金として確認」 and explicit per-item 「この品目の入金を完了する」 checkboxes. All completion boxes default unchecked.

### 5.3 `cancel_subsidy_grant`

Used for an unconfirmed duplicate, wrong date, amount, wallet or allocation.

Preconditions:

- Target is a live pending grant and versions match.
- Exact allocated-item set supplied.
- Reason required.
- Items may have moved backward since creation; cancellation remains available regardless of status, filing lock or flag.
- Existing paid items or malformed historical fixtures do not authorize money/content edits; cancellation only removes this pending record from active consideration.

Mutation:

```text
approval_status = rejected
rejected_reason = reason
approved_by = NULL
approved_at = NULL
```

Keep amount, date, group, wallet, receipt, description, links and `deleted_at` unchanged. Increment each allocated item’s grant revision once; statuses remain unchanged.

This is compatible with PR4 filing freeze: it changes approval metadata, not frozen core columns. Grant-specific T7 does not restrict this trusted approval change.

No receipt cleanup is attempted. The rejected transaction remains evidence and remains excluded from grant income.

The edit recovery flow is explicit:

1. Cancel the pending grant.
2. Refresh item versions.
3. Create a replacement using a **new UUID**, optionally copying fields into the form.
4. Confirm the replacement.

These are separate user operations, not a falsely atomic edit. Cancellation success must be shown even if replacement registration fails. Cancelled IDs are never reused.

### 5.4 `complete_subsidy_grant_items`

Necessary when the last recorded installment was initially marked nonfinal, or when a paid item was moved back and must be completed again without recording duplicate money.

Preconditions per selected item:

- Nondeleted linked item, status `receipt_submitted`, filing-locked, with a filing record.
- Positive received total and at least one valid received grant.
- No live pending grant.
- Expected version/status match.
- All selected items satisfy permissions/FY policy.
- A reason is always required: this is a separate completion without a new payment.
- If the existing total is above 算定額 or purchase total, completion remains possible because the received money was already acknowledged at confirmation. Return those warnings and require the reason; do not introduce an implicit monetary reversal.

Complete-existing uses the same approved-amount, purchase-evidence and received-history validation as §5.2. A missing approved amount or invalid contributing history is a consult blocker; one valid received grant does not make other invalid history acceptable. If `received_total` is below `approved_amount`, return `grant_short_final_payment`. The mandatory completion reason satisfies the short-final-payment reason requirement. Existing overpayment warnings remain required; no new overpayment acknowledgment parameter is introduced.

Mutation: increment grant revision and set status paid once per selected item. No transaction, link, wallet balance, income total or filing changes.

Returns `grant_zero_additional_payment`. The dialog explicitly says:

> 記録済みの入金で受領を完了します。新しい入金は登録しません。

This is the only zero-additional-money completion path. Zero-total completion is rejected.

### 5.5 `void_subsidy_grant` — Q1 A only

This invalidates a **mistaken record**, never an actual university repayment.

Preconditions:

- Admin only; self-involvement allowed and audited.
- Live positive income with grant links only, status exactly `received`.
- Expected transaction version and all allocated-item states match.
- Required reason and `p_recording_error_confirmed = true`.
- Flag irrelevant.
- Filing locks remain active.
- Reject missing/deleted items or invalid grant shape rather than partially processing.

Mutation:

1. Set grant approval to `rejected` and `rejected_reason` to the reason.
2. Clear transaction `approved_by`/`approved_at`; original confirmation remains in trusted and semantic audit.
3. Preserve amount, date, wallet, group, receipt, links and `deleted_at`.
4. For every allocated item:
   - Increment grant revision once.
   - If currently `paid`, set `receipt_submitted`.
   - Otherwise retain status.
5. Write before/after received totals and reopened item IDs to audit.

Reopen every affected paid item conservatively, even if other received grants remain. An old completion cannot be assumed valid after its received total changes. Complete it again explicitly after review.

Return `grant_confirmation_invalidated` and, where applicable, `grant_items_reopened`. Remaining positive received totals with non-paid status display 修正中. If no received total remains, show the invalidation history without a 修正中 badge based solely on rejected history.

A replacement uses a new transaction UUID. No automatic replacement or re-confirmation occurs.

Dialog acknowledgment:

> これは実際の返金ではなく、入金記録の誤りの訂正です。出納帳・予算・財布の受領額からこの記録が除かれます。

If Q1 B is selected, no public RPC may perform `received → rejected`, `received → pending`, delete or unlink received grant history.

## 6. Lifecycle, guards and accounting integration

### 6.1 `set_subsidy_status`

Keep its eight-argument signature and schema-version-1 result contract. Preserve legacy branch behavior, warning keys and accounting byte-for-byte where practical; use normalized function-body assertions for untouched legacy helpers.

Replace blanket grant overlays in the linked classifier with:

| Condition / target | Result |
|---|---|
| Same status, matching expected state | Existing no-op semantics. |
| Entry into `rejected` from anything except `accounting_received` | Existing forbidden rule, unchanged. |
| Any target `paid` through status-only RPC | Consult: `subsidy_grant_rpc_required`. |
| Received grant exists and target `unexecuted` | Consult: `subsidy_grant_prevents_unexecuted`. |
| Live pending grant exists and actual status change is requested | Consult: `subsidy_pending_grant_requires_cancel`. Cancel/confirm pending grants first. |
| `paid → receipt_submitted` with valid positive received history | Warn, reason required; preserve grants/lock. |
| `paid → receipt_received` or `approved` with valid positive received history | Warn, reason required; preserve grants/lock and receipt prerequisites. |
| `paid → pre-approval statuses` | Consult because filed content cannot return to those states. |
| `paid → unexecuted` | Consult because received income exists. |
| `paid` with no valid received history | Consult: inconsistent linked state; do not fabricate or infer a payment. |
| Non-paid item with received grants → `approved`, `receipt_received`, `receipt_submitted` | Existing PR6 rules and receipt evidence, warn for backward/reopen; preserve income. |
| Any filing-locked item → pre-approval state | Existing consult rule. |
| Target `pending` with any historical purchase or grant link | Consult, including rejected/deleted transaction history. |
| Rejected grant history only | No blanket O1 block; apply ordinary filing/lifecycle rules and all-link O6. |

For backward movement with received money add the **existing**, 7a-compatible warning key `transactions_preserved`; 7b translates the detailed received evidence into 「入金記録は保持されます」. Do not introduce an unknown status-warning enum during 7a that breaks the deployed PR6 decoder.

Add optional fields inside `linked`:

```text
received_total
confirmed_grant_count
pending_grant_count
pending_grant_total
correction_in_progress
```

The deployed Zod decoder can ignore additional object fields. Existing required fields and their meanings remain unchanged: `linked.grant_link_count` stays the live, non-rejected count. `historical_grant_link_count` is added as an optional field; N2 and every history-based edit restriction use only `historical_grant_link_count`. Blockers use `field:null` for new grant-specific status restrictions, preserving the old closed field enum.

Status actions never mutate a transaction or grant link.

### 6.2 N2 fix

Choose **all-link O6**, not only an applicant-RPC patch:

```text
target pending AND
(purchase_link_count + historical_grant_link_count > 0)
→ consult
```

The grant history count must query links without filtering `approval_status` or `deleted_at`. Current PR6 `grant_link_count` used for O1 is a live count; do not silently reuse it for N2.

Reason: preventing the unsafe lifecycle state protects every later definer path, not just today’s `update_own_subsidy_item`. It also aligns with the PR6c group/amount/applicant/FY guard’s historical-link definition.

No change is needed to applicant RPC semantics to implement N2. Tests must nevertheless call `update_own_subsidy_item` in the regression scenario and prove no unsafe reachable path exists.

Update client hints to distinguish:

- Any historical links.
- Pending grants.
- Confirmed grants.

A rejected grant link is not a confirmed or pending grant.

### 6.3 Purchase and filing interactions

- Do not modify purchase RPC permissions, self-approval, evidence definitions or installment-independent reimbursement.
- `correct_linked_purchase_allocation` continues to refuse confirmed grants and live pending grants. With a pending grant, cancel it first; filing lock and receipt-stage restrictions still apply.
- Rejecting/voiding a grant never unlocks filing or makes a submitted purchase mutable.
- PR5 purchase freeze applies when filing-locked, paid or a received grant exists.
- Reimbursement `approved → refunded` remains possible through `decide_linked_purchase` after grant confirmation, subject to existing authorization and versions.
- Grant confirmation cannot accidentally call purchase receipt-confirmation helpers that reject filing-locked items.
- Filing snapshots remain purchase submission evidence. Grant operations do not append or rewrite them.
- Returning an item to 領収書提出済 through the existing filing path retains existing snapshot semantics. Complete-existing itself creates no filing.

### 6.4 Freeze and soft-delete

Preserve PR4 T6 core freeze, including trusted callers. PR7 needs no bypass: grant creation is an insert; confirmation/cancellation/invalidation change approval metadata only.

Add a 7a invariant guard that rejects substantive changes to the core/financial fields or links of an already-received grant for trusted application paths as well, except the explicitly allowed Q1 A approval invalidation. It must not rely on a client-controlled GUC or request flag. Implement this through the existing owner-only RPC boundary and existing freeze invariants; do not add a spoofable “grant correction enabled” switch.

API-specific closure remains 7c.

PR6c active-link soft-delete protection already covers pending/received grants. Rejected grant history remains history; it is still covered by all-link content protection and O6. Filed items remain undeletable even after every grant is rejected.

### 6.5 Budget, ledger and wallets

`get_budget_usage` already uses per-transaction `EXISTS` and requires `received` for grant income. Preserve its body and verify:

- Pending create: zero grant income.
- Confirmation: transaction amount counted once, even with several item allocations.
- Cancellation: no income.
- Q1 A invalidation: income removed once.
- Backward item status movement: income unchanged.
- Completion without money: income unchanged.

`lib/ledger-subsidy.ts` continues to emit no virtual rows for linked items. Real grant rows remain visible when pending/rejected so users can inspect history, but existing aggregation filters exclude them from counted grant income and wallet summaries.

Grant badges must never create an additional ledger row. Mixed-applicant allocations remain one group transaction.

Do not change ordinary expense accounting or the separate known ledger aggregation defects.

### 6.6 Receipt retention

- Grant evidence uses the existing receipt serving authorization; link visibility alone cannot expose a hidden transaction’s evidence.
- Cancelled/voided transactions are retained with their original receipt path.
- Do not call `removeReplacedReceipt` or `removeUnreferencedReceipt` for cancellation or invalidation.
- Failed create cleanup may run only after an unambiguous failed operation and existing reference/claim checks. Network uncertainty is not proof that creation failed; resolve via same-UUID replay first.
- Existing `claim_receipt_cleanup`, filing-path references and service-role filing SELECT remain unchanged.
- Test cleanup races against grant creation with attached evidence. A referenced committed grant path must never be deleted.

## 7. Errors

SQL `MESSAGE` is the stable key; Japanese text belongs in shared application mappings. Reuse existing keys where listed.

| SQLSTATE | Key | Meaning / Japanese UI |
|---|---|---|
| `42501` | `subsidy_auth_required` | ログインし直してください |
| `42501` | `subsidy_password_change_required` | パスワードを変更してから操作してください |
| `42501` | `subsidy_grant_permission_denied` | この入金を操作する権限がありません |
| `42501` | `subsidy_group_filing_denied` | この会計グループでは操作できません |
| `42501` | `subsidy_past_year_denied` | 過去年度の変更には管理者権限が必要です |
| `42501` | `subsidy_linked_feature_disabled` | 支援課入金の新規登録は現在利用できません |
| `P0002` | `subsidy_grant_not_found` | 対象の入金が見つかりません |
| `P0002` | `subsidy_item_not_found` | 対象の申請が見つかりません |
| `55000` | `subsidy_grant_conflict` | 入金または申請が更新されています。再読み込みして確認し直してください |
| `55000` | `subsidy_grant_idempotency_conflict` | 同じ登録番号で異なる内容が送信されました |
| `22023` | `subsidy_invalid_input` | 入力データが不正です |
| `22023` | `subsidy_reason_required` | 理由を入力してください |
| `22023` | `subsidy_grant_allocation_mismatch` | 入金額と品目ごとの内訳合計を一致させてください |
| `22023` | `subsidy_grant_state_invalid` | 現在の入金状態では操作できません |
| `22023` | `subsidy_grant_wallet_required` | 入金先の財布を選択してください |
| `22023` | `subsidy_grant_wallet_invalid` | 有効な財布を選択してください |
| `22023` | `subsidy_grant_date_invalid` | 入金日と年度を確認してください |
| `42501` | `subsidy_grant_item_not_submitted` | 品目を領収書提出済にしてから入金を処理してください |
| `42501` | `subsidy_grant_filing_required` | 提出記録を確認してください |
| `42501` | `subsidy_grant_pending_completion_blocked` | この品目には未確認の入金があります |
| `42501` | `subsidy_grant_received_required` | 確認済みの入金がある品目だけ受領を完了できます |
| `22023` | `subsidy_grant_overpayment_confirmation_required` | 算定額または購入額を上回る入金であることを確認してください |
| `22023` | `subsidy_grant_recording_error_confirmation_required` | 実際の返金ではなく記録の訂正であることを確認してください |
| `42501` | `subsidy_grant_rpc_required` | 受領の完了は支援課入金の操作から行ってください |
| `42501` | `subsidy_grant_prevents_unexecuted` | 確認済みの入金があるため未執行にはできません |
| `42501` | `subsidy_pending_grant_requires_cancel` | 未確認の入金を確認または取消してから状況を変更してください |
| `42501` | `subsidy_grant_rpc_required_for_write` | 支援課入金の専用操作から変更してください |
| `42501` | `subsidy_transition_consult_required` | この変更には会計処理の確認が必要です |

Use existing `subsidy_receipt_path_denied` and receipt-claim errors for evidence validation.

Deferred invariant violations remain `23514`; RPCs proactively validate expected business errors. Unexpected invariant failures are logged as defects and shown as generic failure, not translated into success.

## 8. Application — 7b

### 8.1 Files and responsibilities

| File / area | Changes |
|---|---|
| New `lib/subsidy-grant.ts` | Strict input/result schemas, warning/error mappings, grant arithmetic and completion-review helpers. |
| New `lib/subsidy-grant-data.ts` | Paginated/chunked RLS reads, manager candidates, per-item grant history and aggregates. |
| New `app/(authenticated)/subsidies/grant-actions.ts` | Caller-authenticated server actions for every selected RPC; no service-role mutations. |
| `app/(authenticated)/subsidies/manage/page.tsx` | Load grant candidates/history, versions and server-side fail-closed flag. |
| `manage/client-page.tsx` and desktop/mobile components | Grant entry, detail actions, received totals, installment/completion/correction states. |
| New `components/subsidy/grant-entry-dialog.tsx` | Amount/date/wallet/evidence, same-group allocations and registration. |
| New `components/subsidy/grant-confirm-dialog.tsx` | DB preview, explicit per-item completion, short/overpayment reason and acknowledgment. |
| New `components/subsidy/grant-cancel-dialog.tsx` | Pending cancellation and optional replacement form handoff. |
| New completion dialog | Complete existing received grants without another transaction. |
| Q1 A invalidation dialog | Admin-only recording-error operation, financial delta and reopening preview. |
| `lib/subsidy-status.ts`, `lib/subsidy-status-request.ts` | Grant-aware restrictions/evidence; preserve legacy behavior and preview invalidation. |
| `lib/subsidy-filing-data.ts` | Integrate grant detail without conflating historical count and active received evidence. |
| `lib/audit-log-display.ts` | Japanese operation names, completion flags, invalidation, preserved money and self-involvement. |
| Ledger/application transaction controls | Route grant confirmation/cancellation through grant actions; remove ordinary edit/delete/approve affordances. |
| `lib/database.types.ts` | Regenerate after 7a and 7c with pinned CLI. |

### 8.2 Manager screens

On `/subsidies/manage`:

- 「支援課入金を登録」 shown only with flag true.
- Maintenance controls for existing grants remain available with flag false.
- Candidate items: linked, submitted, filing-locked, readable/filable, eligible FY.
- Same-group multi-select permits different applicants.
- Changing group clears allocations and invalidates preview.
- Default wallet: active `bank` account using existing wallet metadata. If exactly one suitable bank account exists, select it. With multiple candidates, show bank accounts first and require a choice; with none, require an explicit available wallet.
- Never infer wallet from its display name or write a null wallet.

Per-item detail shows:

```text
申請額
算定額
実購入額
実受領額
入金確認待ち
部費負担（未完了時は暫定）
```

Under Q4=C:

- Show 「受領見込みは自動計算しません。支援課から確定した金額を入金として登録してください」.
- Do not show a numeric 受領見込み, calculate 算定額 − 実受領額 as an entitlement, or prefill an amount with a proportional result.
- Pending recorded payment is distinct from confirmed received income.
- No new expected amount is added to budget remaining, income or wallet balance.

History shows date, whole transaction amount, item allocation, wallet, pending/received/cancelled status, creator/confirmer, reason and authorized evidence link.

Badges:

- Pending grant: 「入金確認待ち」.
- Received amount with non-paid item: 「修正中」, explanatory 「入金記録は保持されています」.
- Paid: existing 「受領済」.
- Rejected by cancel: 「入金取消」.
- Q1 A rejected by invalidation: 「確認取消」, derived from audited operation/history rather than a new approval enum.
- Historical rejected links alone must not show active receipt/payment badges.

### 8.3 Confirmation and preview discipline

- Every financial confirmation/cancellation/invalidation/completion uses a DB dry-run.
- Preview binds transaction version, item versions/statuses, completion choices, reason and acknowledgment.
- Any change invalidates it. Execution remains disabled until a fresh executable preview exists.
- Do not auto-retry `55000`; refresh authoritative data and require review.
- Prevent double submit. Preserve create UUID across uncertain retries of the same business input; generate a new UUID for a deliberate new payment.
- Registration and confirmation are separate explicit steps. Offer 「続けて入金を確認」 after create, without automatically confirming.
- No approval action may silently complete all selected items.

After applied mutations revalidate `/subsidies`, `/subsidies/manage`, `/applications`, `/ledger`, `/budget` and `/`. Dry-runs do not revalidate or clean up storage.

### 8.4 Visibility and applicant screens

All reads use caller RLS. A readable item or link does not authorize exposing the opposite transaction.

- Manager grant-history reads fail visibly on query/decode failure; never return zero totals on error.
- Paginate; do not rely on the default row cap.
- Applicant screens add no grant mutation controls.
- If the applicant cannot read every contributing grant transaction, show 「入金情報は会計に確認してください」 rather than an apparently complete numeric total.
- Do not add a definer aggregate read endpoint that reveals hidden transaction data in PR7.
- Filing snapshots remain manager-only.
- Signed evidence links require transaction-level read permission.

### 8.5 Audit and manuals

Add Japanese labels:

```text
create_subsidy_grant           支援課入金の登録
confirm_subsidy_grant          支援課入金の確認
cancel_subsidy_grant           未確認入金の取消
complete_subsidy_grant_items   記録済み入金で受領完了
void_subsidy_grant             入金確認の記録訂正
```

Update Japanese manuals:

- `docs/manual/business-flows/flows.md`
- `docs/manual/business-flows/by-screen.md`
- `docs/manual/business-flows/by-role.md`
- `docs/manual/project-status/features.md`
- `docs/manual/security/visibility-policy.md`

Explain single-person confirmation, installments, same-group lump sums, cancellation/replacement, explicit completion, short/overpayment, retained payments after backward moves, and Q1’s selected correction policy. State the flag is dormant until PR8. Remove any linked-model numeric 受領見込み formula.

## 9. Data API guards — 7c

Only deploy after 7b is live.

Add a dedicated early grant transaction guard with a private definer link-existence helper so RLS cannot hide grant links from the guard.

For `current_user IN ('authenticated','anon')`, when OLD transaction has any grant link, including rejected history:

- Reject physical DELETE.
- UPDATE permits only `remarks` plus database-generated `version`/`updated_at`.
- Compare full JSON excluding this allowlist, so future columns are denied by default.
- Unchanged values in full-row payloads pass.
- Reject approval metadata, amount, kind, date, FY, group, wallet, description, creator, receipt, deletion, legacy FK, transfer identity and revision changes.
- Use `42501 subsidy_grant_rpc_required_for_write`.
- Trigger ordering must make this stable key precede the older PR4 grant-specific rejection when both apply.
- Existing trusted RPCs retain their execution identity; do not base the bypass on JWT role claims or app-supplied settings.
- Ordinary unlinked income and purchase transactions retain existing behavior.
- Pending/received/rejected grant histories all receive equal direct-write protection.

Links already have no API write privileges/policies. Assert that unchanged; do not add link write grants. A caller cannot insert a standalone income and attach it directly.

A standalone ordinary income remains ordinary until a permitted RPC creates grant links. PR7 provides no attachment RPC.

7c also verifies grant-revision protection and preserves PR5c/PR6c guards. It does not replace their whole bodies unnecessarily.

Implementation decisions (7c, 2026-12-09):

- Trigger `a_guard_subsidy_grant_direct_writes` (BEFORE UPDATE OR DELETE, SECURITY INVOKER) is the first BEFORE trigger on `transactions`; helper `private.transaction_has_any_grant_link(uuid)` is a STABLE definer with EXECUTE for `authenticated` and `anon` only, and takes no locks.
- `version` and `updated_at` are excluded from the comparison as specified. A caller-supplied `version` therefore still fails with the earlier global key `transaction_version_managed_by_database` (42501) from `zz_transactions_version`; `subsidy_purchase_revision` is compared and refused with the 7c key.
- `service_role` is outside the 7c scope (trusted maintenance, still bound by PR4 T6 and 7a received immutability).
- The PR4 T5 cell in `subsidy_links_guards.test.sql` now expects the 7c key; T3/T5 and 7a immutability are re-checked behind the guard in `subsidy_grant_write_guards.test.sql`.

## 10. Validation

### 10.1 Stage-specific pgTAP

New files:

- 7a: `subsidy_grant_rpc.test.sql`, `subsidy_grant_lifecycle.test.sql`.
- 7c: `subsidy_grant_write_guards.test.sql`.

Each stage runs its own relevant suite plus existing subsidy tests.

Catalog coverage:

- Exact signatures and no accidental overloads.
- Owners, SECURITY DEFINER, empty search path, authenticated-only EXECUTE.
- Private request-table ACLs; no API access.
- Grant revision default/check/direct-write protection.
- Existing links CHECKs, deferred invariants, RLS and ACLs preserved.
- Function-body assertions normalize CR:

```sql
md5(replace(prosrc, E'\r', ''))
```

Do not compare raw `prosrc` hashes.

Behavior coverage:

1. Permissions: 会計/admin, same-actor confirmation, applicant-only denial, inactive/deleted profile, Tier 7 plus privileged role, password pending, anon and service_role.
2. Current-FY policy and admin reason across item/transaction FY combinations.
3. Same-group multi-item/multi-applicant allocation; cross-group rejection.
4. Positive integer boundaries, overflow, decimal/string yen, duplicate IDs, empty arrays, extra keys, null booleans, exact expected sets.
5. Allocation equality and purchase-only fields rejected.
6. Flag-off create denied, maintenance allowed; authorized create replay allowed.
7. Idempotency: same payload/actor replay; different actor/payload conflict; colliding ordinary transaction UUID; replay after later confirmation/cancellation.
8. Every lifecycle precondition: legacy, deleted, unsubmitted, missing filing, lock false, paid, inconsistent history.
9. Installments: several pending/received grants, explicit nonfinal state, per-item completion choices.
10. Completion blocked by pending siblings; all-or-nothing multi-item execution.
11. Short final payment reason, exact 算定額, over-算定額, over-purchase, zero 算定額, negative club burden.
12. Confirm updates approved identity/time and only one transaction/item version.
13. Complete-existing changes status only, requires positive received history, refuses zero-total or pending-sibling cases, supports re-completion after backward movement.
14. Cancel preserves immutable core, links/evidence and filing; changes pending to rejected; cancelled state cannot be confirmed.
15. Q1 A: admin-only invalidation, acknowledgment/reason, received totals removed, paid items reopened, non-paid statuses preserved, other received grants retained, no receipt cleanup.
16. No-op/dry-run: no writes/audit/request rows; projections correct.
17. Forced audit failure rolls back all mutations and idempotency storage.
18. Full legacy transition/accounting regression unchanged.
19. Linked backward moves preserve transaction/link bytes and income; 未執行 with received grant blocked.
20. N2 rejected-grant-only and deleted-grant-only historical links block return to pending; applicant group/amount editing is not reachable through that lifecycle route.
21. Purchase correction still refuses confirmed/pending grants; cancellation/invalidation never clears filing lock.
22. Reimbursement after receipt submission/grant confirmation remains allowed through purchase RPC.
23. `get_budget_usage`, TS income/wallet totals and ledger row counts for split allocations: count transaction once.
24. Receipt paths retained after cancel/void, cleanup claims refuse referenced evidence.

7c coverage:

- Every forbidden field for pending/received/rejected grants, 会計/admin/creator.
- Same-value writes and remarks-only updates.
- Stable error precedence.
- Direct DELETE and link writes denied.
- Trusted selected RPCs still work.
- Existing purchase, ordinary-income and legacy behavior preserved.

Replace old “all grant-linked lifecycle transitions consult” assertions with the exact new matrix. Retain coverage for all formerly tested cells and identify this intentional change in the PR.

Added after spec review (2026-12-08):

- Short payment: nonfinal confirm, then `complete_subsidy_grant_items` returns `grant_short_final_payment` and requires the reason.
- Mixed valid and invalid received history on one item: complete-existing is a consult blocker.
- Rejected-only and deleted-only grant history: `linked.grant_link_count = 0`, `historical_grant_link_count > 0`, and a move to `pending` is consult.

### 10.2 Two-session concurrency

Add `scripts/test-subsidy-grant-concurrency.sh`, following `scripts/test-subsidy-lifecycle-concurrency.sh:1`:

- Strict local DB URL guard.
- `ON_ERROR_STOP`.
- Explicit barriers while winner transaction is still open.
- Bounded `lock_timeout` and `statement_timeout`.
- Flag restored to `'false'` on exit.
- No production or `.env.local` credentials.
- Race phase and separate re-read/retry phase.
- Fail on any exposed class-40 SQLSTATE.

Do not assume every loser conflicts: some independent operations legitimately both succeed.

| Race | Required outcome |
|---|---|
| Same UUID creates, same actor/payload | One mutation; other authorized replay; one semantic create event. |
| Same UUID creates, different payload | One succeeds; other idempotency conflict. |
| Two creates for same item with same expected version | One succeeds; other `55000`; retry with fresh version can register a separate installment. |
| Confirm × confirm, same transaction | One received confirmation; loser `55000`; no duplicate income/audit. |
| Confirm × cancel, same pending transaction | One wins; loser `55000`; fresh retry fails invalid source state. |
| Confirm two installments on same item | One wins; other stale-item conflict. Retry observes current aggregate and pending-sibling completion rule. |
| Confirm-final × create-new-installment | First writer invalidates other’s expected item version. Retry after final completion cannot create until reopen; retry final after new pending creation is blocked. |
| Confirm × backward status move | Pending-grant lifecycle move may fail immediately; otherwise winner/stale expectation governs. No income reversal. |
| Complete-existing × new create | One wins item version; retry sees paid state or pending sibling and is blocked appropriately. |
| Complete-existing × complete-existing | One completion; other conflict. |
| Q1 A void × confirm another installment | Serialize by shared item; loser stale; retry recomputes actual totals and completion conditions. |
| Q1 A void × backward/re-completion | No lost version or silently retained invalid completion; stale caller refreshes. |
| Grant create × item soft-delete | Delete-first: create fails deleted/not-found; create-first: delete denied active-link or filing guard. |
| Grant operation × purchase reimbursement | Shared item version serializes them; fresh retry remains allowed where existing reimbursement policy permits. |
| Receipt cleanup claim × grant create with evidence | Either create retains a referenced path, or creation is refused after the path was claimed; never a committed dangling evidence reference. |
| 7c direct wallet/content edit × grant confirmation | API edit refused; RPC result and totals correct; no lock inversion. |

Run the 7a script against 7a without 7c, and add/enable the guard race in the 7c environment. Assert final versions/statuses, grant totals, transaction counts, retained links and semantic audit counts.

### 10.3 Vitest

Cover:

- Strict schemas/decoders, unknown schema versions and malformed results.
- No expected-grant calculation or hidden proportional prefill.
- Allocation sum and bounds; same-group candidate selection.
- Pending versus received display.
- Preview invalidation for every mutable confirmation input.
- Per-item final flags default false.
- Short/overpayment reason and acknowledgment gating.
- Same-user confirmation allowed.
- Create UUID persistence/replay versus deliberate replacement.
- Conflict refresh without automatic retry.
- Cancellation success followed by failed replacement.
- Complete-existing without duplicate transaction.
- Q1 A invalidation warning and admin visibility.
- Grant-aware status restrictions, rejected-history N2, desktop/mobile parity.
- RLS-hidden endpoints and read failures do not become zero received totals.
- Audit display and receipt retention.

- Added after spec review: after replay of a confirmed or cancelled grant, a failed refresh keeps confirm/cancel/void/complete disabled; replayed versions are never used as expectations.

### 10.4 E2E

Add `e2e/subsidy-grant.spec.ts`, using local Supabase only:

1. Same 会計 creates and confirms an installment.
2. Two items/different applicants in one group share one grant transaction.
3. Partial receipt stays submitted, then explicit final receipt completes.
4. Short final payment requires reason.
5. Overpayment requires reason and acknowledgment and records actual amount.
6. Wrong pending entry cancelled, replaced with a new UUID and confirmed.
7. Paid → submitted preserves income and shows 修正中; complete-existing restores paid without a new transaction.
8. Pending sibling prevents final completion.
9. Q1 A admin invalidation reopens paid item and preserves history.
10. 会計 cannot invalidate under Q1 A; applicant cannot mutate grants.
11. Flag false hides create but allows existing maintenance.
12. Legacy flag-off screens remain unchanged.
13. Direct ordinary transaction controls are absent for grants.
14. Mobile equivalent for confirmation/cancellation.

### 10.5 Commands and acceptance

```bash
npm run lint
npm run typecheck
npx vitest run
npx supabase db reset --local
npx supabase db lint --local
npx supabase test db --local
bash scripts/test-subsidy-status-concurrency.sh
bash scripts/test-subsidy-purchase-concurrency.sh
bash scripts/test-subsidy-lifecycle-concurrency.sh
bash scripts/test-subsidy-grant-concurrency.sh
npx -y supabase@2.120.0 gen types typescript --local
npm run build
E2E_PORT=3100 npm run e2e
```

Write generated type output to the existing generated file through the repository’s normal generation procedure; verify it matches pinned CLI output. Do not hand-edit generated types.

Acceptance includes independent review of the complete diff, required tests and migration compatibility. A passing heuristic delegation check does not replace diff review.

## 11. Release plan

### 11.1 Staged compatibility

| Combination | Contract |
|---|---|
| Deployed PR6 app + 7a DB | Compatible. No legacy behavior changes; no new required status arguments; added status evidence fields are ignorable; new status blockers use existing fields; new grant RPCs are unused. |
| 7b app + 7a DB | Supported target before direct-write closure. |
| 7b app + 7a + 7c DB | Final PR7 state. |
| PR6 app + 7a + 7c DB | Legacy unaffected, grant controls unavailable. Existing grants require restoring 7b for maintenance; API writes fail closed. |
| 7b app + pre-7a DB | Unsupported. Prevent through deployment ordering. |

7a must run the deployed PR6 app’s existing Vitest/E2E compatibility suite, plus new DB tests. Do not ship a new required warning enum through status responses before 7b.

Sequence:

1. Resolve Q1 and record selected scope in this specification/PR.
2. Ship 7a migration, generated types, pgTAP and concurrency script.
3. Verify staging and production read-only catalog/state checks.
4. Ship 7b actions/UI/manuals and application tests.
5. Verify deployed version and dormant flag behavior.
6. Ship 7c guard migration and its pgTAP/concurrency coverage.
7. Re-run catalog/state checks.
8. Leave flag false. PR8 owns conversion readiness and eventual flag-on.

No production write probes, including rolled-back writes, are part of these checks.

### 11.2 Production read-only baseline

Provided starting state: **0 links, 0 linked items, 0 filings**. Recheck before 7a and after every stage. A discrepancy requires investigation, not deleting rows to fit the baseline.

```sql
SELECT version
FROM supabase_migrations.schema_migrations
ORDER BY version DESC
LIMIT 10;

SELECT key, value
FROM public.system_config
WHERE key = 'subsidy_linked_ledger_enabled';

SELECT ledger_mode, fiscal_year_id, status,
       count(*) AS items,
       count(*) FILTER (WHERE filing_locked) AS locked
FROM public.subsidy_items
WHERE deleted_at IS NULL
GROUP BY 1, 2, 3
ORDER BY 1, 2, 3;

SELECT role, count(*)
FROM public.subsidy_item_links
GROUP BY role
ORDER BY role;

SELECT count(*) AS linked_items
FROM public.subsidy_items
WHERE ledger_mode = 'linked';

SELECT count(*) AS filings
FROM public.subsidy_item_filings;

SELECT fiscal_year_id, transaction_kind, approval_status,
       count(*) AS transactions,
       sum(amount::bigint) AS amount
FROM public.transactions
WHERE deleted_at IS NULL
GROUP BY 1, 2, 3
ORDER BY 1, 2, 3;
```

Capture protected-year report and wallet results through their existing read-only reporting paths before deployment and compare afterwards. Explain differences caused by ordinary concurrent activity; migration deployment itself must not alter historical business values.

### 11.3 After 7a

```sql
SELECT p.oid::regprocedure AS signature,
       pg_catalog.pg_get_userbyid(p.proowner) AS owner,
       p.prosecdef,
       p.proconfig,
       p.proacl
FROM pg_catalog.pg_proc AS p
JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname IN (
    'create_subsidy_grant',
    'confirm_subsidy_grant',
    'cancel_subsidy_grant',
    'complete_subsidy_grant_items',
    'void_subsidy_grant',
    'set_subsidy_status'
  )
ORDER BY p.proname, p.oid;

SELECT column_name, data_type, column_default, is_nullable
FROM information_schema.columns
WHERE table_schema = 'public'
  AND table_name = 'subsidy_items'
  AND column_name = 'grant_revision';

SELECT count(*) AS nonzero_grant_revisions
FROM public.subsidy_items
WHERE grant_revision <> 0;

SELECT count(*) AS create_requests
FROM private.subsidy_grant_requests;

SELECT pg_catalog.pg_get_functiondef(
  'private.guard_subsidy_items_filing_freeze()'::regprocedure
);
```

Expect:

- Exact signatures from §4.
- Only one eight-argument `set_subsidy_status`.
- Definer owner/search-path/ACL contract.
- Q1 B: no `void_subsidy_grant`.
- Zero grant revisions and request rows with the stated production baseline.
- Freeze exclusion permits only the intended new metadata.
- Flag still exactly `'false'`.

### 11.4 After 7b and 7c

After 7b verify the deployed application version, error telemetry and flag-off UI. Do not create test grants in production.

After 7c:

```sql
SELECT t.tgname, pg_catalog.pg_get_triggerdef(t.oid)
FROM pg_catalog.pg_trigger AS t
WHERE t.tgrelid = 'public.transactions'::regclass
  AND NOT t.tgisinternal
ORDER BY t.tgname;

SELECT grantee, privilege_type
FROM information_schema.role_table_grants
WHERE table_schema = 'public'
  AND table_name = 'subsidy_item_links'
ORDER BY grantee, privilege_type;

SELECT policyname, cmd, roles, qual, with_check
FROM pg_catalog.pg_policies
WHERE schemaname = 'public'
  AND tablename = 'subsidy_item_links'
ORDER BY policyname;
```

Confirm the new grant guard is installed in the tested trigger order and no API link mutation privilege/policy exists. Repeat all baseline queries.

Rollback uses forward fixes; do not drop grant history or remove columns after use. With grants present, the operational rollback floor is the 7b app. Turning the flag off stops new grants but deliberately preserves maintenance.

## 12. Risks and mitigations

| Risk | Impact | Mitigation |
|---|---|---|
| Mistaking pending money for received income | Inflated available budget or wallet balance. | Separate labels, existing `received` aggregation gate, SQL/TS/E2E parity tests. |
| Duplicate payment after uncertain network response | Double-counted income. | Client UUID, transactional idempotency, explicit new-payment action and refresh after replay. |
| Treating 算定額 as a calculated entitlement | Violates Q4=C and misleads users. | No expected field/formula; raw comparisons only; no numeric 受領見込み. |
| Filing freeze blocks an attempted draft edit | Stranded or misleading update flow. | Immutable drafts, approval-only cancellation, explicit replacement with new UUID. |
| Concurrent installments complete against stale totals | Incorrect paid status. | Shared item revision, exact expected versions, pending-sibling blocker and atomic confirmation. |
| Backward move silently reverses income | Historical accounting corruption. | Status RPC never mutates money; 修正中 derives from retained received totals. |
| Q1 A mistaken use for actual repayment | Hides a real cash outflow. | Admin-only operation, explicit recording-error acknowledgment, financial delta, audit and separate repayment procedure. |
| RLS-hidden transaction treated as zero | Incorrect totals or data disclosure. | Fail-closed reads, unavailable state, no new aggregate definer read endpoint. |
| New revision column rejected by filing freeze | All grant operations fail on submitted items. | Narrow metadata exclusion and tests for every still-frozen content field. |
| N2 fixed only for live links | Rejected grant history still enables unsafe applicant edits. | Historical all-link O6 and explicit rejected/deleted-grant regression tests. |
| 7c deployed before app routing | Existing ordinary controls fail. | DB → app → guards sequence; production version check before closure. |
| Cross-group lump sum entered incorrectly | Group income does not reconcile with bank payment. | Per-group entries, explicit reconciliation instructions, no relaxed I4 invariant. |
| New RPC errors or warnings break old decoder | Migration-first compatibility regression. | Preserve status shape/closed enums during 7a; new grant result contract used only by 7b. |
| Receipt cleanup races with registration | Evidence lost after successful payment entry. | Existing claim protocol, no cancellation/invalidation cleanup, dedicated two-session test. |

PR7 is complete when the selected Q1 contract, all three release stages, N2, compatibility checks and accounting/concurrency tests are implemented and verified. The linked-ledger feature remains disabled until PR8.
