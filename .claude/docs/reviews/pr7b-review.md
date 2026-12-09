# PR7 7b review — commit 79f7932 (`feat/subsidy-pr7b-app`)

Date: 2026-12-09. Scope: `git diff 6a464b1 79f7932` (35 files, +4077/-26). Static review
against `.claude/docs/plans/subsidy-pr7-spec.md` (Q1 = A, PR5 Q4 = C) and the released
contract `supabase/migrations/20261208180000_subsidy_pr7_grants.sql`. No DB, build or E2E
commands were run. The five changed Vitest files were run:
`npx vitest run tests/lib/subsidy-grant.test.ts tests/lib/subsidy-grant-data.test.ts tests/actions/subsidy-grant-actions.test.ts tests/components/subsidy-grant-display.test.ts tests/lib/subsidy-status-linked.test.ts`
→ 5 files, 75 tests passed.

## Verdict

**Fix-first (minor). No blockers.** One should-fix (S1) is a small, contained change in the
create dialog and is the only path found that can produce a duplicate grant record; fix it
before merge. S2 (wording and manuals for 修正中 on partial installments) can be done in the
same pass or tracked before PR8. Everything else is nit-level. The feature remains dormant
in production (flag `'false'`, no linked items), and no change alters legacy (non-linked)
behaviour.

What was checked and is correct:

- **Authorization.** Every server action calls `resolveAuthWithRoles()` server-side and
  refuses Tier 7, non-会計/admin, and non-admin void before any RPC
  (`app/(authenticated)/subsidies/grant-actions.ts:41-49`, `:153`). All reads and writes
  use the caller's client (`auth.context.supabase`); there is no service-role use. The
  manage page reads grants only after `readAllSubsidies` has passed its manager check
  (`app/(authenticated)/subsidies/manage/page.tsx:73-76`, `lib/subsidies-data.ts:11`).
  The DB enforces the same permissions again (`private.subsidy_grant_actor`). Applicants
  receive no grant figures.
- **DB contract.** Argument names and types match all five signatures. The create action
  never sends `p_reason`, which the engine requires to be NULL. Confirm omits a blank
  reason. Every error key and SQLSTATE in `GRANT_ERRORS` matches the migration, including
  the keys outside the spec table (`subsidy_receipt_not_owned`,
  `subsidy_item_filing_locked`, `subsidy_grant_received_immutable`) and the reused PR5
  helper keys. A key is accepted only when its SQLSTATE also matches
  (`lib/subsidy-grant.ts:254-262`). An unknown failure, or a malformed result of a real
  write, is marked uncertain (`grant-actions.ts:68`, `:73`, `:82`). The decoder checks
  operation, transaction ID, dry-run mode, and the shape of applied and complete-existing
  results (`lib/subsidy-grant.ts:181-201`). `club_burden` is optional on items, so the
  decoder accepts what the 7a engine returns (migration `:464`).
- **Replay discipline.** A replayed create is used only for its `transaction_id`.
  「続けて入金を確認」 always re-reads the grant, and the read must show it still pending
  (`grant-entry-dialog.tsx:141-155`, `lib/subsidy-grant.ts:685-692`). After any applied
  change, every grant control on the page stays disabled until fresh props arrive
  (`client-page.tsx:224-233`, `lib/subsidy-grant.ts:677-679`). The create payload key
  excludes expected versions, matching the DB request record (migration `:428`, `:630`).
- **Preview discipline.** Every confirm, cancel, void and complete call goes through a
  DB dry-run. The preview key covers every input. Any input change invalidates the
  preview. Execution needs a fresh, executable preview with no blockers and the required
  reason and acknowledgement (`lib/subsidy-grant.ts:635-670`). Execution is single-flight
  through a ref (`use-grant-operation.ts:226`, `:254`). A conflict refreshes the page and
  is never retried automatically. Completion checkboxes start unchecked
  (`lib/subsidy-grant.ts:622-624`). The void acknowledgement text matches the spec
  exactly (`lib/subsidy-grant.ts:567`; spec §5.5). Wallet default: exactly one active bank
  account is preselected, bank accounts are listed first, otherwise the user must choose
  (`lib/subsidy-grant.ts:368-373`). Changing the group clears the allocations, and a new
  row starts empty.
- **Q4 = C.** No expected-grant field, formula or prefill exists anywhere; a repo-wide
  grep for 受領見込み finds only the required negative notice and comments. The manuals
  remove the proportional formula (`docs/manual/business-flows/flows.md:268`).
- **Legacy compatibility.** Each change to a legacy component returns early only when
  `subsidy_link.role === "grant"` (`lib/roles/permissions.ts:345`,
  `components/applications-table.tsx:278-279,369-370`,
  `components/approval-actions.tsx:139`). The status hint changes only the linked branch.
  The warning text falls back to the old mapping when `preview.linked` is null. With no
  linked items, `readItemGrantSummaries` makes no query, and candidate and wallet reads
  run only when the flag is on.

## Findings

### S1 — should — A thrown create request does not freeze the draft, and an idempotency conflict silently issues a new UUID

Evidence:

- `components/subsidy/grant-entry-dialog.tsx:127-128`. When the server-action call itself
  throws (network failure, timeout, server deployment mismatch), the `catch` block only
  sets the uncertain message. It does not set `attempt.uncertainKey`, so `frozen` stays
  false and the form remains editable. (The uncertain path for a *returned* result at
  `:111-114` is correct.)
- `components/subsidy/grant-entry-dialog.tsx:116-119`. When the RPC returns
  `subsidy_grant_idempotency_conflict`, the dialog rotates to a new UUID automatically.

Combined failure: the first create commits, but the response is lost (thrown). The user
edits a field and resubmits with the same UUID and a different payload, and receives
`idempotency_conflict` (migration `:630-631`). The dialog now holds a fresh UUID, so the
next click registers a **second** grant for the same payment. That is exactly the
"duplicate payment after uncertain network response" risk in spec §12. Spec §8.3 also
requires a *deliberate* user action before a new UUID is used. Without the catch-path
bug, an idempotency conflict cannot occur in normal use, so when it does occur it nearly
always means the earlier send committed.

Impact is bounded but real. The duplicate is a pending grant: it is not counted as income
until someone confirms it, and it can be cancelled. The 7a replay itself is correct.

Fix:

1. Hoist `key` out of the `try` block. In the `catch`, call
   `setAttempt({ transactionId: attempt.transactionId, uncertainKey: key })` whenever the
   request may have been sent (that is, once `createSubsidyGrant` was invoked).
2. On `subsidy_grant_idempotency_conflict`, do not rotate the UUID. Freeze the draft the
   same way, show 「この登録番号の入金がすでに登録されている可能性があります。最新の状態を読み込み、入金履歴を確認してください」,
   and leave 「新しい入金として入力し直す」 (`startOver`, `:136-139`) as the only way to
   obtain a new UUID.
3. Add a Vitest case for the pure helper, or extract the failure-to-attempt transition
   into `lib/subsidy-grant.ts` and test it: a thrown send and an idempotency conflict both
   freeze the draft, and neither changes the UUID.

### S2 — should — 修正中 and its help text appear on normal partial installments; the wording and the manuals describe only the "moved back from 受領済" case

Evidence: `correctionInProgress` is `receivedTotal > 0 && status !== "paid"`
(`lib/subsidy-grant-data.ts:251`, `lib/subsidy-grant.ts:591`). Spec §3.5 and §8.2 define
it the same way, so the badge itself follows the spec literally (the implementer flagged
this as a deviation). However, after an ordinary 「分割入金として確認」, an item that has
never been paid shows 修正中 together with

- `components/subsidy/grant-history.tsx:87` 「…受領済に戻すには「記録済みの入金で受領を完了」を使います。」
- `app/(authenticated)/subsidies/manage/_components/linked-status-preview.tsx:64` (same phrasing).

The manuals document 修正中 only for moves back from 受領済
(`docs/manual/business-flows/flows.md:461`), and the installment step (`flows.md:457`,
item 2) does not mention it. 会計 will see a "correction" badge during routine
installments with no explanation.

Fix (within the spec): change the help text to wording that holds in both cases, e.g.
「入金記録は保持されています。追加の入金がない場合は「記録済みの入金で受領を完了」で受領を完了します。」.
In `flows.md:457` (item 2), add that after a split confirmation the item shows 修正中 until
it is completed. Separately, ask the spec owner before PR8 whether installments should get
a distinct badge (e.g. 一部入金済). Do not change the badge rule unilaterally in 7b,
because 7a's `correction_in_progress` uses the same definition.

### N1 — nit — Ordinary transaction server actions refuse purchase links but not grant links

`app/actions.ts:472-478`, `:601-607` and `:913-919` look up only `role = 'purchase'`. The
UI hides every affordance for grant rows, and the DB already blocks core-field changes
(PR4 T4/T6), approval changes (T5), physical deletion of locked rows (T6), and any change
to a received grant (7a `guard_received_subsidy_grant`). Until 7c, however, a direct
server-action call can still change `financial_account_id`, `description` or `remarks`
of a **pending** grant. Spec §9 deliberately places the API closure in 7c, and no grant
exists in production, so this is defense in depth only. Fix: change the three lookups to
`.in("role", ["purchase", "grant"])`, returning `subsidy_grant_rpc_required_for_write`
for grants.

### N2 — nit — Manual says only 取消 resolves a pending grant before a status change

`docs/manual/business-flows/flows.md:461` 「先に入金を取消します」 and
`docs/manual/business-flows/by-screen.md:374` 「入金を取消するまで状況を変えられません」. Spec
§6.1 and the UI message (`linked-status-preview.tsx:59`) say 確認または取消. Fix: use
「先に入金を確認または取消します」 in both manuals.

### N3 — nit — A stale overpayment acknowledgement surfaces as the generic 「入力データが不正です」

`grant-confirm-dialog.tsx:55`, `:72` and migration `:975-978`. In practice this cannot be
reached (see deviation 7). If it ever occurs, the user cannot tell what to do. Fix: in
`handleFailure`, or in the dialog, treat `subsidy_invalid_input` with
`overpayment_confirmed: true` as 「確認内容が変わりました。確認し直してください」, reset
`ackPrompted` and `acknowledged`, and drop the preview.

### N4 — nit — The grant result decoder is strict at the top level

`lib/subsidy-grant.ts:139`, `:151` (`z.strictObject`). This is intentional and tested
(`tests/lib/subsidy-grant.test.ts:96-104`), and spec §10.3 asks for strict decoders.
Consequence: an additive key in a later migration would turn every successful real write
into "uncertain", blocking the UI but never corrupting data. That is acceptable while the
result carries `schema_version`; keep it in mind for 7c and PR8 and bump `schema_version`
for any shape change.

### N5 — nit — Evidence uploaded for a definitively failed create stays in storage

`grant-entry-dialog.tsx:100` retains the upload immediately and never discards it. Spec
§6.6 *permits* cleanup only after an unambiguous failure; it does not require it. The
result is orphaned files, not lost evidence. Optional fix: on a definite failure (not
uncertain), on a file change, or on close without a successful create, call
`discardReceiptUpload(path)`; it re-checks references and claims, so it is safe.

### N6 — nit — Wallet option label can read 「銀行口座（口座）」

`grant-entry-dialog.tsx:260` appends 「（口座）」 for `type === "bank"`. The seeded bank
wallet is already named 銀行口座
(`supabase/migrations/20260612120000_add_club_wide_ledger.sql:30`). Fix: append the
suffix only when the name does not already contain 口座, or use 「（銀行）」.

### N7 — nit — Candidates are not filtered by `can_file_into_group`

`lib/subsidy-grant-data.ts:301-321`. Spec §8.2 lists "readable/filable". A 会計 who can
read an item in a team group they cannot file into would see it and get
`subsidy_group_filing_denied` on create. The message is clear, so nothing is harmed.
Optional fix: filter the candidates through the same group-filing predicate the purchase
candidate reader uses, if one exists.

## Deviation judgments

| # | Implementer deviation | Judgment |
|---|---|---|
| 1 | Applicant screens show no grant figures | **Accept.** Stricter than §8.4, which only forbids an apparently complete total when transactions are hidden. Manuals state it consistently (`by-role.md`, `by-screen.md`, `visibility-policy.md`). |
| 2 | Evidence uploaded during a failed create is not cleaned up | **Accept** (spec §6.6 says "may"). Orphan storage only; see N5. |
| 3 | Complete-existing is single-item | **Accept.** The RPC supports sets, but spec §8 does not require a multi-select UI. The single-item set satisfies "all listed items are explicitly selected". |
| 4 | 確認取消 detected from audit logs | **Accept.** Matches §8.2 ("derived from audited operation/history rather than a new approval enum"). 会計 can read `audit_logs` (`20261025110000_audit_logs_select_accounting.sql`). An unreadable audit falls back to 「取消済み」 (`lib/subsidy-grant-data.ts:141`) and never affects totals. |
| 5 | Unavailable grant data fails closed | **Accept.** Required by §8.4. A hidden contributing transaction or invalid received history sets `available:false` (`lib/subsidy-grant-data.ts:228-241`). Totals are hidden, controls and complete-existing are disabled, and the status hint becomes consult for every target (`client-page.tsx:256`). |
| 6 | 修正中 shown during partial installments | **Accept the rule** (spec-literal §3.5 and §8.2, same as the 7a engine). **Fix the wording and the manuals** (S2), and raise the badge question for PR8. |
| 7 | Overpayment checkbox can cause `subsidy_invalid_input` if left checked after inputs change | **Accept; not reachable in practice.** The engine computes overpayment from DB state only: `v_has_amount_overpay` and `v_has_purchase_overpay` do not depend on completions or reason (migration `:940-941`). Any concurrent change that could remove the overpayment bumps item versions and fails the expected-state check first (`:824-826`, before `:975`). The ack is sent only after the DB has reported an overpayment (`grant-confirm-dialog.tsx:55`). Polish in N3. |

## Test assessment

- **Replaced assertion** (`tests/lib/subsidy-status-linked.test.ts:182-215`): **justified,
  not weakened.** The old test expected a blanket consult for any grant link (PR6 O1).
  Spec §6.1 ("Rejected grant history only → no blanket O1 block; apply ordinary rules and
  all-link O6") and §6.2 (N2) replace that rule. The new tests cover all three cases:
  - history-only: only 受付中 becomes consult, mirroring the purchase-link case;
  - pending grant: keeps the old blanket matrix;
  - received money: blocks 未執行 and status-only 受領済, and limits returns from 受領済
    to V/C/S (`"cccfc...c."`), exactly as in the §6.1 table.

  A paid item without received history stays fully consult. The base matrix is unchanged.
- **Vitest (new, 75 tests across 5 files, all passing).** Meaningful coverage of:
  - decoder strictness, mismatch rejection, and replay/dry-run versions never usable;
  - SQLSTATE-matched error mapping, request-schema bounds, and no-prefill drafts;
  - the create key matching the DB payload, preview-key invalidation for every input,
    the execute gate, and completions defaulting to false;
  - RLS-hidden or invalid history becoming unavailable rather than zero, and read errors
    throwing;
  - server-action permissions (applicant, Tier 7, 会計 void denied, admin void allowed),
    exact argument mapping, revalidation only on applied results, and uncertain marking;
  - grant history rendering, Q4 = C text, and audit labels.
- **E2E (`e2e/subsidy-grant.spec.ts`, 14 scenarios mapped 1:1 to spec §10.4).**
  Meaningful. They assert DB state after UI actions: income, approval state, links kept,
  new UUID on replacement, item status, and filing lock retained. They also cover the
  double-click guard, the admin-only void path through the RPC as 会計, and an applicant
  calling the RPCs directly. The suite flips the global flag but runs with `workers: 1` and
  restores and asserts `'false'` in `afterAll`.
- **Gaps** (not blockers):
  1. The client-side create failure handling is untested: thrown send, idempotency
     conflict, and frozen resend (see S1).
  2. `useGrantOperation` has no unit test: generation-based stale-response drop, uncertain
     lockout, and conflict → `onConflict` without retry.
  3. Spec §10.3 "cancellation success followed by failed replacement" is not tested.
     E2E 6 covers only the success path; the dialog keeps the 取消 success state
     (`grant-cancel-dialog.tsx:225-234`), but nothing asserts it when the replacement
     create fails.
  4. No test asserts that cancel and void never call receipt cleanup. The code has no
     such call, so this is a regression guard only.
  5. Desktop/mobile parity is covered only by E2E 14 (confirm and cancel); void and
     complete on mobile are not exercised.
