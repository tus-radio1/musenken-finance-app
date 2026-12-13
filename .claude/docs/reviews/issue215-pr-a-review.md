# Review: Issue #215 PR A (commit 897eb70) vs origin/develop

Worktree: `/home/yuulis/musenken-finance-app-issue-215`
Scope: app-only 経費申請 subsidy-item checklist (Option A of
`.claude/docs/plans/issue-215-expense-subsidy-link.md`).
Reviewer: general-purpose-opus, read-only (no edits, no DB writes).

## Verdict

**fix-first**, but only for a one-line manual fix (M1). The code is shippable: the
classifier matches the RPC item checks in the direction that matters, the new read
returns only the actor's own rows, and submit routing is unchanged. The S items can
land in this PR or a follow-up.

## Checks run

| Check | Result |
|-------|--------|
| `npx tsc --noEmit` | pass |
| `npx eslint` on the 6 changed source files | pass (no output) |
| `npx vitest run` (full suite) | 115 files / 1888 tests pass |
| New tests only (4 files) | 36 pass |
| Playwright `e2e/subsidy-purchase.spec.ts` | **not run**: it writes to the local DB, and this review was read-only. Run it before merge. |
| Status-display test untouched | confirmed (no diff under `tests/lib/status-display*`) |
| Weakened or skipped tests | none. One existing test was renamed and gained an assertion (`tests/lib/subsidy-purchase-data.test.ts:16`). |

## What was verified as correct

- **Classifier vs RPC** (`lib/expense-subsidy-items.ts:59-74` vs
  `supabase/migrations/20261208140000_subsidy_pr5_purchase_rpcs.sql`):
  - `ledger_mode != 'linked'` and `status != 'approved'` map to
    `subsidy_purchase_assert_items_allocatable` (:807-830).
  - `filing_locked` and `receipt_submitted` map to `subsidy_purchase_item_frozen` (:676-698).
  - `receipt_received` maps to `subsidy_transition_consult_required` (:797-802).
  - Group mismatch maps to :819-826.
  - `can_file_into_group` maps to `group_not_fileable`.
  - Past FY is covered by the read filter, which uses the same `fiscal_years.is_current`
    flag as `subsidy_purchase_year_is_current` (:567-577). Admins lose their own
    past-year items in this list, which is intended (UI stricter than RPC, safe direction).
  - `paid` is excluded by `SUBSIDY_ACTIVE_STATUSES`.
  - Not modelled: the "received grant" freeze. An approved item cannot carry a
    received grant because of PR7's transition guard
    (`20261208180000_subsidy_pr7_grants.sql:1406`), and the RPC re-checks it anyway.
  - No case was found where the UI offers a link the RPC rejects, apart from races,
    which the RPC catches with `subsidy_status_conflict`.
  - Pre-approval items stay blocked (`not_yet_approved`), so PR B is not pre-empted.
- **Linkable items vs submit lookup**: linkable checklist items (approved, linked,
  unlocked, current FY, own, not deleted, group not null) are a subset of
  `readEligiblePurchaseItems`. `transaction-form.tsx:320` therefore always finds them
  in `availableItems` for `expected_items`. Both reads run in one `Promise.all`.
- **FY / timezone**: there is no client-side date math. The FY boundary is the DB
  `is_current` flag, and the RPC uses the same flag. `subsidy_items.fiscal_year_id` is
  `NOT NULL` with a single FK, and `fiscal_years` is readable by all, so `!inner` drops
  nothing unexpectedly, including in the manager context.
- **Data exposure**: `readApplicantExpenseSubsidyItems` filters
  `applicant_id = auth.profileId` under RLS and maps rows explicitly, so the embed is
  stripped. Manager context and Tier 7 return `expenseItems: []`
  (`purchase-search-actions.ts:33-40`).
- **Controlled group Select** (`transaction-form.tsx:447`, `defaultValue` → `value`):
  - Radix Select 2.x shows the placeholder for `value=""`.
  - Edit, income and dashboard-FAB forms keep their initial value.
  - `form.reset()` after submit now also clears the visible trigger. This is an
    improvement.
  - The 「先に内訳を削除してください」 guard still blocks a manual group change while
    allocations exist.
  - Auto-select goes through `form.setValue` and only runs when no group is set.
- **Amount 0 = blank**:
  - Checking an item adds `allocated_amount: 0`, which renders as `""`.
  - Submit is blocked by `purchaseAllocationsSchema`, because `purchaseYenSchema` is
    `min(1)` (`transaction-form.tsx:299`).
  - The RPC also rejects 0 (`subsidy_purchase_is_yen(..., false)`).
  - Negative and fractional amounts are rejected by both.
- **Totals**: reuses `allocationTotal` / `purchaseRemainder`. The over-allocation alert
  uses `role="alert"`. The server-side zod check and the RPC check stay in place.
- **Other forms**:
  - The checklist is hidden for `initialData` (edit) and for `purchasePreset`
    (「購入を記録」), and for income.
  - When the checklist is shown, the old `SubsidyAllocationFields` path is suppressed.
  - The old path remains reachable for linked edits and presets.
- **Accessibility**:
  - The checklist uses `fieldset` + `legend`.
  - Each checkbox has a `label htmlFor` on a Radix button.
  - Each disabled box points `aria-describedby` at its reason text.
  - Each amount input has a per-item `aria-label`.
- **Manual flag sentences**: the corrected sentences are accurate (flag on since
  2026-12-10). The sentence about the insert trigger setting `ledger_mode='linked'` was
  checked against `20261208100000_subsidy_pr4_link_foundation.sql:776-787`. The one
  exception is M1.

## Findings

### M (must fix before merge)

**M1 — the manual contradicts itself about the flag.**
`docs/manual/project-status/features.md:249` now reads
「**本番の `subsidy_linked_ledger_enabled` は `false` を維持します（2026-12-10 に有効化済み）。** 新規入口は非表示です。」
The sentence says "kept false" and "already enabled" at once, and it still says in the
present tense that the new entry points are hidden.

Fix: use the same pattern as the other historical entries in this PR, e.g.
「**本番の `subsidy_linked_ledger_enabled` は `false` のままでした（当時の記録。2026-12-10 に有効化済み）。** 当時は新規入口を表示していませんでした。」

### S (should)

**S1 — a failed checklist read takes down `/applications`.**
`app/(authenticated)/applications/page.tsx:73-75` adds a second throwing read to the
page render. If `readApplicantExpenseSubsidyItems` fails, for example because of a
PostgREST embed or schema-cache problem with `fiscal_years!inner`, the whole page
errors for every member while the flag is on. That is a large blast radius for a
supplementary panel, and the form refetches on open anyway.

Fix: degrade to an empty list. The client refetch then shows the existing toast.

```ts
readApplicantExpenseSubsidyItems(auth).catch((error) => { reportError(error, "expense checklist"); return []; })
```

**S2 — a checked item with a blank amount gives no inline cue.**
`components/transaction/subsidy-link-checklist.tsx:64-66`: the amount input is not
marked as required. A user who ticks an item and submits only gets the generic toast
「購入内訳の金額・数量を確認してください」 (`transaction-form.tsx:299-300`). The toast
does not say which item is incomplete.

Fix:
- Add `required aria-required="true"` to the input.
- Set `aria-invalid={row.allocated_amount < 1}` once a submit has been attempted, or
  always while the value is blank.
- Show a short per-row hint, e.g. 「実際に支払った金額を入力してください」.
- Optionally name the item in the toast.

**S3 — form-level tests listed in the plan are missing.**
The plan (Testing section, Vitest) lists these, and none were added:
- a blank amount blocks submit;
- submitting with checked items calls `recordSubsidyPurchase` with matching
  `expected_items`;
- submitting with no checked items calls `createTransaction`;
- income, flag off and Tier 7 hide the panel.

The only coverage is the Playwright happy path, plus the component harness in
`tests/components/subsidy-link-checklist.test.ts`, which does not involve
`transaction-form.tsx`.

Fix, choose one:
- Extract the submit guard at `transaction-form.tsx:299` into a pure helper (e.g.
  `purchaseAllocationsSubmittable(allocations, amount)` in `lib/subsidy-purchase.ts`)
  and unit-test blank, zero and over-allocation cases.
- Add one Playwright assertion that submitting with a blank 内訳金額 keeps the dialog
  open and writes no transaction.

### N (nit)

**N1 — needless checklist reads on edit forms.**
`components/transaction-form.tsx:198` and `purchase-search-actions.ts:38`: every form
open, including row edits, now also runs `readApplicantExpenseSubsidyItems`, although
the checklist is only used when `!initialData && !purchasePreset`.

Fix: pass a `includeChecklist` argument, or skip the call when it will not be shown.

**N2 — the manager query adds an unused join.**
`lib/subsidy-purchase-data.ts:10` adds the `fiscal_years!inner(is_current)` embed for
the manager query too, where it is unused. It is harmless, because the FK is
`NOT NULL` and `fiscal_years` is readable by all.

Fix: add the embed only in the applicant branch.

**N3 — misleading test name.**
`tests/components/subsidy-link-checklist.test.ts:69`: "keeps a checked item uncheckable"
reads as "cannot be unchecked", the opposite of what it tests.

Fix: rename it to "lets a checked item be unchecked and does not change an already
chosen group".

**N4 — the manual omits one reason and one entry point.**
- `docs/manual/project-status/features.md:255` lists five reasons. It omits
  「この会計グループには経費を申請できません」 (`group_not_fileable`).
- Neither the manual nor `by-screen.md` mentions that the dashboard mobile FAB
  (`components/mobile-new-transaction-fab.tsx`) shows the same checklist, because it
  is the same new-expense form.

Fix: add both to the manual.

**N5 — inactive groups get a slightly wrong reason.**
`lib/expense-subsidy-items.ts:71`: `fileableGroupIds` comes from the form's
`categories`, and `selectVisibleTeams` drops inactive groups. `can_file_into_group`
does not drop them. Items in an inactive group are therefore shown as
「経費を申請できません」, although the RPC would accept them. The UI is stricter
(safe direction), so this is acceptable.

Fix: optionally add a comment noting the intentional difference.

**N6 — reads run for Tier 7, which never sees the form.**
`app/(authenticated)/applications/page.tsx:73-75` runs both reads for Tier 7 even though
the form is not rendered for Tier 7. This follows the pre-existing pattern, and the
reads return only the user's own data.

Fix: gate the reads on `!access.isTier7`.

**N7 — the totals markup is not a valid description list.**
`components/transaction/subsidy-link-checklist.tsx:84-88`: `<dl>` contains `<div>`
children without `<dt>`/`<dd>`. This is copied from `SubsidyAllocationFields`.

Fix: use `<dt>`/`<dd>` pairs or a plain `<div>`.
