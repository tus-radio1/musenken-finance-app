# PR6b review (commit 79612d7 vs eacca0e)

Reviewer: general-purpose-opus (Claude only, read-only). Inputs: full app diff,
migration `20261208160000_subsidy_pr6_lifecycle.sql`, live private helper
definitions from the local DB (`subsidy_purchase_result`,
`*_current_allocations`, `*_parse_allocations`, `*_parse_expected`,
`*_check_expected`, `*_assert_items_*`, `*_lock_items`), spec §6-§9.3/§11,
6a review S1-S3. No tests were run (another process owns lint/typecheck/vitest).

## Verdict

**Ship** 6b to production ahead of 6c. No blocker. The should-fix items below
only matter once linked items exist (flag `'false'`, 0 linked rows in prod), so
they can land in a follow-up before the flag is enabled.

## 1. RPC contract (S3)

| Contract | Decoder | Result |
|---|---|---|
| Linked classifier warnings (M:443-468): `linked_purchases_preserved`, `partial_purchase`, `filing_lock_set`, `filing_snapshot_recorded`, `filing_lock_retained`, `linked_purchases_counted_as_group_expense`, `linked_pending_purchases_remain`, `reopen_item` | `SUBSIDY_STATUS_WARNINGS` | All present, all have Japanese text. S3 is fixed. |
| Blocker fields: `reason`, `approved_amount`, `partial_purchase_confirmed`, `null` (+ legacy `receipt_url`, `actual_amount`) | `SUBSIDY_STATUS_BLOCKER_FIELDS` | Match. |
| Blocker / raise codes incl. `subsidy_purchase_confirmation_incomplete`, `subsidy_purchase_partial_confirmation_required` (22023) | `STATUS_ERROR_MESSAGES` + `EXPECTED_SQLSTATES` | Mapped with the right SQLSTATE. |
| `effects.filing_snapshot` | optional enum `none`/`created` | OK. |
| `linked` object (13 keys, M:496-510) | `linkedEvidenceSchema` (non-strict) | All 13 keys typed; `live_purchase_count` is not returned, correctly absent. |
| Correction result = `subsidy_purchase_result` (10 keys) + `dry_run`, `applied`, `self_involved`, `preview` | `correctionResultSchema` (strict) | Exact key set; preview allocations match `current_allocations` / `parse_allocations` (5 keys, nullable extras); item warnings enum matches M:1229-1235. |
| Correction raise keys (`subsidy_transition_consult_required`, `subsidy_item_not_found`, `subsidy_status_conflict`, `subsidy_linked_feature_disabled`, `subsidy_purchase_locked`, ...) | `PURCHASE_ERROR_MESSAGES` | All mapped; both conflict keys trigger close + refresh. |
| Filing snapshot (M:532-587) | `snapshotSchema` (non-strict) | OK; a future `schema_version` fails closed as an error state. |

Request parameters: `p_partial_purchase_confirmed` is sent only for linked items
targeting C/S and only when `true` (`makeRequest`), so legacy calls never send
it (RPC M:688 would 22023). The action passes `undefined` otherwise (key
dropped, SQL default NULL). The result identity check (`id`, `to`) is new and
sound. Status dialog keeps the PR2 generation/`sameRequest` discipline; the
partial checkbox invalidates the preview; the filing checkbox resets on every
dry-run and gates execution. The dialog is keyed by item id/version/target, so
acknowledgement state cannot leak between items.

UI hint `getLinkedSubsidyStatusTargetRestriction` mirrors classifier order
O1, O2, O4, O5, O6, S-row exactly; O3 and evidence-dependent skips are left to
the dry-run. Unknown link facts -> `consult` (fail closed).

## 2. Security / authorization

- `correctLinkedPurchaseAllocation`: `isAdmin(access)` (Tier 7 excluded, tested)
  before Zod parse and RPC; RPC re-checks admin. User-scoped client.
- `fetchCorrectionCandidates`: admin + UUID check, flag read server-side via the
  existing fail-closed `isSubsidyPurchaseEnabled`; user-scoped reads.
- Filing history: read with the user client; RLS limits it to 会計/admin
  (non-Tier-7), and `/subsidies/manage` data is only loaded for
  `canManageSubsidies` (= admin/会計), so policy and page audience coincide.
  Applicants get only `FiledBadge` from their own item row.
- Filing receipts open through `getReceiptViewUrl` (existing route with
  transaction visibility check); snapshot paths are never signed directly.
- Service-role use is limited to the existing receipt cleanup and flag read.
- `updateSubsidyItem` early guard reads links through the user client; link RLS
  makes every link of a readable item visible, so managers see the true count.

## 3. Flag-off production behaviour

No linked items -> `readLinkedData` returns `{}` without queries; no
correction button (`canCorrectLinkedPurchase` needs `subsidy_link.role =
purchase`); legacy status dialog request is byte-identical; legacy notes under
the select are unchanged; `updateSubsidyItem` selects 5 more columns that exist
since PR4/6a; 0 filing-locked rows (6a precondition) so no legacy edit is newly
refused. Visible change for current users: only the expander's new
`aria-label`. Receipt cleanup adds one empty-table page read (grant verified
locally: `service_role` SELECT = t, `authenticated` INSERT = f).

## 4. Receipt retention

Fails closed: a filings read error returns "referenced". Comparison is
`receiptObjectName(stored) === path`; stored values are already in
`receipt_reference_name` form, and any name `receiptObjectName` rejects could
never be the `path` being deleted (that path also comes from
`receiptObjectName`). The DB claim (M:1387-1391, under SHARE lock) remains the
authoritative second gate. Regression tests cover zero filings, unrelated
filings, referenced path, read error.

## 5. Tests

- Changed assertion (`購入・提出・入金処理` -> `支援課からの入金処理`) follows the
  spec §6 wording change and still asserts a specific phrase: not a weakening.
- New Vitest suites are meaningful (decoder fail-closed cases, every warning
  has text, SQLSTATE-bound error keys, matrix hint, action payloads, revalidate
  only on applied non-noop, uncertain on malformed committed result, lock
  guards, retention).
- E2E: `workers: 1`, flag restored in `afterAll` with an assertion, inner
  toggles in `finally`. Covers V->C with acknowledgement, C->S with filing
  confirmation + snapshot row, 備考-only edit, S->V keeps lock and freezes
  purchases, linked U keeps tx and budget, admin unlink-all with self warning,
  会計 sees no correction, flag-off add hidden, legacy parity.
- Gaps (see T1).

## 6. Findings

### Blocker

None.

### Should-fix (before enabling the flag; not deploy-blocking)

- **F1. Evidence panel double-counts pending purchases as "確認できない購入"**
  `app/(authenticated)/subsidies/manage/_components/linked-status-preview.tsx:34-36`.
  `invalid_count` (M:175-184) counts every live non-rejected purchase that is
  not confirmed+valid, so it includes all `pending` ones. With one unapproved
  purchase the dialog shows 「未承認の購入 1件」 and 「確認できない購入 1件
  （領収書・金額を確認してください）」, sending 会計 to check a receipt that is fine.
  Fix: show `invalid_count - pending_count` (guard >= 0) for the second line,
  or reword it to cover both.
- **T1. Dialog-level tests named in spec §9.3 are missing.** No unit test for
  the status dialog's linked branch (partial checkbox -> invalidation, filing
  checkbox reset per dry-run, double submit) or for `CorrectAllocationDialog`
  (add-item flow builds `expected_items` from the candidate, conflict -> close
  + refresh, stale preview after input change). E2E covers the happy paths and
  reason invalidation only; the add path and conflict refresh have no test.
- **Carry-over from 6a (still open, track before flag):** S1 (correction cannot
  reach a soft-deleted item; the dialog now shows 「購入情報を取得できません」 or
  RPC P0002 - blocked but unexplained), S2 (needs 6c `requested_amount`
  guard), N1 (audit records raw `partial_purchase_confirmed`).

### Nits

- **N1.** `components/subsidy/correct-allocation-dialog.tsx:148-149`: double
  execute is guarded only by React state; two clicks in one frame send two
  RPCs. Data is safe (second gets `subsidy_purchase_conflict`) but the user sees
  a success and an error toast. Add an in-flight ref like the status dialog.
  The `uncertain` flag is also ignored (message already says reload; fine).
- **N2.** Same file :135: candidate fetch has no staleness guard across
  close/reopen. Harmless (same transaction), cosmetic.
- **N3.** `lib/subsidy-filing-data.ts:208`: `readPurchaseLinks` puts every
  purchase id of the year into one `.in()` (not chunked, unlike the other two
  readers). Several hundred linked purchases could exceed URL limits and turn
  the whole detail section into an error state. Chunk by `IN_CHUNK`.
- **N4.** `client-page.tsx:191`: `hasGrantLinks` counts all grant links,
  classifier O1 counts only live non-rejected grants -> hint over-restricts
  (disables options) for dead grants. PR7 concern.
- **N5.** `client-page.tsx:195`: the edit lock considers purchase links only;
  6c (spec §3.4) and the server guard use links of any role. Server is
  authoritative; align when grants arrive.
- **N6.** `linked-item-detail.tsx:40`: label 「一部購入（確認済み）」 keys off
  `partialPurchase`, not `partialPurchaseConfirmed`.
- **N7.** Status dialog text duplication: `:289` li + warning
  `linked_purchases_preserved` render the identical sentence; C->S shows
  `filing_lock_set`/`filing_snapshot_recorded` warnings, the warning box in
  `LinkedStatusPreview` and the checkbox with the same message; S->V shows two
  phrasings of the retained lock. Same pattern as PR2 legacy, but now three
  times. Consider suppressing warnings that the linked panel already renders.
- **N8.** Terminology: dialog notice says 「会計区分」 (`manage-edit-dialog.tsx:212`,
  matches the field label), error key text says 「会計グループ・申請額・申請者・年度」.
  Pick one term.
- **N9.** `linked_lifecycle_not_available`'s new text is paid-specific but the
  classifier also uses it for O1 (grants). Unreachable until PR7.
- **N10.** `correction-actions.ts:28` reads all approved linked items then
  filters by group in JS; could filter in the query. Minor.

## 7. Japanese UI text

Natural and consistent overall: 「提出済（ロック）」 (manager) vs 「提出済」
(applicant) is intentional; correction dialog wording (「支援金対象外の金額」,
「外す（品目名）」, 「すべての紐付けを外します。」) reads well. Only N7/N8 above.
