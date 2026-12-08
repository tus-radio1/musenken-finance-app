# Subsidy PR5 — Purchase path: binding implementation specification

Date: 2026-12-08. Issue: #90, design §12 item 5.  
Destination: `.claude/docs/plans/subsidy-pr5-spec.md`.  
Status: implementation contract, subject only to the explicitly identified user decisions in §9. No files were edited or checks executed while preparing this specification.

## User decisions (2026-12-08, binding)

- **Q1 = A**: a `refunded` purchase is never edited or deleted in place; corrections go through separate correction/refund transactions (procedure to be designed later). In PR5, content edits/deletion of `refunded` purchases return consult; reimbursement itself stays available.
- **Q2 = A**: link only to items in 審査通過 (`approved`) or later as specified; no pre-approval linking.
- **Q3 = B**: a rejected purchase stays as history; the applicant files a NEW 経費申請 (owner edit rights are not widened). Accounting/admin may soft-delete a rejected purchase under the normal unlocked-state rules.
- **Q4 = C** (PR7): no automatically calculated (proportional, rounded) expected grant is shown; only the confirmed amount from 支援課 is entered. PR7's spec must follow this.
- Implementation not started yet (user, 2026-12-08: 「実装はまだ始めなくて良い」).

## 1. Scope and governing contracts

Implement atomic purchase registration, attachment of existing expenses, editing, deletion, approval, reimbursement, and optional combined receipt confirmation through:

- `record_subsidy_purchase`
- `link_existing_subsidy_purchase`
- `update_linked_purchase`
- `delete_linked_purchase`
- `decide_linked_purchase`

Implement the 経費申請「支援金品目への内訳」section, approved-item「購入を記録」entry point, manager「既存の経費申請を紐付け」dialog, subsidy badges in approval views, and combined approval.

Reuse these binding specifications by reference:

- **PR4:** links schema, RLS, ledger modes, persistent filing lock, transaction/item guards, deferred invariants, and dual-mode ledger/budget aggregation.
- **PR2:** item versions, trusted transactional audit, status-write guard, authorization conventions, and §10 error mappings.
- **Source design:** §0 decisions override recommendations elsewhere; purchase allocations represent actual purchases, not subsidy coverage.

PR5 adds no virtual ledger rows and changes no existing legacy accounting formula.

### Boundaries

| Owner | Included / excluded |
|---|---|
| PR5 | Purchase RPCs; purchase details; combined `approved → receipt_received` for selected linked items; transaction versions; closing bypasses needed by these operations. |
| PR6 | General linked-item status transitions; receipt-stage prerequisites outside combined approval; filing lock activation, submission snapshot, snapshot receipt retention; linked 未執行 and reopening. |
| PR7 | Grant creation/confirmation; installment/final-payment decisions; expected-grant and received-income presentation. |
| PR8 | Conversion of existing legacy items, inventory, preview, reconciliation. |
| Separate issue | General ledger-total defects, cumulative wallet reports, receipt content deduplication across unrelated applications. |

PR5 must not enable the feature flag, convert production items, create grants, activate filing locks, clear existing locks, or make PR2’s generic linked lifecycle generally available.

### Flag contract

Keep `subsidy_linked_ledger_enabled = 'false'` in every production release stage.

Retain PR4’s contract: **link creation requires the flag**, and Data API item creation with the flag false produces `legacy_virtual`. Do not weaken PR4 to allow production link creation against manually seeded linked items.

- `record_subsidy_purchase` and `link_existing_subsidy_purchase` require flag true.
- `update_linked_purchase` may maintain existing links while false, but must reject any newly introduced item/transaction pair.
- `delete_linked_purchase` and `decide_linked_purchase` work on existing linked purchases regardless of flag, so disabling the flag cannot strand purchases.
- New purchase-entry controls and allocation creation are hidden while false.
- Existing linked rows, if present after a future rollback, retain badges, details, and permitted maintenance controls while false.
- Local DB tests create linked approved fixtures through trusted SQL. Tests of link creation temporarily set the local flag true; maintenance and denial tests also run with it false.
- Local UI/E2E tests enable the local flag, seed linked approved fixtures, then restore false. No production exception, environment-only authorization bypass, or public “force linked” parameter is permitted.

This makes PR5 fully testable locally while normal production use remains dormant until PR2/PR5/PR6/PR7 are all released.

## 2. Current-state findings

All references below describe the inspected repository, rather than desired PR5 behavior.

| Finding | Evidence |
|---|---|
| PR4 already supplies `ledger_mode` and `filing_locked`; the migration asserts all existing items are legacy and unlocked. | `supabase/migrations/20261208100000_subsidy_pr4_link_foundation.sql:17–31` |
| PR4’s flag defaults false and its description requires PR2/PR5/PR6/PR7 before activation. | `supabase/migrations/20261208100000_subsidy_pr4_link_foundation.sql:282–305` |
| PR2 supplies integer item versions and a trigger that increments on substantive changes, excluding version/timestamp-only differences. | `supabase/migrations/20261208120000_subsidy_pr2_status_rpc.sql:4–53` |
| PR2 rejects distinct linked lifecycle transitions; item status conflict uses `55000`. | `supabase/migrations/20261208120000_subsidy_pr2_status_rpc.sql:99–148`, `:319–321`, `:354–355` |
| PR4’s transaction helper locks linked items in ID order; its invariant helper explicitly requires transaction-first locking. | `supabase/migrations/20261208100000_subsidy_pr4_link_foundation.sql:337–370`, `:579–591` |
| PR4 blocks direct core edits/deletion of linked transactions, but its approval-specific direct-write prohibition applies to grants. | `supabase/migrations/20261208100000_subsidy_pr4_link_foundation.sql:466–503` |
| Locked purchases may still transition from `approved` to `refunded`; other status changes are blocked. | `supabase/migrations/20261208100000_subsidy_pr4_link_foundation.sql:505–518` |
| Normal creation derives FY from the purchase date, writes a negative expense, sets creator from authentication, and always starts pending. | `app/actions.ts:303–308`, `:354–385` |
| Normal creation selects the default cash wallet and checks active wallet/group filing permission. | `app/actions.ts:315–350`, `:362–369` |
| Normal approval is an action performing a conditional direct transaction update. | `app/actions.ts:433–547` |
| That action permits only accounting/admin, forbids self-approval including admin, and restricts past-FY approval to admin. | `app/actions.ts:470–485` |
| Normal editing allows accounting/admin or the owner of a pending transaction. | `app/actions.ts:607–614` |
| Existing administrative edit permission permits admin direct approval-field corrections, including own rows; linked PR5 decisions need a stricter dedicated path. | `lib/roles/permissions.ts:188–202` |
| Existing delete action performs a physical DELETE after permission checks. | `app/actions.ts:869–919` |
| Applicant item editing calls the definer RPC `update_own_subsidy_item`; approved-item patches can contain `receipt_url`. | `app/(authenticated)/subsidies/actions.ts:215–255` |
| That definer RPC locks the item and permits `receipt_url`/`remarks` in approved state, so the Data API guard alone does not close this path. | `supabase/migrations/20261204160000_authenticated_privileged_mutations.sql:582–604`, `:667–693` |
| Applicant item fetch currently omits mode/version from its select. | `app/(authenticated)/subsidies/actions.ts:130–136` |
| The client transaction schema lists seven enum values, including legacy intermediate states and income-only `received`; this is not an ordered state progression. | `lib/schema.ts:35–44` |
| Client amount validation currently checks minimum one, without integer validation. | `lib/schema.ts:15` |
| Transaction form creates a UUID inside submit and dispatches existing create/update actions. | `components/transaction-form.tsx:211–240` |
| 経費申請 currently queries the actor’s applications; it is not the manager’s global approval queue. | `app/(authenticated)/applications/page.tsx:35–44` |
| Approval controls are also rendered in desktop/mobile ledger views. | `components/ledger/ledger-desktop-table.tsx:311–313`, `components/ledger/ledger-mobile-cards.tsx:137–139` |
| Wallet corrections by accounting require both old and new transaction FYs to be current; admin retains historical correction ability. | `supabase/migrations/20261206140000_issue94_wallet_selection.sql:165–185` |
| New/replacement receipt paths must belong to the actor; unchanged stored paths can be retained. | `lib/receipt-upload.ts:101–106`, `:119–130` |
| The existing concurrency script refuses a nonlocal database and runs separate authenticated psql sessions with an uncommitted first update. | `scripts/test-subsidy-status-concurrency.sh:12–16`, `:69–79` |

## 3. Schema and migrations

Use filenames later than the inspected latest migration `20261208130000_subsidy_pr2_status_write_guard.sql`.

| Stage | Filename | Contents |
|---|---|---|
| PR5a, additive DB | `20261208140000_subsidy_pr5_purchase_rpcs.sql` | Transaction version/revision triggers, item purchase revision, private create-idempotency records, private validation helpers, five RPCs and ACLs. |
| PR5c, enforcement DB | `20261208150000_subsidy_pr5_purchase_write_guards.sql` | Close direct linked purchase approval/wallet/metadata bypasses; close linked item-level receipt writes in `update_own_subsidy_item`. |

Each migration uses an explicit transaction. Do not edit released migration files.

### 3.1 Versions and purchase revisions

Add:

```sql
ALTER TABLE public.transactions
  ADD COLUMN version integer NOT NULL DEFAULT 1
  CHECK (version > 0);

ALTER TABLE public.subsidy_items
  ADD COLUMN purchase_revision integer NOT NULL DEFAULT 0
  CHECK (purchase_revision >= 0);
```

Transaction version follows PR2’s trigger convention:

- Insert version is one; caller-provided other values are rejected.
- Reject attempts to set version directly, including trusted application RPC code.
- Increment exactly once for a substantive transaction update; exclude `version` and `updated_at`.
- No-op updates must not generate version/audit churn.
- Apply to all transactions so an existing expense has a reliable expected version before attachment.
- Legacy transaction actions need not start sending versions in PR5a; their substantive writes still increment them.

`purchase_revision` makes item versions cover changes to their purchase aggregate:

- Every successful purchase mutation affecting an item increments its revision once.
- This substantive item update causes the existing PR2 version trigger to increment item version once.
- If combined approval changes status too, perform revision/status changes in the **same item UPDATE**.
- “Affected” means old/new linked items whose allocation, descriptive link fields, purchase content, decision, deletion, or reimbursement changed.
- Do not bump unrelated sibling items.
- Direct Data API writes to `purchase_revision` are denied from PR5a onward.
- Existing `update_own_subsidy_item` must not accept this field.

Use a private invoker/definer trigger arrangement consistent with the existing guards. Preserve trusted row audit and existing timestamp conventions.

### 3.2 Create idempotency records

Create `private.subsidy_purchase_requests`:

```sql
transaction_id uuid PRIMARY KEY,
actor_id uuid NOT NULL,
request_payload jsonb NOT NULL,
result_payload jsonb NOT NULL,
created_at timestamptz NOT NULL DEFAULT now()
```

No client schema exposure or table privileges for `PUBLIC`, `anon`, `authenticated`, or `service_role`. Owner `postgres`. Store only the successful normalized business request and its result, never secrets or signed receipt URLs.

The normalized request includes purchase fields and sorted allocations, but excludes optimistic expectations. Preserve the submitted receipt **storage path**.

A transaction UUID already belonging to an unrelated transaction is a conflict, not an attachment request.

### 3.3 Existing objects retained

Reuse PR4’s links, indexes, RLS, audit trigger, deferred invariants, item/transaction guards, and dual-mode readers.

Do not replace the links PK, loosen its ACLs, write the legacy `transactions.subsidy_item_id`, or persist linked `actual_amount`.

## 4. Common RPC contract

### 4.1 Exact signatures

All return `jsonb`; no optional SQL defaults or overloaded public variants:

```sql
public.record_subsidy_purchase(
  p_transaction_id uuid,
  p_purchase jsonb,
  p_allocations jsonb,
  p_expected_items jsonb
)

public.link_existing_subsidy_purchase(
  p_transaction_id uuid,
  p_expected_tx_version integer,
  p_allocations jsonb,
  p_expected_items jsonb
)

public.update_linked_purchase(
  p_transaction_id uuid,
  p_expected_tx_version integer,
  p_changes jsonb,
  p_allocations jsonb,
  p_expected_items jsonb,
  p_reason text
)

public.delete_linked_purchase(
  p_transaction_id uuid,
  p_expected_tx_version integer,
  p_expected_items jsonb,
  p_reason text
)

public.decide_linked_purchase(
  p_transaction_id uuid,
  p_expected_tx_version integer,
  p_decision text,
  p_financial_account_id uuid,
  p_receipt_confirmations jsonb,
  p_expected_items jsonb,
  p_reason text
)
```

`SECURITY DEFINER`, owner `postgres`, `SET search_path = ''`, schema-qualified references. Revoke EXECUTE from `PUBLIC`, `anon`, `service_role`; grant only to `authenticated`. Private helpers receive only the minimum internal privileges; no client-callable mutation helper.

No RPC accepts an actor ID, approval identity, ledger mode, filing lock, grant fields, or arbitrary SQL-column patch.

### 4.2 JSON inputs

`p_purchase` is a strict object:

```json
{
  "date": "2026-12-08",
  "amount": 12000,
  "accounting_group_id": "uuid",
  "description": "[支援金] 測定器",
  "receipt_url": "actor-uuid/object-name.jpg",
  "remarks": null,
  "financial_account_id": "optional-accounting/admin-wallet-uuid"
}
```

- Amount: positive integer yen, maximum `2147483647`; persisted as negative.
- Date: valid ISO calendar date belonging to exactly one configured FY.
- Description: trimmed nonempty string.
- Receipt: nonempty storage path; required for linked purchase creation/attachment.
- Remarks: string or null.
- Omitted wallet: default active cash wallet; nonprivileged callers must omit the key, including explicit null.
- Reject unknown fields; do not silently discard attempts to submit approval/creator fields.

`p_allocations` is the complete intended allocation set, sorted canonically by item UUID:

```json
[{
  "subsidy_item_id": "uuid",
  "allocated_amount": 10000,
  "actual_quantity": 2,
  "actual_unit_price": 5000,
  "purchase_note": null
}]
```

No duplicate item IDs. At least one allocation. Quantities/prices/notes follow PR4 column limits. Quantity has at most three decimal places and must fit `numeric(12,3)`; reject excess precision rather than silently rounding. Amount remains authoritative; quantity × unit price need not equal allocation.

For update, SQL/JSON null allocations mean “retain current allocations”; a supplied array replaces the complete set. Empty arrays are refused: PR5 does not introduce an unlink-all operation.

`p_expected_items`:

```json
[{"id":"uuid","status":"approved","version":3}]
```

Require exact coverage of the union of current and proposed allocation item IDs, without duplicates or extras. Versions are positive integers. Decisions/deletion cover all existing allocation items. Compare both status and version after locks.

`p_receipt_confirmations`:

```json
[{"subsidy_item_id":"uuid","partial_purchase_confirmed":false}]
```

Empty array means ordinary approval. IDs must be unique and belong to the target purchase. Explicit partial confirmation is required when confirmed actual purchase total is below the item’s requested amount. Never infer completeness from 算定額.

`p_changes` permits only `date`, `amount`, `description`, `receipt_url`, `remarks`, `financial_account_id`. Absent fields retain their values. Null is allowed only for remarks; required receipt cannot be cleared.

### 4.3 Authorization and visibility

Before returning object information:

1. Require authenticated JWT, nonnull `auth.uid()`, active nondeleted profile.
2. Reject password-change-pending actors.
3. Reject Tier 7 even when another privileged role is attached.
4. Recheck operation-specific role, ownership, group filing rights, and FY policy in SQL.
5. Use the same not-found response for missing/deleted/unreadable target objects.

Definer access does not grant visibility. Check transaction/item visibility using predicates equivalent to their current restrictive RLS; do not infer authorization merely from a readable link.

Ordinary applicants must own the transaction for update/delete and every allocated item for create/allocation edits. Accounting/admin may act on others’ items, subject to state/group/FY restrictions.

`can_file_into_group` is required for creation/attachment and any new allocation. Maintenance also requires filing right in the stored group; PR5 intentionally does not expose a linked maintenance exception for former members. Viewing remains governed by RLS.

Keep PR4’s transaction-OR-item visibility for link rows. An unreadable opposite endpoint must not be exposed through definer responses, embedded names, candidate lists, or signed receipt generation. Render an unavailable endpoint without its private fields.

### 4.4 Locking and concurrency

**Transactions first, then subsidy items; each set in ascending UUID order.**

For these single-target RPCs:

1. Validate input/authentication without row locks.
2. Lock the target transaction `FOR UPDATE`; create reserves/inserts its target UUID before item locks.
3. Read its current links and compute current/proposed item union.
4. Lock that entire item union `FOR UPDATE ORDER BY id`.
5. In separate SQL statements after waits, reread links, versions, states, grant/lock conditions, and aggregate purchase eligibility.
6. If the target link set changed from discovery, return `55000`; never acquire another transaction lock after holding item locks.
7. Validate, mutate target transaction/links, update affected items in ID order, write audit, return.

Do not lock or mutate sibling purchase transactions while holding an item lock. Combined approval **reads** siblings after item locking; all purchase writers serialize through that same item and increment its revision. A waiting sibling mutation must then fail its stale expected item version/status.

No function may call a helper that locks a sibling transaction after item locking. Future batch operations must gather their transaction set and lock it in order before any item lock.

The create UUID uniqueness conflict must wait/resolve before item locks. On conflict, inspect its committed idempotency record before continuing.

Deferred PR4 invariant checks remain active. Do not defer authorization or expected-version checks until commit.

Never intentionally raise `40001` or `40P01`. Use `55000` conflicts. Catch engine `deadlock_detected`/`serialization_failure` at the outer mutation subtransaction boundary and translate to `55000/subsidy_purchase_conflict`; rollback the entire mutation before returning the error. Concurrency tests must demonstrate the normal paths do not depend on this fallback.

### 4.5 Results, retries, and audit

Success:

```json
{
  "schema_version": 1,
  "operation": "record_subsidy_purchase",
  "transaction_id": "uuid",
  "transaction_version": 1,
  "approval_status": "pending",
  "items": [{"id":"uuid","status":"approved","version":4}],
  "noop": false,
  "replayed": false,
  "old_receipt_url": null,
  "new_receipt_url": "actor-uuid/object-name.jpg"
}
```

Only return authorized endpoint fields. Versions come from DB `RETURNING`, never arithmetic in the client.

Create retries:

- Same UUID, actor, normalized purchase/allocations: return saved result with `replayed:true`; no mutations, audit, or cleanup.
- Reauthorize current actor/visibility before revealing saved output.
- Changed business payload or different actor: conflict.
- A successful create retry may have stale original expected items; replay precedes expectation comparison.
- Saved versions describe the original operation; UI refreshes authoritative current state.

Other operations use optimistic concurrency, not create-style replay. Repeating an old successful request returns conflict. With current expectations and identical content, update/attachment may return `noop:true` without version/audit changes. Decisions require a valid source state; no false success on stale same-target decisions.

Use trusted existing row audit for transaction/link/item writes plus one semantic RPC audit event containing operation, reason, transaction ID, old/new versions, affected IDs, decision/receipt confirmations, and allocation before/after. Follow PR2 metadata convention. Any audit failure rolls back everything. Never use best-effort app audit as the acceptance record.

No purchase RPC has a dry-run parameter. UI previews are explanatory; execution rechecks all conditions atomically. PR2’s existing status-dialog dry-run is unchanged.

### 4.6 Errors

Reuse applicable PR2 §10 keys verbatim. SQL `MESSAGE` is the stable key; Japanese text belongs in shared application mapping.

| SQLSTATE | Message key | Japanese message |
|---|---|---|
| `42501` | `subsidy_auth_required` | ログインし直してください |
| `42501` | `subsidy_password_change_required` | パスワードを変更してから操作してください |
| `42501` | `subsidy_purchase_permission_denied` | この購入を操作する権限がありません |
| `42501` | `subsidy_group_filing_denied` | この会計グループでは操作できません |
| `42501` | `subsidy_past_year_denied` | 過去年度の変更には管理者権限が必要です |
| `42501` | `subsidy_linked_feature_disabled` | 支援金の購入登録は現在利用できません |
| `42501` | `subsidy_purchase_self_decision_denied` | 自分の申請は承認・却下できません |
| `42501` | `subsidy_purchase_locked` | 提出済みまたは受領済みの購入内容は変更できません |
| `42501` | `subsidy_transition_consult_required` | この変更には会計処理の確認が必要です。現在は実行できません |
| `42501` | `subsidy_purchase_rpc_required` | 画面を再読み込みして購入操作から実行してください |
| `42501` | `subsidy_linked_receipt_on_transaction` | 領収書は品目ではなく経費申請に登録してください |
| `42501` | `subsidy_wallet_permission_denied` | 財布を選択・変更する権限がありません |
| `42501` | `subsidy_receipt_path_denied` | 領収書URLの形式が不正です |
| `P0002` | `subsidy_purchase_not_found` | 対象の経費申請が見つかりません。再読み込みしてください |
| `P0002` | `subsidy_item_not_found` | 対象の申請が見つかりません。再読み込みしてください |
| `55000` | `subsidy_purchase_conflict` | 購入内容が更新されています。再読み込みして確認し直してください |
| `55000` | `subsidy_status_conflict` | 申請が更新されています。再読み込みして確認し直してください |
| `55000` | `subsidy_purchase_idempotency_conflict` | 同じ登録番号で異なる内容が送信されました。内容を確認してください |
| `22023` | `subsidy_invalid_input` | 入力データが不正です |
| `22023` | `subsidy_reason_required` | 変更理由を入力してください |
| `22023` | `subsidy_receipt_required` | 領収書を登録してから変更してください |
| `22023` | `subsidy_purchase_allocation_exceeded` | 内訳の合計が領収書の金額を超えています |
| `22023` | `subsidy_purchase_state_invalid` | 現在の状態ではこの購入操作を実行できません |
| `22023` | `subsidy_purchase_confirmation_incomplete` | 未承認の購入または購入内容を確認してください |
| `22023` | `subsidy_purchase_partial_confirmation_required` | 一部購入であることを確認してください |
| `22023` | `subsidy_wallet_invalid` | 有効な財布を選択してください |
| `22023` | `subsidy_purchase_fiscal_year_invalid` | 購入日に対応する会計年度を確認してください |
| `23514` | Existing PR4 invariant message | 購入内訳の整合性を確認できませんでした。再読み込みしてください |

Normalize cast/overflow failures from malformed JSON to `22023/subsidy_invalid_input`. Unexpected DB errors receive a generic Japanese action error and server-side diagnostics. Do not expose raw SQL, hidden object identifiers, or constraint details.

## 5. Operation rules

### 5.1 Allocation and amounts

- All purchase allocations are positive integer yen; sum using bigint.
- Per transaction, allocation sum ≤ absolute expense amount.
- **No cap at requested amount or 算定額**, including cumulative purchases across receipts.
- Multiple receipts can allocate to one item; one receipt can allocate to several items in the same accounting group.
- A ¥12,000 item purchase against ¥10,000 算定額 allocates ¥12,000.
- A ¥15,000 receipt with ¥12,000 subsidy goods leaves ¥3,000 unallocated.
- Label that remainder「支援金対象外の経費」with explanatory「部費で負担する部分」; it is different from eventual total club burden after grants.
- Actual item purchase sums confirmed allocations; pending purchase sums pending allocations.
- Confirmed set: `approved`, `refunded`; legacy `accepted`/`receipt_received` count only with nonnull `approved_by` and `approved_at`.
- Exclude deleted/rejected rows. Expense `received` is invalid for attachment/decision.
- Ledger/budget transaction amounts are aggregated once per transaction, never once per link.
- Do not calculate final expected grant rounding in PR5; §9 Q4 remains open for PR7.

### 5.2 `record_subsidy_purchase`

Authorization: every item belongs to the actor, or actor is accounting/admin; group filing right required.

Preconditions: flag true; all items nondeleted, `linked`, `approved`, unlocked, no confirmed grant; same nonnull group matching purchase. Receipt required.

Effects: create exactly one negative expense, pending, actor as creator, FY from date, default/authorized wallet; insert links; increment affected item revisions; audit and save idempotency result.

Do not impersonate item applicants when accounting records a purchase. Creator is the acting user; self-decision checks use that creator.

### 5.3 `link_existing_subsidy_purchase`

Accounting/admin only. Flag true.

Target must be a readable, nondeleted expense with no transfer/legacy subsidy FK/grant role, negative amount, receipt, valid FY, and an attachable approval state from the confirmed set or pending. Rejected/invalid legacy intermediate rows must first be corrected through the ordinary process.

Allocations are the complete intended set, including existing links. Preserve transaction content, wallet, creator, status, approver, and approval timestamp.

New items must be linked/approved/unlocked with no confirmed grant. Pre-approval item attachment is reserved pending §9 Q2.

If a confirmed transaction’s allocation changes, require a confirmation dialog explaining the preserved transaction approval. This operation is the design-approved exception that attaches already-filed purchases without reapproving unchanged receipt content.

A real allocation change increments the transaction version exactly once through a private purchase-revision field or equivalent substantive revision column; use `transactions.subsidy_purchase_revision integer NOT NULL DEFAULT 0 CHECK (... >= 0)` in PR5a. Deny direct writes to it. This same revision is used for allocation-only updates below.

### 5.4 `update_linked_purchase`

Owner may edit own pending purchase and own item allocations; accounting/admin may edit permitted purchases. No creator/group/kind/legacy-FK reassignment.

Apply amount/content and complete allocations atomically. Validate the strictest state across old and new item sets:

| Item condition | Update/delete behavior |
|---|---|
| Approved, unlocked, no confirmed grant | Pending edits allowed; confirmed edits require reason and reset to pending. |
| Receipt received, unlocked | Block substantive edits/deletion with consult; move item back through PR6 before editing. |
| Filed, filing locked, paid, or confirmed grant | Freeze content/allocations/deletion. |
| Unexecuted/rejected/denied, unlocked and no grant | Existing purchase remains an ordinary expense; no new links before reopening. |
| Other working states | Preserve existing history; new attachment awaits §9 Q2. |

Any real linked content, wallet, or allocation edit to a confirmed purchase resets approval to pending and clears `approved_by`, `approved_at`, `rejected_reason`. A reason and explicit UI warning are mandatory. A change cannot preserve confirmed approval by also sending approval fields.

**Already reimbursed (`refunded`) content corrections are blocked pending §9 Q1.** They are not silently reset to pending.

Rejected-row edit/resubmission behavior is governed by §9 Q3. Until answered, block edits that would resubmit; deletion may remain available to accounting/admin.

Allocation-only/descriptive-link edits increment transaction purchase revision, causing one transaction version bump. Content plus allocation changes are combined into one transaction UPDATE.

No-op requests with current expectations do not reset approval.

### 5.5 `delete_linked_purchase`

Owner: own pending row only. Accounting/admin: permitted unreimbursed rows under the item-state matrix; confirmed deletion requires reason and warning.

Soft-delete transaction by `deleted_at`, preserving all links as history. Do not physically delete or clear receipt references. Derived totals exclude the row. Increment item revisions and audit atomically.

No automatic item status change, grant reversal, receipt deletion, or replacement transaction. Already refunded deletion is blocked pending Q1.

### 5.6 `decide_linked_purchase`

Accounting/admin only, never Tier 7. Allowed `p_decision`:

| Value | Source → target | Additional rules |
|---|---|---|
| `approve` | pending → approved | Nonself; active wallet; optional selected receipt confirmations. |
| `reject` | pending → rejected | Nonself; reason required; wallet parameter null; confirmations empty. |
| `refund` | approved → refunded | Nonself; no wallet change; confirmations empty; records reimbursement only. |

No arbitrary enum target. Use existing approval-field semantics for approve/reject; refund preserves original approval identity/time.

For approval with selected item confirmations:

1. Simulate target transaction becoming approved.
2. For each selected item, require current status approved, unlocked, no confirmed grant.
3. Require at least one confirmed nondeleted purchase after simulation.
4. Require no remaining nondeleted pending purchase for that item.
5. Require all surviving nonrejected purchases to be valid confirmed expenses with receipts.
6. Require explicit partial acknowledgment when total confirmed allocation < requested amount.
7. Move selected items to `receipt_received`, with revision/version/audit in the same transaction.
8. Any failure rolls back approval and all item changes; never partially confirm selected items.

An item with rejected historical purchases can still complete when another valid confirmed purchase exists. Rejected history alone cannot satisfy receipt confirmation.

Do not call public `set_subsidy_status` for this step: PR2 deliberately blocks linked transitions. Use a private PR5 helper restricted to this single transition and these preconditions. Keep the public generic status classifier unchanged until PR6.

Reimbursement may occur after receipt confirmation/submission/filing lock; it changes neither amounts nor allocations nor receipts and must retain PR4’s exception.

### 5.7 FY and wallet policy

Different item and purchase FYs are allowed. This does not authorize unrestricted past-year writes.

- Creation uses the date-derived transaction FY.
- PR2’s rule remains: changes to a past-FY item require admin.
- Purchase decisions, linked edits/deletion/attachment touching past-FY transaction numbers require admin.
- For date changes, both old/new FYs must be current unless admin.
- Ordinary historical creation into a current item may use the normal default cash behavior; a past-FY item still requires admin. Historical approval subsequently requires admin.
- Null/missing FY fails closed.

Wallet rules mirror #94 even inside definer RPCs:

- Applicant supplies no wallet; DB selects active default cash by existing deterministic ordering.
- Accounting/admin may select an active wallet.
- Accounting nondefault assignment/correction requires the relevant transaction FYs current.
- Admin may select/correct historical wallets, but cannot override item locks or self-decision.
- New assignment/approval requires active wallet; unrelated pending content edits may retain an unchanged inactive wallet.
- Reject/refund cannot simultaneously change wallet.
- Wallet rows used for assignment are locked consistently with the existing helper.

No changes to wallet balance inclusion rules.

## 6. Application implementation

### 6.1 Files and responsibilities

| File / area | Required change |
|---|---|
| New `app/(authenticated)/subsidies/purchase-actions.ts` | Five typed action wrappers; strict validation; authenticated RPC calls; shared error mapping/result validation; route revalidation. |
| New `lib/subsidy-purchase.ts` | Input/result types, schemas, allocation/remainder helpers, explicit confirmed-status predicate, error mapping. |
| `lib/schema.ts`, `lib/validations.ts` | Integer-yen purchase inputs and strict RPC payload validation; avoid changing unrelated transfer behavior. |
| `lib/database.types.ts` | Regenerate with repository-pinned CLI; include columns and exact RPC signatures. |
| `components/transaction-form.tsx` | Shared allocation section, stable create UUID, linked update routing, locked type/group, reapproval warning. |
| New `components/transaction/subsidy-allocation-fields.tsx` | Item selection, allocation/quantity/unit-price/note fields, live remainder and validation. |
| `app/(authenticated)/applications/page.tsx` | Read mode/version/link details and eligible own items under RLS; optional preselected purchase item. |
| `components/applications-table.tsx` | Badge/details; linked edit/delete dispatch with captured versions. |
| `components/approval-actions.tsx` | Linked decision dialog, wallet choice, optional per-item combined confirmation. |
| Ledger desktop/mobile components and data types | Pass transaction/item versions and linkage to the shared approval/edit workflow. |
| Subsidy applicant/manager pages and shared item components | Mode-aware purchase entry/details; retire linked item receipt/actual-amount inputs. |
| New manager existing-purchase dialog | RLS-filtered candidates, preserved-approval warning, complete allocation preview. |
| `app/actions.ts` | Route linked update/delete/approval to RPC wrappers; preserve ordinary transaction actions. |
| `app/(authenticated)/subsidies/actions.ts` | Fetch mode/version; linked receipt refusal; linked remarks remain editable. |
| `lib/roles/permissions.ts` | Dedicated linked-operation predicates; no admin self-approval break-glass on linked purchases. |
| Audit display | Label purchase operations, reasons, allocation changes, reapproval and combined confirmation. |

Every list-to-dialog payload includes authoritative transaction version and all linked item statuses/versions. Query failure is an error state; never infer “unlinked” from a failed links query.

### 6.2 User flows

「購入を記録」on an eligible item opens the same expense form:

- Expense/group fixed; description `[支援金] {name}`.
- Amount empty; show 申請額/算定額 as hints.
- Preselect item, require explicit allocation amount and receipt.
- Offer other eligible own approved linked items in that group.
- Accounting/admin can select other applicants’ eligible items only in manager context.
- Show receipt total, allocation total, unallocated remainder.
- Switching group/type in an ordinary form with allocations requires clearing them explicitly.

Regular expense registration shows optional 内訳 only when flag true and eligible items exist. Income and transfers never show it.

Manager attachment dialog searches readable existing expenses in the same group. It displays date, creator, total, status, existing allocation, remainder, FY warning, and receipt. It never reuploads/recreates an existing transaction.

Approval badges show「支援金: {品目名}」and expandable allocations. Existing PR4 unavailable-name handling is preserved. Combined confirmation is opt-in, per item, unchecked by default; ordinary approval remains available.

The canonical manager approval surfaces include the ledger views; do not redesign `/applications`, whose existing query is own-only.

### 6.3 Safety and refresh behavior

Create UUID is generated when opening a new draft and retained across timeout/retry; reset only after confirmed success or explicit discard. Never generate a new UUID for automatic retry.

On uncertain create outcome, retain uploaded receipt and draft. Check/retry the same UUID; do not run unconditional cleanup that could delete a committed receipt.

After successful replacement, use RPC-returned paths for reference-aware cleanup. Never delete a receipt on soft-delete; history retains its reference. No relaxed cross-user path rules.

Conflict invalidates the dialog, refreshes data, and requires fresh confirmation. Prevent double submission; no optimistic fabricated status/version.

Revalidate `/applications`, `/ledger`, `/budget`, `/subsidies`, `/subsidies/manage`, `/` after actual mutation. No-op/replay may refresh current data but must not duplicate mutation-side effects.

### 6.4 Documentation

Update Japanese manuals:

- `docs/manual/business-flows/flows.md`
- `docs/manual/business-flows/by-screen.md`
- `docs/manual/business-flows/by-role.md`
- `docs/manual/project-status/features.md`
- `docs/manual/security/visibility-policy.md`

Describe allocation meaning, club-fee remainder, receipt ownership, self-approval, reapproval, historical FY rules, combined confirmation, dormant production UI, and PR6/PR7/PR8 boundaries.

## 7. Validation

### 7.1 pgTAP

Add `supabase/tests/database/subsidy_purchase_rpc.test.sql` and dedicated purchase guard/version coverage.

Required assertions:

- Exact signatures, owner, search path, definer status, EXECUTE ACLs; private table/helper isolation.
- Every auth/role/ownership combination, deleted actor, Tier 7 plus privileged role, password gate, anon/service role.
- GHSA-7pq8 open/restricted/club/own-only visibility; no private opposite-endpoint leakage.
- Flag false creation denial; true creation success; false maintenance; false update-new-pair denial.
- All payload shape/range/null/unknown-field/duplicate-ID/exact-expected-set checks.
- Allocation cap, mixed receipt, full allocation above 算定額/request, multi-receipt totals, one ledger/budget transaction.
- Receipt ownership, unchanged legacy path retention, required receipt, invalid replacement.
- Date-derived FY, cross-FY links, historical role/wallet rules, unknown FY.
- Default/active/inactive wallets and forged applicant wallet fields.
- Create retry same UUID; different actor/payload; collision with unrelated row; lost response after commit.
- Expected tx/item conflicts, no-op, revision propagation, exactly one substantive version bump.
- Confirmed edit resets approval; reason required; own pending edit; no approval-field smuggling.
- Soft-delete preserves links/receipt; totals exclude deleted/rejected rows.
- Self approve/reject/refund blocked including admin.
- Combined multi-item success and all-or-nothing failure, pending sibling, rejected-only evidence, partial acknowledgment.
- All seven enum values handled explicitly; income `received` never treated as confirmed expense.
- Lock/paid/grant strictest-item rules; reimbursement remains possible after lock.
- PR5c direct linked approval/wallet/content writes denied; ordinary unlinked workflow remains usable.
- Linked item receipt write through `update_own_subsidy_item` denied; linked remarks/legacy receipt edits preserved.
- Forced audit failure rolls back transaction, links, revisions and create-idempotency record.
- PR4 deferred invariant violations still fail.

### 7.2 Two-session tests

Add `scripts/test-subsidy-purchase-concurrency.sh`, following the existing local-only psql/session pattern. Use observable barriers, bounded waits and `ON_ERROR_STOP`; sequential pgTAP calls do not establish concurrency.

Cases:

1. Same UUID simultaneous create: one create, one replay; one semantic audit.
2. Same UUID different payload: winner plus idempotency conflict.
3. Two edits/decisions on one transaction: second waits, then `55000`.
4. Different transactions sharing one item: second mutation waits on item and fails stale expectation.
5. Two transactions sharing multiple items with reversed allocation input order: deterministic item order; no `40P01`.
6. Combined confirmation racing a new sibling purchase: whichever obtains item serialization first wins; loser refreshes, no receipt-confirmed item gains a pending purchase.
7. Two allocation additions to the same receipt that jointly exceed its total: only a valid set commits; never over-allocate.
8. Amount reduction versus allocation increase: cap always holds after both sessions finish.
9. Delete/reject versus combined confirmation: no completion based on stale evidence.
10. Direct transaction maintenance versus RPC and deferred checks: no transaction/item lock inversion.
11. Metadata/item status writer versus purchase mutation: expected versions detect change.
12. Audit failure and client retry: no partial state or duplicate create.

Use `lock_timeout`/`statement_timeout` in the harness. Assert final amounts, links, status, versions, audit count, and absence of raw class-40 application conflicts.

### 7.3 Vitest / E2E and commands

Vitest covers schemas, remainder/aggregation, explicit status predicates, error mapping, action routing, result validation, stable UUID, uncertain-outcome receipt retention, mode/flag visibility, no-op/replay, and desktop/mobile combined dialogs.

E2E covers applicant create, mixed receipt, manager attachment, approval with wallet, combined confirmation, stale conflict, edit→reapproval, deletion, self-decision denial, restricted group/Tier 7/password gate, and flag-off legacy parity.

Run repository gates:

```bash
npm run lint
npm run typecheck
npx vitest run
npx supabase db reset --local
npx supabase db lint --local
npx supabase test db --local
bash scripts/test-subsidy-status-concurrency.sh
bash scripts/test-subsidy-purchase-concurrency.sh
npm run db:types
git diff --exit-code lib/database.types.ts
npm run build
E2E_PORT=3100 npm run e2e
```

**Build/E2E must use local Supabase values from `supabase status --output env`.** Map its API/anon/service keys to the application’s expected variable names without printing secrets. Reject nonlocal URLs. Do not source `.env.local`; ensure any automatic Next.js loading cannot select remote values by supplying all required local environment overrides.

Run existing wallet, audit, visibility, temporary-password, applicant-write, PR2 and PR4 suites unchanged. Tests requiring storage must use local storage. Report every failed/unrun gate and its blast radius.

## 8. Release and compatibility

**Three stages are required: DB → app → direct-write closure.**

| State | Compatibility |
|---|---|
| Existing app + PR5a DB | Compatible: additive columns/RPCs; ordinary writes receive versions. Flag remains false. |
| PR5b app + PR5a DB | Compatible; UI dormant normally; linked operations use RPCs in local verification. |
| PR5b app + PR5c DB | Final enforced state. |
| Old app rollback after PR5c | Ordinary legacy operation remains; old direct linked maintenance fails closed. Rollback target should be PR5b or newer. |
| PR5b app + pre-PR5a DB | Unsupported; missing columns/RPCs. Prevent deploy ordering. |

PR5a must not replace the existing approval path before the compatible application is deployed.

PR5c closes, for linked purchases only:

- Direct transaction approval fields, including approver/time/rejection reason.
- Direct wallet/content/metadata changes that would bypass expected versions and reapproval.
- Direct purchase revision changes.
- `update_own_subsidy_item` receipt patches for linked items, including same-value patches; keep linked remarks and legacy receipt behavior.

Retain PR4 trusted locked-row protection and reimbursement exception. Do not introduce a caller-controlled trusted-mode GUC.

PR5c must follow verified PR5b deployment. No feature activation occurs in PR5. Do not deploy past the unresolved behavior branches in §9; either obtain decisions or retain their explicit fail-closed restrictions.

### Production read-only checks

Before/after each stage, capture:

- Flag value; counts by ledger mode/status/FY; links by role.
- Transaction/item counts and existing amount/status distributions.
- Budget/ledger totals per protected FY/group and wallet baselines through authorized reads.
- PR5 function catalog definitions, ACLs, owner/search path.
- Version/revision constraints and trigger definitions.
- No new grants, conversions, status changes, or links from migrations.

Example:

```sql
SELECT key, value FROM public.system_config
WHERE key = 'subsidy_linked_ledger_enabled';

SELECT ledger_mode, status, fiscal_year_id, count(*)
FROM public.subsidy_items
GROUP BY 1, 2, 3 ORDER BY 1, 2, 3;

SELECT role, count(*) FROM public.subsidy_item_links GROUP BY role;

SELECT count(*) FILTER (WHERE version < 1) AS invalid_versions,
       count(*) FILTER (WHERE subsidy_purchase_revision < 0) AS invalid_revisions
FROM public.transactions;

SELECT p.oid::regprocedure, p.prosecdef, p.proconfig, p.proacl,
       pg_catalog.pg_get_userbyid(p.proowner)
FROM pg_catalog.pg_proc p
JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname IN (
    'record_subsidy_purchase','link_existing_subsidy_purchase',
    'update_linked_purchase','delete_linked_purchase','decide_linked_purchase'
  );
```

Inspect deployed action errors and application version. Distinguish normal user activity from migration effects. No production test writes, even rolled-back writes, count as read-only verification.

## 9. Open questions

These are user-owned policy decisions. Recommendations are proposals, not approvals. Implement the settled contract above; retain the stated blocking behavior until each applicable question is answered.

### Q1. 返金済みの購入を修正・削除する場合

| 選択肢 | メリット | デメリット | 推奨 |
|---|---|---|---|
| A. 元の返金済み取引を保持し、訂正・返金取引で調整する | 実際のお金の動きと監査履歴を保持できる | 訂正用の操作・表示を追加設計する必要がある | **推奨**。PR5では修正・削除を停止し、訂正手順を別途合意する |
| B. 元取引を直接修正して受付中へ戻す | 操作が短く、既存フォームに近い | 支払済みの金額や財布残高が変わり、再返金の誤操作につながる | 非推奨。採用には返金履歴保全と二重返金防止の追加仕様が必要 |

Unanswered: `refunded` content edits/deletion return consult. Reimbursement itself remains available.

### Q2. 審査通過前の品目へ、会計が既存経費を紐付けるか

| 選択肢 | メリット | デメリット | 推奨 |
|---|---|---|---|
| A. PR5は審査通過後だけ紐付ける | 通常購入と条件が一致し、申請途中の品目を誤って実績扱いしにくい | 先に経費申請した場合、審査通過まで紐付けを待つ | **推奨** |
| B. 受付中・受付済・申請中も会計/adminが確認後に紐付ける | 過去の経費を早い段階で整理できる | 却下・申請額変更・削除時の表示と操作を追加で説明する必要がある | 必要性が高ければ採用。購入は通常経費として維持し、領収書確認への進行は審査通過後に限定 |

The design’s transaction-side matrix permits prelinking, while its named create/main-flow contract requires approved items (`subsidy-ledger-design.md:329–336`, `:360–362`). This inconsistency requires an explicit user answer. Unanswered: no new pre-approval links.

### Q3. 却下された購入の再申請

| 選択肢 | メリット | デメリット | 推奨 |
|---|---|---|---|
| A. 同じ経費申請を修正し、受付中へ戻す。本人は自分の申請のみ | 領収書・内訳・却下履歴を追いやすく、重複申請を減らせる | 本人の編集権限を現在の受付中限定から拡張する必要がある | **推奨**。採用時は理由履歴を監査に残し、再承認を必須にする |
| B. 却下行を履歴として残し、新しい経費申請を作る | 現在の本人編集条件を保ちやすい | 同じ領収書の再登録や重複申請に注意が必要 | 現行権限を優先する場合の選択肢 |

Unanswered: rejected purchase cannot be edited back into an active application through PR5. Accounting/admin may soft-delete it under the normal unlocked-state rules.

### Q4. 比例計算した支援金額の端数

| 選択肢 | メリット | デメリット | 推奨 |
|---|---|---|---|
| A. 1円未満切り捨て | 見込み額を過大に表示しにくい | 支援課の計算方式と差が出る可能性がある | **暫定推奨**。支援課の方式を確認して確定 |
| B. 四捨五入 | 一般的で説明しやすい | 切り捨て運用の場合に1円差が出る | 支援課が採用している場合 |
| C. 支援課の確定額だけ入力し、自動見込み額を出さない | 実際の受領額との誤解を避けられる | 入金前の予測が難しい | 自動見込み額が不要な場合 |

The formula is already settled; rounding is explicitly unresolved (`subsidy-ledger-design.md:38`). PR5 displays purchase/request/approved amounts without publishing a rounded expected grant. PR7 owns implementation after the answer.

## 10. Risks

| Risk | Impact / mitigation |
|---|---|
| Transaction/item lock inversion | Deadlocks and PostgREST retries. Enforce transaction-first ordering, prohibit sibling locks after item locks, run real two-session tests, translate residual class-40 failures. |
| Definer RPC bypasses RLS/guards | Hidden data exposure or unauthorized writes. Recheck actor, visibility, filing right, FY, wallet and receipt ownership inside SQL. |
| Combined confirmation races sibling writes | Receipt-confirmed item could gain pending purchases. Serialize through item locks/revisions and invalidate waiting stale requests. |
| Direct approval remains open | Changes can bypass versions/combined rules. Complete PR5c after compatible app deployment. |
| Linked item receipt RPC bypass | Two receipt sources remain. Close `update_own_subsidy_item` and remove linked item receipt controls. |
| Retry creates duplicate receipt expenses | Stable draft UUID and private successful-create record; retain uploads on uncertain outcome. |
| Allocation-only change lacks transaction conflict signal | Use protected transaction purchase revision and one version bump. |
| Refunded edit rewrites financial history | Block until Q1 correction procedure is approved. |
| Flag activated before downstream lifecycle exists | Incomplete filing/payment flow. Keep false; enable only after PR2/PR5/PR6/PR7 acceptance. |
| Legacy regressions | Additive first stage, mode-aware dispatch, unchanged legacy accounting and ordinary workflows, protected-year baselines. |
| Remote values used in local checks | Tests could target production. Require local status-derived values, URL checks, no `.env.local`. |
| PR6/PR7 miss PR5 revision/locking rules | Future lifecycle races. Treat this shared mutation/locking contract as a dependency of their specifications. |
