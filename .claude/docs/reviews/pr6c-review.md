# PR6c review (commits 646b939 DB, 107faaa app; diff f745cca..107faaa)

Reviewer: general-purpose-opus (Claude only, read-only). Inputs: full diff,
spec `.claude/docs/plans/subsidy-pr6-spec.md` (§3.4, §7, §10, §11), design
`.claude/docs/plans/subsidy-ledger-design.md` §8, reviews `pr6a-review.md`
(S1, S2, N1) and `pr6b-review.md` (F1, T1, N1, N5, N6, N8), migrations
`20261208150000_*`, `20261208160000_*`, and live catalog reads on the local DB
(at `20261208170000`). No tests run, no writes.

## Verdict

**Ship** (DB and app), with one pre-merge action: get the user's explicit OK
for the S1 design deviation (blocking soft delete instead of design §8's "an
item with links is soft-deleted and its purchases remain") and record it in
spec §7. No code blocker. Production impact at deploy is nil (flag `'false'`,
0 links, 0 linked items); every finding below matters only once the flag is
enabled.

## 1. Re-created functions vs live definitions

| Function | Result |
|---|---|
| `set_subsidy_status` | CRLF-normalised diff against 6a M:598-1062 (`CREATE` -> `CREATE OR REPLACE`): the **only** change is `_rpc.partial_purchase_confirmed` = `v_partial_confirmed` for `p_to = 'receipt_submitted'` (else raw param) plus the new `partial_purchase_confirmed_input`. Signature, defaults, definer, `search_path = ''`, owner postgres, `REVOKE ... FROM PUBLIC, anon, service_role`, `GRANT ... TO authenticated` identical; one overload (asserted in the migration and pgTAP; live catalog confirms ACL `{postgres, authenticated}`). |
| `soft_delete_subsidy_item` | Body equals the live definition produced by `20261204180000` (Tier 7 guard injected, duplicated password check kept verbatim) plus `v_item record` and the locked read + active-link refusal. Definer, `search_path ''`, owner postgres preserved; ACL restated (PUBLIC/anon revoked, authenticated granted). `service_role` keeps its pre-existing default-privilege EXECUTE (unchanged; it fails `is_accounting_or_admin()` anyway). Return contract unchanged (NULL for missing/already-deleted). |

## 2. Guard correctness and bypasses

- **Trigger order** (BEFORE UPDATE, alphabetical): `a_guard_subsidy_items_status_write` -> `guard_subsidy_items_filing_freeze` -> `guard_subsidy_items_ledger_mode` -> **`guard_subsidy_items_linked_content`** -> `guard_subsidy_items_purchase_revision` -> `guard_subsidy_items_write` -> `reject_claimed_subsidy_receipt` -> `zz_subsidy_items_version`. None of the later triggers rewrites the four guarded columns or `deleted_at`, so the check cannot be undone after it passes. Filed items report `subsidy_item_filing_locked` first (verified by pgTAP and concurrency case 9a).
- **Role detection** `current_user IN ('authenticated','anon')`: same pattern as PR2c/PR4 S3-S4. All writers of `subsidy_items` in the catalog: `set_subsidy_status`, `soft_delete_subsidy_item`, `update_own_subsidy_item` (definer, run as postgres) and `private.subsidy_purchase_bump_items` / `private.confirm_linked_item_receipt` (invoker but only called from definer RPCs). No legitimate invoker-path writer of the guarded columns exists, so nothing legitimate is blocked. `delete_group_year_data` refuses on links (23503). Hard DELETE is stopped by the `subsidy_item_links_subsidy_item_id_fkey ON DELETE RESTRICT`.
- **Data API paths**: INSERT cannot create links; UPDATE of group/applicant/FY/requested_amount on a linked item with any link (any role, any tx state) -> 42501; DELETE -> FK. Unchanged values pass (row `IS DISTINCT FROM`, NULL-safe).
- **`update_own_subsidy_item`** (definer) bypasses the guard, but it can only change these columns in 受付中, and classifier O6 refuses `-> pending` whenever `purchase_link_count > 0` (counts every purchase link, incl. rejected/deleted). So today no linked item with purchase links can be edited through it. Grant links are not counted by O6 (see N2).
- **S2 closed**: in 領収書受領済 the requested amount is frozen for Data API callers, purchases are frozen (`assert_items_mutable` refuses C, correction refuses C, PR5c blocks direct tx writes), so the partial state at C -> S equals the one acknowledged at entry. Only trusted writers (service role / SQL) could still change it, which is by design.
- **"Active link"** = live, non-rejected transaction of either role. Correct for S1: those are exactly the purchases whose RPCs (`decide`, `update`, `delete`, correction) need a visible item.
- **Concurrency**: soft delete locks the item, then reads links in a new statement; link writers lock items `FOR UPDATE` and re-check visibility (`deleted_at IS NULL`) in a new statement (`subsidy_purchase_lock_items`). Either order resolves safely. The Data API trigger path behaves the same (plpgsql statement snapshot after the row lock). No transaction lock is taken after an item lock.

## 3. S1: block soft delete vs widen the correction RPC

Recovery paths with the block (verified against live RPCs): pending/approved purchase -> `delete_linked_purchase` (privileged, reason for confirmed) or `update_linked_purchase` re-allocation; refunded -> admin correction (unlink); item in C -> move back to 審査通過 first; filed item -> never deletable (unchanged). Applicant withdrawal of a funded item -> 未執行 (designed path). No data is stranded and no needed operation is made impossible.

| | Block (implemented) | Widen correction |
|---|---|---|
| Covers | refunded **and** pending/approved purchases and grants | refunded only; pending/approved purchases on a deleted item would still be undecidable unless every PR5 RPC is widened too |
| Size / risk | ~15 lines, one invariant ("purchase RPCs never need a deleted item"), asserted in migration | changes an admin-only definer RPC and RLS-hidden item handling; UI cannot show deleted items |
| Design fit | **deviates** from design §8 / spec §7 ("an item with links is soft-deleted and its purchases remain") | matches design wording |
| UX | more steps to delete; 会計 needs an admin when a refunded purchase is linked | delete always works |

**Recommendation: keep the block.** It is the stronger and simpler fix and matches option 2 of the 6a review (broadened to all active links). Record the decision with the user and update spec §7 (row `soft_delete_subsidy_item`) and §3.4 (delete clause, `subsidy_item_has_active_links`).

## 4. Compatibility

- 6b app + 6c DB: guarded edits are refused early by 6b for purchase links and mapped by `getSubsidyItemGuardMessage` for the DB key; the new delete key falls back to the generic delete error; `set_subsidy_status` contract unchanged; audit display reads `_rpc` loosely (extra key harmless). OK.
- 6c app + 6b DB (Vercel ships before the migration is approved): new key mapping and grant-link counting are inert. OK.
- Migration preconditions vs prod (flag `'false'`, 0 links): both DO blocks pass; the "no soft-deleted linked item with active links" assertion is vacuous with 0 links. Additive objects only (`CREATE FUNCTION`, `CREATE TRIGGER`), no data change.

## 5. Security of `private.subsidy_item_has_active_links`

Definer, `search_path ''`, owner postgres, EXECUTE to authenticated/service_role (needed because the guard is invoker). `private` is not in the PostgREST schemas (`supabase/config.toml`: `public`, `graphql_public`), so it is not an API-reachable oracle; it returns only a boolean, and the same fact is visible to readers of the item through link RLS anyway. Same pattern as `subsidy_item_has_links`. No issue; the service_role grant is unnecessary (guard returns early for it) but harmless.

## 6. App follow-ups and tests

- F1 fixed: `invalid_count - pending_count` (pending is a subset of invalid in `subsidy_linked_receipt_evidence`), clamped at 0; tested.
- 6b N1 fixed: in-flight ref, `!canExecute` re-check, `uncertain` blocks re-execution until reload; network error on execute -> uncertain. Conflict handling now ignores the generation counter (closing + refreshing on any conflict is correct).
- N5 fixed: client lock counts purchase + grant links, unknown details fail closed; server reader counts links of every tx state, matching `subsidy_item_has_links`.
- N6 fixed (see nit N1 for a residual edge). N8 fixed (labels 会計グループ).
- Refactor (`lib/subsidy-status-request.ts`, `lib/subsidy-correction-form.ts`) is behaviour-preserving: amount/reason/filing/same-request gates are line-for-line equivalent.
- Tests: no assertion removed or loosened. pgTAP covers catalog, every guarded column for 会計/admin/applicant, grant-only and rejected-only links, unchanged-value passes, trusted writers, S2, N1 audit, S1 refusals (RPC and Data API) and the correction recovery path. Concurrency script adds 4 races (case 9). E2E adds dialog double-click and conflict tests (closes 6b T1 partly).

## 7. Findings

### Blocker

None.

### Should-fix

- **SF1. Unapproved deviation from design §8 / spec §7** —
  `supabase/migrations/20261208170000_subsidy_pr6_linked_item_guards.sql:113-117,163-173`
  vs spec `:672` ("Linked unfiled items with links may still be soft-deleted (design §8)").
  Failure scenario: none technical; a binding design decision is reversed
  without the user's say. Fix: ask the user (recommend "block"), then update
  spec §7/§3.4 (and design §8 note) before merging.
- **SF2. The delete-lock message steers users to delete real expenses** —
  `lib/subsidy-status.ts:173` (also `docs/manual/business-flows/flows.md` item 8,
  `docs/manual/project-status/features.md`). 「先に購入を削除するか…」: for an
  approved purchase, `delete_linked_purchase` soft-deletes the transaction, so
  the money actually spent disappears from the ledger. When the purchase was
  real and the item is simply not going to be subsidised, the designed path is
  未執行 (purchases stay as group expenses). Fix: e.g. 「有効な購入が紐付いている申請は削除できません。支援金の対象外にする場合は『未執行』にしてください。誤って紐付けた購入は、購入の削除または管理者による紐付けの訂正で外してから削除してください」.
  Also mentions only 購入 although a live grant (PR7) blocks too.

### Nits

- **N1.** `app/(authenticated)/subsidies/manage/_components/linked-item-detail.tsx:28-31`: `partialPurchaseConfirmed` alone yields 「一部購入（確認済み）」. The snapshot stores the raw acknowledgement for V/U -> S skips (`COALESCE(p_partial_purchase_confirmed, false)`), which the RPC accepts even when the purchase is not partial, so a full purchase could be labelled partial. Use `partialPurchase && partialPurchaseConfirmed` (or store `partial AND ack` in the snapshot later).
- **N2 (PR7 carry-over).** `update_own_subsidy_item` (definer) is not covered by the guard; it is safe only because O6 counts purchase links. O6 ignores grant links, so once grants exist an item with only a rejected grant could reach 受付中 and its applicant could change group/amount. PR7: count all links in O6 or add a `subsidy_item_has_links` check to `update_own_subsidy_item`.
- **N3.** An item whose only purchase links are rejected/deleted can still be soft-deleted (pgTAP item 07). Afterwards the rejected purchase can no longer be deleted (`delete_linked_purchase` needs a visible item). Harmless history; worth one line in the manual.
- **N4.** `lib/audit-log-display.ts:102`: with the N1 change, C -> S history now shows 「一部購入を確認」 although the acknowledgement was given at V -> C (shown there too). Consider showing it only when `partial_purchase_confirmed_input === true`, or wording it 「一部購入（受領済で確認済み）」.
- **N5.** pgTAP: fixture item 11 is unused; the applicant case uses `throws_ok(..., NULL, ...)` and could assert `subsidy_item_linked_content_locked`; no test for the pending-purchase recovery path (delete purchase, then soft delete). No concurrency case for soft delete vs link creation (reasoned safe above).
- **N6.** `components/subsidy/correct-allocation-dialog.tsx` `start()` clears `uncertain` on reopen without a reload; a re-execution then uses the stale prop version and gets a conflict. Safe; optional to keep `uncertain` until `router.refresh()` delivers a new version.
- **N7.** `has_active_links` EXECUTE for `service_role` is unnecessary (guard returns early). Harmless.
