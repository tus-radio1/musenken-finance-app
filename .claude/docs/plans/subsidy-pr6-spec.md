# Subsidy PR6 — Receipt check, filing lock + snapshot, linked 未執行, refunded-purchase correction: implementation specification

Date: 2026-12-08. Issue: #90, design §12 item 6, plus the user decision of
2026-12-08 (correction RPC).
Destination: `.claude/docs/plans/subsidy-pr6-spec.md`.
Status: implementation contract, subject only to the user decisions in §10.
No code, migration or test was written or run while preparing this
specification (read-only source inspection on branch `feat/subsidy-pr6-spec`
at `8a1121b`). A read-only Codex (gpt-6.1-sol) review found three defects
(snapshot visibility, service-role grant for retention, concurrency
expectations); all are fixed below
(`.claude/logs/codex/20261208T045608Z-pr6-spec-review.md`).

## User decisions (binding inputs)

- **Design §0 / 2026-12-03**: 未執行 removes the item from the subsidy
  framework only; the purchase stays an expense of the original group (decision
  5). After 領収書受領済, adding a forgotten receipt requires moving back to
  審査通過, warn-class (Q9). Moving back from 受領済 keeps the payment (Q8).
- **PR2 (2026-12-07)**: Q1 = A' (only S → D is allowed into/out of 受領済 for
  legacy items), Q3 = A (会計 current FY only; admin past FY with reason).
- **PR5 (2026-12-08)**: Q1 = A (a `refunded` purchase is never edited or
  deleted in place), Q2 = A (link only to 審査通過 items), Q3 = B (rejected
  purchase stays history), Q4 = C (no automatic expected grant).
- **PR5 Q1 reading (2026-12-08)**: the *first* attachment of an unlinked
  `refunded` expense is allowed (UI warning + checkbox); later allocation
  changes are blocked.
- **PR6 correction (2026-12-08, "Q1 = A")**: build an admin-only, audited
  correction RPC that unlinks / re-allocates a refunded linked purchase. Reason
  required. Allowed only while the item is not filing-locked and has no
  confirmed grant. It is a precondition for enabling
  `system_config.subsidy_linked_ledger_enabled`, which stays `'false'` in PR6.
- **PR6 (user, 2026-12-08, binding)**: Q1 = A (no additional receipt filing
  after 領収書提出済 in PR6; a forgotten purchase stays an ordinary group
  expense and any extra submission to 支援課 is handled outside the app),
  Q2 = B (an admin MAY correct a purchase they created or an item they applied
  for; reason required and the audit marks it — there is normally only one
  admin), Q3 = A (a linked item with purchases cannot move back to 受付中;
  moving back to 受付済/申請中 etc. stays warn-class).
- **PR6c S1 (user, 2026-12-08, binding)**: A — block soft-delete of a linked
  item while it has active links (any role; transaction live and not rejected);
  recovery: 未執行 for real purchases, delete/re-allocate mis-linked
  pending/approved purchases, admin correction for refunded ones.

## 1. Scope

### 1.1 Authoritative PR6 definition and differences

Design §12 item 6: "Receipt check, submission and 未執行 on the new model:
preconditions, `filing_locked` and snapshot, receipt retention." PR2 spec §7
lists the extension points PR6 must implement inside `set_subsidy_status`
(linked non-payment transitions; confirmed/pending purchase checks and
partial-purchase confirmation; transactions-then-items locking; irreversible
`filing_locked` with snapshots; linked 未執行 with no-confirmed-grant rules;
submitted history and locks preserved on backward moves). PR5 §1 assigns PR6
"general linked-item status transitions; receipt-stage prerequisites outside
combined approval; filing lock activation, submission snapshot, snapshot
receipt retention; linked 未執行 and reopening".

Differences between the design documents and the scope handed over:

| # | Difference | Resolution in this spec |
|---|---|---|
| D1 | The design's PR6 includes **receipt retention** for snapshot receipt paths (design §8 "Receipt retention"); the hand-over scope did not list it. | Included (§3.3, §6). |
| D2 | The correction RPC is not in the design; it comes from the 2026-12-08 user decision. | Included (§5). |
| D3 | Design §7 classes "審査通過 → 受付中 with purchases kept" as **warn**, with item group/amount edits blocked and applicant delete turned into a soft delete. | This spec blocks a linked item **with purchase links** from moving to 受付中 (consult) instead of rebuilding the applicant edit/delete paths. User decision §10 Q3. |
| D4 | Design §7 says skips into receipt stages are "warn; consult if unmet". | For linked items, skips from pre-approval states (受付中/受付済/申請中/却下/申請拒否) into 領収書受領済/領収書提出済 are always consult: purchases can only be linked at 審査通過 (PR5 Q2 = A), so such a skip has no legitimate path. Skips from 審査通過/未執行 follow the design (warn when evidence holds, consult otherwise). |
| D5 | Design §7 "other cross-branch moves: warn if consistent with grant/submission; consult otherwise" is not specific. | A filing-locked item moving to 受付中/受付済/申請中/却下/申請拒否 is consult (it was already submitted to 支援課). |
| D6 | The user's correction rule names only "filing-locked" and "confirmed grant" as blockers. | The RPC also refuses when an affected item is in 領収書受領済 (move it back to 審査通過 first), the same rule PR5 applies to every purchase change (`subsidy_purchase_assert_items_mutable`). It also refuses on any live, non-rejected grant link (not only a confirmed one) until PR7 defines pending grants; no grant can exist before PR7, so this changes nothing today. |
| D7 | Design §7 lists S → D as allow "via grant RPC". | PR7. In PR6 every linked transition into or out of 受領済 stays consult (`linked_lifecycle_not_available`). |

### 1.2 In scope

1. Linked-item status transitions through the existing `set_subsidy_status`
   (one status writer, as PR2 §7 requires), with a linked classifier,
   purchase-evidence preconditions, partial-purchase confirmation and
   transactions-first locking.
2. Filing (entry into 領収書提出済): set `filing_locked = true` and append an
   immutable filing snapshot in the same DB transaction.
3. Freezing a filed item's content (item columns) for every writer.
4. Linked 未執行 and reopening; ledger treatment unchanged (already PR4).
5. `correct_linked_purchase_allocation`: admin-only correction of a refunded
   linked purchase (unlink all, remove some, re-allocate), with dry-run.
6. Receipt retention for snapshot receipt paths.
7. Closing remaining direct item-content writes on linked items with
   purchase links (PR6c).
8. App: status dialog for linked items, linked item detail (purchases,
   filings), correction dialog, read-only filed items, error mapping, manuals.

### 1.3 Non-goals (deferred)

| Owner | Deferred work |
|---|---|
| PR7 | `create_subsidy_grant` / `confirm_subsidy_grant`; any linked transition into or out of 受領済; pending-grant semantics; 受領見込み display; post-payment correction (修正中). |
| PR8 | Conversion of legacy items (`convert_subsidy_to_linked`), inventory, preview. |
| Later (only if §10 Q1 = B) | Purchase-level filing locks so new receipts can be added to a filed item. |
| Not planned | Correction of non-refunded purchases (existing PR5 RPCs already cover them: owner/会計 edit or delete, then refile). Changing 算定額 after filing (consult). Legacy-item filing locks or snapshots (PR2: legacy filing never sets the lock). |
| Separate issue | Ledger total / cumulative wallet defects (design §4). |

PR6 must not enable the feature flag, convert items, create grants, or change
any legacy accounting formula or the legacy transition matrix.

### 1.4 Flag contract

`subsidy_linked_ledger_enabled` stays `'false'` in every PR6 stage.

- Linked status transitions and filing work regardless of the flag. They are
  maintenance of existing linked items, like PR5 `decide_linked_purchase`;
  gating them would strand items after a rollback of the flag.
- `correct_linked_purchase_allocation` may remove pairs regardless of the
  flag; adding a new (item, transaction) pair requires the flag
  (`subsidy_linked_feature_disabled`), mirroring PR5 `update_linked_purchase`.
- Every new UI control renders only for `ledger_mode = 'linked'` rows. Linked
  rows can exist only after the flag was on, so with the production flag off
  and 0 linked items nothing new is exposed. The "add a new item" part of the
  correction dialog is shown only when the server-side flag read
  (`isSubsidyPurchaseEnabled`, fail closed) is true.
- Local tests seed linked fixtures through trusted SQL and set the local flag
  true only where link creation is tested, then restore `'false'` (PR5 §1).

## 2. Current-state findings

| Finding | Evidence |
|---|---|
| `set_subsidy_status` locks only the item, then classifies with `private.classify_subsidy_status`; every distinct linked transition returns consult with `linked_lifecycle_not_available`. | `supabase/migrations/20261208120000_subsidy_pr2_status_rpc.sql:99–100`, `:146–149`, `:298–301` |
| The legacy classifier appends `legacy_ledger_recalculated` to every real change regardless of mode. | same file `:187–191` |
| PR2's result never returns transaction data; the app decoder pins `schema_version` 1, a closed warning enum and a closed blocker `field` enum. | same file `:217–235`; `lib/subsidy-status.ts:5–59` |
| `filing_locked` exists, is never cleared (S5), cannot be set through the Data API (S1/S3), and nothing sets it yet. | `20261208100000_subsidy_pr4_link_foundation.sql:17–21`, `:784–815` |
| PR4 freezes core columns/deletion of a linked transaction when any linked item is filing-locked, paid or has a received grant (T6); after that only `approved → refunded` may change approval (T7). It takes `FOR SHARE` on linked items in id order. | same file `:341–396`, `:422–525` |
| PR5 treats an item as frozen when `filing_locked`, `paid`, `receipt_submitted`, or a received grant exists, and blocks purchase changes on 領収書受領済 items with consult ("move back first"). | `20261208140000_subsidy_pr5_purchase_rpcs.sql:676–698`, `:781–803` |
| The combined receipt check (`approved → receipt_received`) exists only inside `decide_linked_purchase` via `private.confirm_linked_item_receipt`. | same file `:1020–1094` |
| `update_linked_purchase` and `delete_linked_purchase` raise consult for any `refunded` purchase; `link_existing_subsidy_purchase` allows only the first attachment of a refunded expense; empty allocation arrays are refused. | same file `:1615–1618`; `:1314–1484` (refunded + existing links → consult); PR5 spec §4.2 |
| New allocations need a linked, `approved` item in the purchase's group; removing an allocation also requires the item to be `approved` (it is a "changed" pair). | same file `:807–829`, `:1630–1646` |
| PR5c blocks every substantive Data API write to a linked purchase; `update_own_subsidy_item` refuses receipt patches on linked items and lets applicants edit group/amount only in 受付中. | `20261208150000_subsidy_pr5_purchase_write_guards.sql:26–62`, `:123–131` (pending/approved allowlists) |
| Manager item edits are direct Data API UPDATEs (`updateSubsidyItem`), which can change `requested_amount`, `accounting_group_id`, `applicant_id`, `name` and more on linked items; a group change with links fails only at commit (deferred I4, `23514`), and that deferred check locks sibling transactions after the item lock. | `app/(authenticated)/subsidies/manage/actions.ts:110–202`; PR4 migration `:710–760` |
| `soft_delete_subsidy_item` lets 会計/admin soft-delete any item, filed or not. | `20261204120000_temp_password_gate.sql` (`soft_delete_subsidy_item`) |
| Receipt cleanup treats a path as referenced only by `transactions`, `subsidy_items` and DELETE/SOFT_DELETE audit rows (DB claim and TS pre-check). | `20261025122000_receipt_cleanup_claims.sql` (`claim_receipt_cleanup`); `lib/receipt-storage.ts:9–37` |
| `private.audit_row_change()` has a closed table allowlist; adding a table to it means re-creating that function. | PR4 migration `:104–270` |
| The manager UI tells users linked items cannot change status ("PR2では状況変更できません") and blocks linked targets client-side. | `manage/_components/manage-desktop-table.tsx:164–171`, `manage-mobile-card-list.tsx:144–151`; `lib/subsidy-status.ts:17–28` |
| There is no per-item purchase list on `/subsidies/manage`; PR5 added only the attach dialog and the purchase entry. | `app/(authenticated)/subsidies/manage/page.tsx:60–103` |
| Existing pgTAP asserts that linked transitions are blocked (to be replaced, see §7.1). | `supabase/tests/database/subsidy_status_rpc.test.sql:597`, `:615`, `:645` |

## 3. Data model and migrations

| Stage | Migration (adjust upward if another lands first) | Contents |
|---|---|---|
| 6a | `20261208160000_subsidy_pr6_lifecycle.sql` | Filing table, filing-freeze guard, linked classifier and evidence helper, `set_subsidy_status` re-creation with one new parameter, `confirm_linked_item_receipt` refactor (same behaviour), correction RPC, `claim_receipt_cleanup` reference extension, ACLs. |
| 6c | `20261208170000_subsidy_pr6_linked_item_guards.sql` | Data API guard for item content of linked items with purchase links. |

Each migration runs in an explicit transaction. Released migrations are never
edited.

### 3.1 `public.subsidy_item_filings` (6a)

```sql
CREATE TABLE public.subsidy_item_filings (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  subsidy_item_id  uuid NOT NULL REFERENCES public.subsidy_items(id) ON DELETE RESTRICT,
  filing_no        integer NOT NULL CHECK (filing_no > 0),
  item_version     integer NOT NULL CHECK (item_version > 0),  -- item version after the filing UPDATE
  from_status      public.subsidy_status NOT NULL,
  filed_by         uuid NOT NULL REFERENCES public.profiles(id),
  filed_at         timestamptz NOT NULL DEFAULT now(),
  reason           text CHECK (reason IS NULL OR char_length(reason) <= 1000),
  snapshot         jsonb NOT NULL CHECK (jsonb_typeof(snapshot) = 'object'
                                         AND snapshot ->> 'schema_version' = '1'),
  snapshot_sha256  text NOT NULL CHECK (snapshot_sha256 ~ '^[0-9a-f]{64}$'),
  receipt_paths    text[] NOT NULL DEFAULT '{}',
  operation_id     uuid NOT NULL UNIQUE,            -- equals the db_rpc audit row's operation_id
  CONSTRAINT subsidy_item_filings_item_no_key UNIQUE (subsidy_item_id, filing_no)
);
```

- Owner `postgres`. `REVOKE ALL FROM PUBLIC, anon, authenticated,
  service_role`; `GRANT SELECT TO authenticated, service_role`. RLS enabled.
  `service_role` needs SELECT because the server-side receipt cleanup
  (`lib/receipt-storage.ts`, service-role client) pages this table; without
  it the reference check errors, fails closed, and **no** unreferenced receipt
  could ever be deleted again, even with zero filings.
- Policies (pattern of `subsidy_item_links`):
  - `subsidy_item_filings_select`: `public.is_accounting_or_admin() AND NOT
    public.is_tier7()`. **Raw snapshots are manager-only.** The snapshot
    carries full purchase rows (amount, description, receipt path, creator,
    approver, wallet), and item visibility does not imply visibility of every
    linked purchase (Tier 7 reads only own transactions but own items;
    `20261204180000_enforce_read_visibility.sql:293`, `:318`; a member who
    loses a restricted group's role keeps their own item). Exposing snapshots
    through the item applicant would bypass transaction RLS
    (`docs/manual/security/visibility-policy.md:45–49`).
  - Restrictive `visibility_…` (`auth.uid() IS NOT NULL`) and
    `temp_password_gate_…` policies, copied from the links table.
- Applicants see the filed state through the item row only
  (`filing_locked`, status); no applicant read path to snapshots exists in
  PR6.
- Append-only: `BEFORE UPDATE OR DELETE` trigger
  `subsidy_item_filings_immutable` raises `42501 subsidy_filing_immutable` for
  every caller, trusted ones included. `TRUNCATE` is not granted.
- No row-audit trigger (`private.audit_row_change` has a closed allowlist; the
  table is itself the history). Each insert is paired with the `db_rpc` audit
  row of the same `operation_id`.
- `receipt_paths` holds the storage object names (`receipt_reference_name`
  form) of every purchase in the snapshot; it exists so retention checks need
  no JSON traversal.
- Index: the `UNIQUE (subsidy_item_id, filing_no)` index serves per-item reads.

Snapshot shape (`schema_version` 1), built in SQL only from rows locked in the
same transaction:

```json
{
  "schema_version": 1,
  "item": {
    "id": "uuid", "name": "...", "category": "activity", "term": 1,
    "expense_type": "equipment", "income_type": "expense",
    "accounting_group_id": "uuid", "fiscal_year_id": 2026, "applicant_id": "uuid",
    "requested_amount": 12000, "approved_amount": 10000,
    "usage_period": null, "remarks": null,
    "status_before": "receipt_received", "version_before": 7
  },
  "purchases": [{
    "transaction_id": "uuid", "transaction_version": 3,
    "date": "2026-11-20", "fiscal_year_id": 2026, "amount": 15000,
    "description": "[支援金] 測定器", "receipt_url": "actor-uuid/object.jpg",
    "approval_status": "refunded", "approved_by": "uuid", "approved_at": "...",
    "created_by": "uuid", "financial_account_id": "uuid",
    "allocated_amount": 12000, "actual_quantity": 2, "actual_unit_price": 6000,
    "purchase_note": null
  }],
  "totals": {
    "confirmed_purchase_total": 12000,
    "requested_amount": 12000,
    "approved_amount": 10000,
    "partial_purchase": false,
    "partial_purchase_confirmed": false
  },
  "previous_filing_id": null
}
```

- `purchases` = live (`deleted_at IS NULL`) purchase links whose transaction is
  a confirmed expense (`private.subsidy_purchase_is_confirmed`), ordered by
  `transaction_id`. `amount` is the absolute receipt total. Filing requires no
  pending purchase, so nothing else is live except rejected history, which is
  excluded.
- `partial_purchase_confirmed` is the explicit acknowledgement given in this
  call or, for C → S, `true` when the purchase total is below the requested
  amount (it was acknowledged at entry into 領収書受領済, whose audit row holds
  it).
- `snapshot_sha256 = encode(sha256(convert_to(snapshot::text, 'UTF8')), 'hex')`.
- `previous_filing_id` points at the latest earlier filing of the item, if any.

### 3.2 Filing freeze guard on `subsidy_items` (6a)

Function `private.guard_subsidy_items_filing_freeze()`, SECURITY INVOKER,
`search_path = ''`, owner `postgres`, no EXECUTE for API roles. Trigger
`guard_subsidy_items_filing_freeze BEFORE UPDATE ON public.subsidy_items FOR
EACH ROW` (name sorts before `zz_subsidy_items_version`).

Rule, **every caller** (Data API, definer RPCs, service role), like PR4 S5:

```text
IF OLD.filing_locked AND
   (to_jsonb(NEW) - 'status' - 'remarks' - 'version' - 'purchase_revision'
                  - 'updated_at' - 'filing_locked')
   IS DISTINCT FROM
   (to_jsonb(OLD) - same keys)
THEN RAISE '42501' 'subsidy_item_filing_locked'
```

- Frozen: every content column, including `deleted_at` (soft delete of a filed
  item), `accounting_group_id`, `applicant_id`, `fiscal_year_id`,
  `requested_amount`, `approved_amount`, `actual_amount`, `receipt_url`,
  `evidence_url`, `name`, `category`, `term`, `expense_type`, `income_type`,
  `date`, `receipt_date`, `justification`, `usage_period`, `created_at`,
  `ledger_mode`.
- Still writable: `status` (only through `set_subsidy_status` / future PR7
  RPCs, PR2c + S4 already enforce that), `remarks` (G6), and DB-managed
  `version` / `purchase_revision` / `updated_at`. `filing_locked` stays
  one-way through S5.
- Affects zero production rows at deploy (`filing_locked` is false everywhere,
  asserted by the migration), so it ships in 6a and the lock is never set
  without enforcement.

### 3.3 Receipt retention (6a DB, 6b app)

- `claim_receipt_cleanup` is re-created from its live definition with two
  changes: `LOCK TABLE public.transactions, public.subsidy_items,
  public.audit_logs, public.subsidy_item_filings IN SHARE MODE`, and an added
  `OR EXISTS (SELECT 1 FROM public.subsidy_item_filings f, unnest(f.receipt_paths) p(path) WHERE p.path = p_path)`.
  Signature, owner, ACL (service_role only) unchanged.
- `lib/receipt-storage.ts` `isReceiptStillReferenced` also pages
  `subsidy_item_filings` (`id, receipt_paths`, service-role read; the grant in
  §3.1) and fails closed on error (6b). Regression requirement: an
  unreferenced, caller-owned receipt is still deleted (with zero and with
  nonzero filings), and a filed path is kept.
- Filing copies paths from live, frozen transactions, so the snapshot never
  references an already-claimed object; the extra lock serializes filing
  inserts with claims anyway.

### 3.4 Item content guard for linked items with purchase links (6c)

Function `private.guard_subsidy_items_linked_content()`, SECURITY INVOKER,
trigger `guard_subsidy_items_linked_content BEFORE UPDATE`. For
`current_user IN ('authenticated','anon')` only: when `OLD.ledger_mode =
'linked'`, the item has at least one link of any role
(`private.subsidy_item_has_links`), and any of `accounting_group_id`,
`applicant_id`, `fiscal_year_id`, `requested_amount` changes, raise `42501
subsidy_item_linked_content_locked`.

- Delete clause (S1): for the same callers and linked items, when `deleted_at`
  goes from NULL to non-NULL and `private.subsidy_item_has_active_links(OLD.id)`
  holds, raise `42501 subsidy_item_linked_delete_locked`. It applies to any role
  and to both Data API updates and the RPC. A filed item still reports
  `subsidy_item_filing_locked` first (the freeze guard sorts earlier).
- `public.soft_delete_subsidy_item(uuid)` is re-created with the same
  signature, owner and grants. After the existing privilege checks it locks the
  item `FOR UPDATE` and, for an unfiled linked item with active links, raises
  `42501 subsidy_item_linked_delete_locked` before the update. Legacy items and
  linked items without active links are deleted as before.
- Helper `private.subsidy_item_has_active_links(uuid)` (SECURITY DEFINER, empty
  `search_path`, owner `postgres`, executable by the invoker guard only): true
  when the item has a link whose transaction is not soft-deleted and whose
  `approval_status` is not `rejected` (pending, approved and refunded count;
  grant and purchase links alike). Rejected and deleted purchases are history.
- Reason: the PR5/PR6 purchase RPCs refuse a soft-deleted item, so deleting an
  item with an active purchase would strand it (it could never be decided,
  edited, deleted or corrected). Recovery: 未執行 for a real purchase; delete or
  re-allocate a mis-linked pending/approved purchase; admin correction (§5) for
  a refunded one; then the item can be deleted.
- Replaces the late, lock-inverting deferred I4 failure on group changes with
  an early, mapped error (see Risks R4).
- `requested_amount` is the baseline of partial-purchase confirmation; design
  §7 freezes "item group/amount" while links exist.
- Unchanged values in a full-row update pass. Legacy items and linked items
  without links are untouched.

### 3.5 Objects retained

PR4 links, invariants, T1–T8, S1–S7; PR2 version trigger and PR2c status-write
guard; PR5 versions/revisions, purchase RPCs, PR5c guard. None is replaced.
`private.classify_subsidy_status` stays byte-identical (legacy only).

## 4. `set_subsidy_status` extension (6a)

### 4.1 Signature

`DROP FUNCTION public.set_subsidy_status(uuid, public.subsidy_status, integer,
public.subsidy_status, text, integer, boolean)` and create, in the same
migration transaction:

```sql
CREATE FUNCTION public.set_subsidy_status(
  p_id uuid,
  p_expected_from public.subsidy_status,
  p_expected_version integer,
  p_to public.subsidy_status,
  p_reason text DEFAULT NULL,
  p_approved_amount integer DEFAULT NULL,
  p_dry_run boolean DEFAULT false,
  p_partial_purchase_confirmed boolean DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '';
```

- Owner `postgres`; `REVOKE ALL FROM PUBLIC, anon, service_role`; `GRANT
  EXECUTE TO authenticated`. Exactly one overload may exist (an overload with a
  defaulted trailing parameter would make PostgREST's call ambiguous).
- The PR2b/PR5b app calls by name without the new parameter and keeps working.
- `p_partial_purchase_confirmed` must be NULL unless the item is linked and the
  target is `receipt_received` or `receipt_submitted`; otherwise
  `22023 subsidy_invalid_input`.

### 4.2 Dispatch and locking

1. Validate inputs and actor exactly as PR2 (§5 of PR2: auth, password gate,
   active profile, not Tier 7, 会計 or admin).
2. Unlocked read of `ledger_mode` for a live item; missing →
   `P0002 subsidy_item_not_found`.
3. `legacy_virtual` → the PR2 body unchanged (item `FOR UPDATE`, legacy
   classifier). Legacy results stay byte-identical.
4. `linked`:
   1. Discover `T0` = distinct `transaction_id` of all links (both roles) of the
      item (unlocked read).
   2. `PERFORM 1 FROM public.transactions WHERE id = ANY(T0) ORDER BY id FOR
      SHARE` (transactions first, id order).
   3. Lock the item `FOR UPDATE`; re-check it is live and still `linked`.
   4. Re-read the link transaction set `T1` in a new statement; `T1 <> T0` →
      `55000 subsidy_status_conflict`.
   5. `can_file_into_group`, fiscal-year rule (PR2 Q3 = A), then expected
      status/version (`55000 subsidy_status_conflict`), same order as PR2.
   6. Compute evidence (§4.4) and classify with the new
      `private.classify_linked_subsidy_status(...)`.
   7. Dry-run returns; execution writes (§4.6).
5. Wrap the body in a subtransaction block translating `deadlock_detected` /
   `serialization_failure` to `55000 subsidy_status_conflict` (PR5 pattern;
   never surface class 40). Two-session tests must show normal paths never need
   it.

Why `FOR SHARE` on transactions: the filing snapshot and the evidence must not
change between evaluation and commit, also against trusted writers. Purchase
RPCs lock their transaction `FOR UPDATE` before any item and never lock a
sibling transaction after an item, so this order cannot invert (§7.2 proves
it). Dry-run takes the same locks for its short transaction, as PR2 does.

### 4.3 Linked transition matrix

Codes as PR2 §6 (P 受付中, A 受付済, I 申請中, R 却下, X 申請拒否, V 審査通過,
C 領収書受領済, S 領収書提出済, U 未執行, D 受領済). Classes: A allow, W warn,
C consult, F forbidden, N no-op, **L** consult with blocker
`linked_lifecycle_not_available` (PR7), **K** consult with
`subsidy_transition_consult_required`.

Base matrix (item not filing-locked, no grant link):

| From \ To | P | A | I | R | X | V | C | S | U | D |
|---|---|---|---|---|---|---|---|---|---|---|
| P | N | A | W | F | W | W | K | K | W | L |
| A | W | N | A | A | W | W | K | K | W | L |
| I | W | W | N | F | A | A | K | K | W | L |
| R | W | W | W | N | W | W | K | K | W | L |
| X | W | W | W | F | N | W | K | K | W | L |
| V | W¹ | W | W | F | W | N | Aᵉ | Wᵉ | A | L |
| C | W¹ | W | W | F | W | W | N | Aᵉ | A | L |
| S | K² | K² | K² | F | K² | W | W | N | W | L |
| U | W¹ | W | W | F | W | W | Wᵉ | Wᵉ | N | L |
| D | L | L | L | F | L | L | L | L | L | N |

- ᵉ Purchase evidence required (§4.4). For the normal steps V → C and C → S a
  missing precondition keeps the class (A) with `can_execute = false` and
  blockers. For skips (V → S, U → C, U → S) missing evidence turns the class
  into K (mirrors PR2's legacy skip rule).
- ¹ K when the item has any purchase link (live or deleted transaction):
  §10 Q3.
- ² Applies to every filing-locked item (overlay O2), so S rows always get it.

Overlays, evaluated in this order after PR2 precedence steps 1–5 (auth,
existence/filing/FY, expected values, no-op, forbidden non-A → R):

| # | Overlay | Result |
|---|---|---|
| O1 | Item has any grant link whose transaction is live and not `rejected` | every real change → L |
| O2 | `filing_locked` and target ∈ {P, A, I, R, X} | K (R from A included) |
| O3 | `filing_locked`, target V and `p_approved_amount` differs from the stored 算定額 | K (amount already reported) |
| O4 | target or source D | L |
| O5 | Pre-approval source {P, A, I, R, X} and target ∈ {C, S} | K |
| O6 | target P and purchase links exist | K (§10 Q3) |
| O7 | Base matrix and evidence rule | as above |

Reason required (same as PR2): every W, every entry into U, A → R, I → X, and
every past-FY change by admin. Entry into V needs an effective 算定額 (PR2).

Changes against PR2, linked items only: every cell above that is A or W was
"consult / `linked_lifecycle_not_available`" in PR2 and becomes executable. D
rows/columns and non-A → R are unchanged. **The legacy matrix (PR2 §6) does not
change.**

### 4.4 Purchase evidence

New private helper `private.subsidy_linked_receipt_evidence(p_item_id uuid)
RETURNS jsonb` (invoker, owner `postgres`, no API EXECUTE), computed over live
purchase links of the item joined to live transactions:

| Key | Definition |
|---|---|
| `purchase_link_count` | all purchase links of the item, deleted transactions included |
| `confirmed_count` / `confirmed_total` | confirmed expenses (`subsidy_purchase_is_confirmed`), sum of `allocated_amount` (bigint) |
| `pending_count` | `approval_status = 'pending'` |
| `invalid_count` | non-rejected rows that are not a confirmed expense with `amount < 0` and a nonblank receipt |
| `rejected_count` | rejected rows (history; never evidence) |
| `requested_amount`, `approved_amount` | item values |
| `partial_purchase` | `confirmed_total < requested_amount` |

Evidence holds when `confirmed_count > 0`, `pending_count = 0`,
`invalid_count = 0`, and, if `partial_purchase`, the partial acknowledgement is
present. Acknowledgement rule: required for entry into C or S from any source
other than C; for C → S it was given at entry into C (evidence cannot change
while the item is in C: PR5 blocks purchase changes, 6c blocks
`requested_amount`).

`private.confirm_linked_item_receipt` (PR5) is re-created to call this helper;
its behaviour, errors and result shape must stay identical (the PR5 pgTAP suite
runs unchanged).

### 4.5 Result JSON

PR2's schema is kept (`schema_version` 1). Linked results add:

```json
"linked": {
  "purchase_link_count": 2, "confirmed_count": 1, "confirmed_total": 9000,
  "pending_count": 0, "invalid_count": 0, "rejected_count": 1,
  "requested_amount": 12000, "approved_amount": 10000,
  "partial_purchase": true, "partial_acknowledgement_required": true,
  "grant_link_count": 0, "filing_count": 0, "next_filing_no": 1
}
```

and `effects.filing_snapshot` (`"none"` | `"created"`). Legacy results carry
neither key. `effects.transactions` stays `"unchanged"`: no linked transition
writes transactions. Only aggregates are returned (PR2 rule: no transaction
data, receipt paths or personal data).

Linked warning keys, deterministic order; `legacy_*` keys are never emitted for
linked items:

| Key | When |
|---|---|
| `linked_purchases_preserved` | real change and `purchase_link_count > 0` |
| `partial_purchase` | target C/S and `partial_purchase` |
| `filing_lock_set` | target S and lock currently false |
| `filing_snapshot_recorded` | target S |
| `filing_lock_retained` | source item locked, target ≠ S |
| `linked_purchases_counted_as_group_expense` | target U and any live non-rejected purchase |
| `linked_pending_purchases_remain` | target U and `pending_count > 0` |
| `reopen_item` | as PR2 |

Blocker codes: PR2's plus `subsidy_purchase_confirmation_incomplete`
(`field: null`) and `subsidy_purchase_partial_confirmation_required`
(`field: "partial_purchase_confirmed"`). Execution of a blocked result raises
the first blocker's mapped error (PR2 §9).

### 4.6 Execution effects

One item `UPDATE` (one version bump): `status`, optional `approved_amount`
(entry into V, O3 respected), `filing_locked = true` when the target is S,
`updated_at`. Then, when the target is S:

1. `filing_no = coalesce(max(filing_no), 0) + 1` for the item (the item lock
   serializes this).
2. Build the snapshot (§3.1) from the locked rows; insert the filing row with
   `item_version` from `RETURNING`, `from_status`, actor, reason, hash,
   receipt paths and the operation id.

Audit (same transaction; failure rolls back everything): the existing item row
trigger, plus one `db_rpc` row as PR2 §11 with `_rpc` extended by
`ledger_mode`, `evidence` (the `linked` object), `partial_purchase_confirmed`,
`filing_id`, `filing_no`, `snapshot_sha256`. Dry-run, no-op, blocked and
conflict paths write nothing.

Never: create, update, delete or unlink transactions or links; clear
`filing_locked`; change receipts, wallets, groups or amounts other than 算定額 on
entry into V.

### 4.7 Linked 未執行

- V/C → U allow, S → U warn (filing lock and filings kept), reason required;
  blocked by O1 when a grant link exists.
- Links stay as history. PR4 aggregation already counts every linked purchase
  as an ordinary transaction of its group by its own approval state,
  independent of item status, and emits no virtual rows or income for linked
  items (`get_budget_usage` dual mode; PR4 scenario L7). So 未執行 moves no
  ledger or budget number; the purchase becomes the group's own (club-fee)
  expense in presentation only: the badge becomes 「支援金対象外（未執行）」 when
  every linked item of the purchase is U (PR4 §5.3).
- Pending purchases remain pending ordinary expenses; they can still be
  approved, rejected or reimbursed through `decide_linked_purchase` (receipt
  confirmations for a U item fail as `subsidy_purchase_state_invalid`). New or
  changed allocations to a U item stay impossible (PR5 Q2 = A).
- Reopen U → V (warn) reuses the existing purchases; U → C / U → S need
  evidence (§4.3).

## 5. `correct_linked_purchase_allocation` (6a)

### 5.1 Signature

```sql
CREATE FUNCTION public.correct_linked_purchase_allocation(
  p_transaction_id uuid,
  p_expected_tx_version integer,
  p_allocations jsonb,      -- complete intended purchase allocation set; [] = unlink all
  p_expected_items jsonb,   -- exact union of current and proposed item ids
  p_reason text,
  p_dry_run boolean
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '';
```

No SQL defaults, no overloads. Owner `postgres`; `REVOKE ALL FROM PUBLIC,
anon, service_role`; `GRANT EXECUTE TO authenticated`.

Inputs reuse PR5 parsers: allocations in PR5 §4.2 shape (an empty array is
valid here and only here; a non-empty array goes through
`subsidy_purchase_parse_allocations`), `p_expected_items` via
`subsidy_purchase_parse_expected`, reason via
`subsidy_purchase_parse_reason` and then **required** (`22023
subsidy_reason_required`). NULL `p_dry_run` → `22023 subsidy_invalid_input`.

### 5.2 Authorization

1. `private.subsidy_purchase_actor()` (auth, password gate, active profile,
   Tier 7 refused).
2. `is_admin()` required; 会計 alone → `42501
   subsidy_purchase_permission_denied`.
3. `can_file_into_group(tx.accounting_group_id)`.
4. Self-correction is allowed (§10 Q2 = B; there is normally only one admin).
   When the actor is the transaction creator or the applicant of any item in
   the union, the RPC still proceeds, sets `self_involved: true` in the audit
   payload (§5.4 step 4), and the dry-run result returns `self_involved` so the
   UI can show an explicit warning. No `subsidy_correction_self_denied` error
   exists.
5. Past FY: allowed (admin only by construction; reason always required).

### 5.3 Preconditions

| Check | Error |
|---|---|
| Target is live, visible, an expense with at least one current purchase link and no grant link | `P0002 subsidy_purchase_not_found` |
| `approval_status = 'refunded'` | `22023 subsidy_purchase_state_invalid` (other states use the PR5 RPCs) |
| `version = p_expected_tx_version`; item expectations match (PR5 `subsidy_purchase_check_expected`) | `55000 subsidy_purchase_conflict` / `subsidy_status_conflict` |
| No union item is frozen (`subsidy_purchase_item_frozen`: filing-locked, S, D, received grant) | `42501 subsidy_purchase_locked` |
| No union item has a live non-rejected grant link (D6) | `42501 subsidy_purchase_locked` |
| No union item is in 領収書受領済 (move back to 審査通過 first; D6) | `42501 subsidy_transition_consult_required` |
| Added or changed pairs: item linked, 審査通過, same group (`subsidy_purchase_assert_items_allocatable`) | `22023 subsidy_purchase_state_invalid` / `subsidy_invalid_input` |
| Added pairs need the flag | `42501 subsidy_linked_feature_disabled` |
| Removed pairs: item in any non-frozen state except C (removal from 未執行/受付済 etc. is the point of the correction) | — |
| Allocation sum ≤ `abs(amount)` | `22023 subsidy_purchase_allocation_exceeded` |

Identical allocations → `noop: true`, no writes, no audit (both modes).

### 5.4 Locking and effects

Lock order (PR5 §4.4): target transaction `FOR UPDATE` → read current links →
lock the item union `FOR UPDATE ORDER BY id` → re-read links in a new
statement (changed → `55000 subsidy_purchase_conflict`) → checks above.

Execution:

1. `private.subsidy_purchase_apply_allocations` (deletes removed pairs,
   updates changed ones, inserts new ones with `created_by = actor`).
2. One transaction `UPDATE`: `subsidy_purchase_revision + 1`, `updated_at`
   (one version bump). Content, amount, date, receipt, wallet, approval status,
   approver and approval time are never touched.
3. `private.subsidy_purchase_bump_items` for every changed item (one revision
   and version bump each).
4. Semantic audit via `private.subsidy_purchase_audit` (`'transactions'`,
   `UPDATE`) with `_rpc`: `name 'correct_linked_purchase_allocation'`,
   `reason`, `correction: true`, `allocations_before/after`,
   `affected_item_ids`, `items_before/after`, `self_involved` (boolean, see
   §5.2 step 4), per-item
   `confirmed_total_before/after`. Row triggers on links/transactions/items fire
   as usual. Any audit failure rolls back everything.

With an empty set the transaction becomes an ordinary unlinked refunded
expense: PR5c and PR4 guards stop applying (no links), deferred invariants
return early, and the ledger total is unchanged (the transaction was always
counted once). The subsidy badge disappears.

Exceptions: deadlock/serialization → `55000 subsidy_purchase_conflict`; cast
failures → `22023 subsidy_invalid_input` (PR5 pattern).

### 5.5 Result

PR5 result shape (`schema_version` 1, `operation
'correct_linked_purchase_allocation'`, `transaction_id`,
`transaction_version`, `approval_status`, `items`, `noop`, `replayed: false`,
receipt URLs unchanged) plus `dry_run`, `applied`, `self_involved` (§5.2 step
4), and `preview`:

```json
"preview": {
  "allocations_before": [...], "allocations_after": [...],
  "unallocated_before": 3000, "unallocated_after": 15000,
  "items": [{"id": "uuid", "status": "approved", "confirmed_total_before": 12000,
             "confirmed_total_after": 0, "warnings": ["item_without_confirmed_purchase"]}]
}
```

Dry-run takes the same locks, writes nothing and returns the projected
`transaction_version` (`+1` unless noop). Item warning keys:
`item_without_confirmed_purchase`, `item_now_below_requested_amount`.

## 6. Errors (new keys; all others reuse PR2 §10 / PR5 §4.6 verbatim)

| SQLSTATE | Key | Japanese message |
|---|---|---|
| `42501` | `subsidy_item_filing_locked` | 支援課へ提出済みの申請内容は変更・削除できません（備考を除く） |
| `42501` | `subsidy_item_linked_content_locked` | 購入が紐付いている申請の会計グループ・申請額・申請者・年度は変更できません |
| `42501` | `subsidy_item_linked_delete_locked` | 購入や入金が紐付いている申請は削除できません。実際に支出した購入は「未執行」にしてください。誤って紐付けた購入の場合だけ、購入を削除するか、管理者に紐付けの訂正を依頼してください |
| `42501` | `subsidy_filing_immutable` | 提出記録は変更・削除できません |

`linked_lifecycle_not_available` keeps its key; its Japanese text becomes
「受領済への変更・受領済からの変更は、支援課からの入金処理の対応後に利用できます」.
Mapping lives in `lib/subsidy-status.ts` and `lib/subsidy-purchase.ts`; unknown
errors keep the generic messages and server-side logging.

## 7. Interaction with existing guards

| Guard / rule | PR6 interaction |
|---|---|
| PR2c `a_guard_subsidy_items_status_write`, PR4 S4 | Unchanged; linked status still moves only through `set_subsidy_status`. |
| PR4 S1/S3/S5 | Unchanged; `set_subsidy_status` (owner) is the only writer that sets `filing_locked`, never clears it. |
| PR4 T6/T7 | Become live for filed items: core purchase columns and deletion freeze, only `approved → refunded` stays. No change to the functions. |
| PR5 `subsidy_purchase_item_frozen` / `assert_items_mutable` | Unchanged; they already read `filing_locked`. A filed item moved back to V keeps its purchases frozen and accepts no new links (§10 Q1). |
| PR5 combined confirmation | Unchanged behaviour; shares the evidence helper. |
| PR5c purchase direct-write guard | Unchanged; the correction RPC runs as owner. |
| `update_own_subsidy_item` | Unchanged. A filed item can never be 受付中 (O2), and the freeze guard binds this definer RPC as well; applicants keep 備考 edits in 審査通過. |
| `soft_delete_subsidy_item` | Unchanged code; the freeze guard refuses `deleted_at` on filed items (`subsidy_item_filing_locked`). Linked unfiled items with active links can no longer be soft-deleted (`subsidy_item_linked_delete_locked`, §3.4, user decision S1 = A). |
| Manager `updateSubsidyItem` | Filed items: only 備考 (6a guard). Linked items with purchase links: group/申請額/申請者/年度 refused from 6c. |
| Receipt cleanup | Filing paths count as references (§3.3). |
| Deferred PR4 invariants | Unchanged; the correction relies on I3/I4/I6. |

## 8. Application changes (6b)

| File / area | Change |
|---|---|
| `lib/subsidy-status.ts` | Linked restriction helper mirroring §4.3 for UI hints (inputs: from, to, mode, `filingLocked`, `hasPurchaseLinks`, `hasGrantLinks`); new warning keys, blocker field `partial_purchase_confirmed`, optional `linked` result object and `effects.filing_snapshot`; new error keys. Malformed results still fail closed. |
| `lib/validations.ts` | Status action schema: optional `partialPurchaseConfirmed: boolean`. |
| `app/(authenticated)/subsidies/manage/actions.ts` | Pass `p_partial_purchase_confirmed`; map `subsidy_item_filing_locked` / `subsidy_item_linked_content_locked` in `updateSubsidyItem` and `deleteSubsidyItem`. |
| `manage/_components/status-change-dialog.tsx` | For linked items: evidence panel (確認済み購入額, 未承認件数, 申請額, 算定額), 一部購入 checkbox when required, filing preview (「提出すると、この品目の購入内容は変更できなくなります」), 未執行 explanation (「購入は班の支出として残ります」), lock-retained notice. Input changes invalidate the preview (PR2 rule). |
| `manage-desktop-table.tsx`, `manage-mobile-card-list.tsx` | Remove the PR2 linked note; use the new helper; 「提出済（ロック）」 badge; expander for linked items. |
| New `manage/_components/linked-item-detail.tsx` | Purchases of the item (RLS read, date/amount/allocation/approval, unavailable endpoint handling from PR5), filing history for 会計/admin only (filing no, date, actor, totals, purchases; receipts through the existing receipt route that checks the transaction's visibility; snapshot paths are never signed directly), admin 「紐付けを訂正」 on refunded purchases. |
| New `lib/subsidy-filing-data.ts` | `readItemFilings(auth, itemIds)` (RLS, manager-only by policy, paged, fail closed; a read error is an error state, never "no filings") and a purchase-by-item reader reusing `readPurchaseLinks` conventions. |
| New `components/subsidy/correct-allocation-dialog.tsx` + action `correctLinkedPurchaseAllocation` (in `subsidies/purchase-actions.ts`) | Admin-only; complete allocation editor that permits removing every row; "add item" only when the flag is true; dry-run preview (before/after, unallocated remainder, item warnings); required reason; explicit confirmation checkbox; conflict → refresh and re-preview. |
| `components/approval-actions.tsx` / `components/transaction/linked-decision-dialog.tsx` | For admins on a refunded linked purchase, show the same correction entry; when the admin is involved (creator or applicant), the dialog shows a self-correction warning from the dry-run `self_involved` flag. |
| `lib/subsidy-purchase.ts` | Correction input/result schemas (allocations `.min(0)` only here), error keys. |
| `manage-edit-dialog.tsx`, `components/subsidy/items-edit-dialog.tsx` | Filed items: every field read-only except 備考 with the lock notice. Linked items with purchases: group/申請額/申請者 read-only. |
| Applicant `/subsidies` list | 「提出済」 badge for filing-locked linked items (from the item row; no filing date, snapshots are manager-only); no new actions. |
| `lib/receipt-storage.ts` | Filing receipt paths in the reference check (§3.3). |
| `lib/audit-log-display.ts` | Labels for linked `_rpc` metadata, `correct_linked_purchase_allocation`, filing fields. |
| `lib/database.types.ts` | Regenerate with CLI 2.120.0 (matches CI) after 6a and 6c. |
| `docs/manual/business-flows/{flows,by-screen,by-role}.md`, `docs/manual/project-status/features.md`, `docs/manual/security/visibility-policy.md` | Linked lifecycle, filing lock and snapshot, 未執行 effect, correction procedure, dormant flag. |

Revalidate `/subsidies`, `/subsidies/manage`, `/applications`, `/ledger`,
`/budget`, `/` after real mutations only. Every list-to-dialog payload carries
authoritative item/transaction versions; never fabricate versions locally.

## 9. Validation

### 9.1 pgTAP

New files: `subsidy_linked_lifecycle.test.sql`, `subsidy_filing.test.sql`,
`subsidy_purchase_correction.test.sql`, `subsidy_linked_item_guards.test.sql`
(6c).

- Catalog: exact signatures, single `set_subsidy_status` overload, owner,
  `SECURITY DEFINER`, `search_path=''`, EXECUTE only `authenticated`; private
  helpers not executable by API roles; filings table ACL, RLS, policies,
  immutability trigger.
- Legacy: the full 100-pair legacy matrix and every PR2 assertion unchanged;
  legacy result JSON byte-identical for representative pairs.
- Linked matrix: all 100 pairs × {no links, with links, filing-locked, grant
  link} with expected class/blockers; every overlay O1–O6 isolated.
- Evidence: no purchase, pending sibling, rejected-only, invalid (no receipt,
  wrong sign), deleted purchase, confirmed below/above request with and without
  acknowledgement, `p_partial_purchase_confirmed` misuse → `22023`.
- Filing: lock set once; filing row, hash, receipt paths, `item_version`,
  `operation_id` = audit row; second filing after S → C → S gets `filing_no 2`
  and `previous_filing_id`; snapshot excludes rejected/deleted; dry-run writes
  no filing/audit; forced audit failure rolls back lock and filing.
- Freeze: every frozen column rejected for 会計, admin, applicant RPC, service
  role and owner; 備考 and status (via RPC) allowed; soft delete of filed item
  refused; S5 still holds.
- Purchases after filing: PR5 RPCs and Data API refused; reimbursement
  `approved → refunded` still allowed (T7).
- 未執行: transactions and links byte-identical before/after; `get_budget_usage`
  identical before/after; badge rule; pending purchase still decidable.
- Correction: admin only (会計, member, Tier 7, password-pending, anon,
  service role refused); self-correction succeeds and records
  `self_involved = true` (false otherwise); refunded only; frozen/C/grant items
  refused; unlink-all, partial removal, re-allocation, flag false vs true for
  new pairs; cap; noop; stale tx/item versions; dry-run no writes; exactly one
  tx version bump and one bump per changed item; audit content; deferred
  invariants still fire on crafted violations.
- Filing visibility: 会計/admin read filings; applicant (own item), group
  member, Tier 7 (own item), password-pending and anon read none — including
  an applicant who lost read access to the linked purchase.
- Retention: `claim_receipt_cleanup` returns false for a filed path and still
  returns true for an unreferenced caller-owned path; `service_role` can
  SELECT `id, receipt_paths`.
- 6c guard: each guarded column for 会計/admin on linked items with links;
  unchanged values pass; legacy and link-less linked items unaffected.
- **Replaced assertions**: `subsidy_status_rpc.test.sql:597/615/645` (linked
  transitions blocked) are replaced by the linked-matrix assertions above. This
  is a specified behaviour change, not a weakened test; the implementer must say
  so in the PR so `verify_delegation.py`'s `weakened_tests` hit is explained.

### 9.2 Two-session concurrency

New `scripts/test-subsidy-lifecycle-concurrency.sh` (local-only guard, barrier
pattern, `lock_timeout`/`statement_timeout`, `ON_ERROR_STOP`, flag restored on
exit), following `scripts/test-subsidy-purchase-concurrency.sh`:

Every racing pair below starts from the same pre-state and the same expected
versions, so the second committer always fails its stale expectation with
`55000` (filing, refunds and corrections all bump the item version). Each
case therefore has two phases: **(i) race** — first committer succeeds, the
other gets `55000`, no class-40 error, no lock inversion; **(ii) retry** — the
loser re-reads current versions and retries, and the retry result is asserted
separately.

| # | Race (first → second) | (i) second gets | (ii) retry result |
|---|---|---|---|
| 1 | `set_subsidy_status` ×2 on one linked item | `55000 subsidy_status_conflict` | depends on new state (matrix) |
| 2 | V → C vs `record_subsidy_purchase` on the same item (both orders) | `55000` | purchase first → V → C retry blocked by `subsidy_purchase_confirmation_incomplete` (new pending); V → C first → purchase retry `subsidy_transition_consult_required` (PR5 `assert_items_mutable` refuses 領収書受領済 items before the allocatable check) |
| 3 | C → S filing vs `decide_linked_purchase(refund)` (both orders) | `55000` | retry succeeds in both orders (refund stays allowed after lock, T7); snapshot reflects the state at filing time |
| 4 | Filing vs `correct_linked_purchase_allocation` on a shared transaction | `55000` (either order) | correction first → filing retry evaluates new evidence; filing first → correction retry `subsidy_purchase_locked` |
| 5 | Filing vs `link_existing_subsidy_purchase` adding a new transaction | link first → filing `55000` (link set T1 ≠ T0 or item version); filing first → link `55000` | link first → filing retry sees new evidence; filing first → link retry `subsidy_purchase_locked` |
| 6 | Two corrections on one transaction | `55000 subsidy_purchase_conflict` | retry with new versions succeeds or is noop |
| 7 | Correction vs status change on another item of the same receipt | `55000` | retry per new state |
| 8 | V → U vs `decide_linked_purchase(approve)` of a pending purchase | `55000` | both retries succeed (approval allowed on U items; U allowed with pending purchases) |
| 9 | Manager group change on a linked item with links vs filing | 6c: `subsidy_item_linked_content_locked` before any deferred lock; pre-6c variant documents R4 | — |
| 10 | `claim_receipt_cleanup` vs filing of the same path | claim returns false or filing waits on the table lock; never a filing that references a claimed path | — |

Assert final statuses, versions, lock flags, filing counts, audit counts and
the absence of class-40 errors in both phases.

### 9.3 Vitest and E2E

Vitest: status decoder (legacy results unchanged; linked optional keys), linked
restriction helper vs the matrix table, error mapping, dialog (evidence panel,
partial checkbox, filing preview, preview invalidation, double submit),
correction schemas/action/dialog (empty set, flag-off add hidden, conflict
refresh), read-only edit dialogs for filed items, receipt reference check,
desktop/mobile parity.

E2E (local Supabase values from `supabase status --output env`; never
`.env.local`): linked V → C with partial acknowledgement; C → S then purchase
edit refused and item edit limited to 備考; S → V keeps the lock; linked
V → U and ledger badge 「支援金対象外（未執行）」 with unchanged totals; admin
correction unlink-all of a refunded purchase; 会計 cannot see the correction;
flag-off parity for legacy items.

### 9.4 Commands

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
npm run db:types && git diff --exit-code lib/database.types.ts
npm run build
E2E_PORT=3100 npm run e2e
```

Migration-compatibility checks (local): with 6a applied and the app at
`develop` (PR5b), run the existing E2E and vitest suites unchanged; with 6a+6c
and the 6b app, the full suite. Run each migration against a DB holding legacy
fixtures that mirror the production distribution and assert item, transaction
and budget results are byte-identical before/after.

## 10. Open decisions for the user（ユーザー判断が必要な事項）

既存の決定（設計書 §0、PR2・PR5 の決定）で決まっている点はここに含めていません。
次の3点だけ、運用に関わるため判断をお願いします。

### Q1. 支援課へ提出した後に、出し忘れの領収書を追加で提出する場合

提出ロックは品目単位です。一度「領収書提出済」にした品目には、審査通過へ戻しても購入の追加・変更はできません（PR4・PR5 の仕組み）。

| 選択肢 | メリット | デメリット |
|---|---|---|
| **A. PR6 では追加できない（推奨）**。出し忘れの購入は班の通常の支出（部費負担）として残し、支援課への追加提出が必要なときはアプリの外で相談・記録する | 提出した内容とアプリの記録が必ず一致する。今のロックの仕組みをそのまま使え、PR6 の規模が小さい | 支援課が追加提出を受け付けた場合、その分をアプリ上で支援金の購入として扱えない |
| B. 品目を審査通過へ戻せば新しい購入だけ追加でき、2回目の提出記録を作れるようにする（提出済みの購入は凍結のまま） | 追加提出の運用をそのまま記録できる | ロックを「品目単位」から「購入単位」に作り直す必要があり、PR4・PR5 のガードとテストを広く変更する。PR6 の規模と事故の危険が大きく増える |

**推奨: A。** 追加提出は頻度が低いと考えられ、提出記録の確実さを優先します。年に何度も起きるようなら、PR7 の後に B を別の PR として設計します。

### Q2. 管理者による訂正（返金済み購入の紐付け解除・付け替え）を、自分が関係する購入にも使えるか

| 選択肢 | メリット | デメリット |
|---|---|---|
| **A. 禁止する（推奨）**。自分が作成した購入、または自分が申請者になっている品目が関係する訂正は、別の管理者が行う | 「自分の申請は自分で承認しない」という購入承認のルールと揃う。誤りや不正を本人だけで済ませられない | 管理者が1人しかいない時期や、管理者全員が当事者のときは訂正できない |
| B. 許可する（理由は必須、監査ログで後から確認） | 管理者が1人でも必ず訂正できる | 自己承認禁止のルールと食い違い、本人だけで支援金の対象額を変えられる |

**推奨: A。** ただし、管理者が通常1人しかいない運用なら B を選んでください（現在の管理者の人数を教えてください）。

### Q3. 購入が紐付いた品目を「受付中」へ戻すこと

設計書（§7）では、警告付きで戻せる代わりに、受付中の間は申請者による会計グループ・申請額の編集を止め、削除を論理削除に切り替える想定でした。

| 選択肢 | メリット | デメリット |
|---|---|---|
| **A. PR6 では戻せない（推奨）**。購入が紐付いた品目を受付中へ戻す操作は「会計処理の確認が必要」として止める。受付済・申請中などへの差し戻しは警告付きで可能 | 受付中は申請者が会計グループ・申請額の編集や削除をできる状態なので、紐付いた購入と矛盾する操作を最初から防げる。変更が小さい | 設計書より厳しい。どうしても受付中に戻すには、先に購入の紐付けを整理する必要がある（未返金の購入は削除、返金済みは Q2 の訂正） |
| B. 設計書どおり警告付きで戻せるようにし、申請者の編集・削除の仕組みを合わせて変更する | 設計書どおりの柔軟さを保てる | `update_own_subsidy_item` と申請者の削除処理を作り直す必要があり、PR6 の範囲が広がる |

**推奨: A。** 審査通過して購入まで済んだ品目を受付中まで戻す必要は、ほとんどないと考えられます。

**決定（2026-12-08）: Q1 = A、Q2 = B、Q3 = A。** 管理者は基本的に1人のため、Q2 は自分が関係する訂正も許可します（理由は必須、監査ログに `self_involved` を記録し、画面でも警告を出す）。

## 11. Release plan

**Three stages: DB → app → direct-write closure.** develop → staging DB
automatically; main → production DB needs the user's Production approval.

| State | Compatibility |
|---|---|
| PR5b app + 6a DB | Compatible. Legacy status behaviour byte-identical; the old UI still blocks linked targets client-side; the new `set_subsidy_status` parameter is defaulted; the freeze guard and filings table affect no existing row; the correction RPC is new. |
| 6b app + 6a DB | Target state minus 6c. |
| 6b app + 6a + 6c DB | Final state. |
| PR5b app + 6a + 6c DB (rollback) | Legacy unaffected; linked item edits of guarded fields fail closed. Rollback floor after 6c: 6b. |
| 6b app + pre-6a DB | Unsupported (missing RPC parameter, table). Enforced by order. |

- **6a**: migration `20261208160000` + regenerated types + pgTAP + concurrency
  script. Release after staging verification.
- **6b**: app, docs, vitest/E2E. Only after 6a is live in production.
- **6c**: migration `20261208170000` + pgTAP. Only after 6b is live and
  verified in production.
- No stage touches the flag. Enabling the flag remains gated on PR7 (and the
  user's go-ahead); this PR delivers the correction RPC that the 2026-12-08
  decision makes a precondition.

### Production read-only verification

Baseline before 6a and after every stage (ordinary user activity may move the
counts; explain any difference before proceeding). Baseline on 2026-12-08:
FY2025 paid 33 / unexecuted 4 / application_rejected 3; FY2026 approved 4 /
rejected 17 / paid 13 / unexecuted 27; 0 linked purchases.

```sql
SELECT version FROM supabase_migrations.schema_migrations ORDER BY version DESC LIMIT 1;

SELECT key, value FROM public.system_config WHERE key = 'subsidy_linked_ledger_enabled';

SELECT ledger_mode, fiscal_year_id, status, count(*),
       count(*) FILTER (WHERE filing_locked) AS locked
FROM public.subsidy_items WHERE deleted_at IS NULL
GROUP BY 1, 2, 3 ORDER BY 1, 2, 3;

SELECT role, count(*) FROM public.subsidy_item_links GROUP BY role;
```

After 6a, additionally:

```sql
SELECT count(*) AS filings FROM public.subsidy_item_filings;          -- expect 0

SELECT p.oid::regprocedure, p.prosecdef, p.proconfig, p.proacl,
       pg_catalog.pg_get_userbyid(p.proowner)
FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname IN ('set_subsidy_status', 'correct_linked_purchase_allocation',
                    'claim_receipt_cleanup');
-- expect exactly one set_subsidy_status (8 args); definer; search_path=""; ACLs as specified

SELECT c.relrowsecurity, c.relacl FROM pg_catalog.pg_class c
WHERE c.oid = 'public.subsidy_item_filings'::regclass;

SELECT tgname FROM pg_catalog.pg_trigger
WHERE tgrelid IN ('public.subsidy_items'::regclass, 'public.subsidy_item_filings'::regclass)
  AND NOT tgisinternal ORDER BY tgname;
-- expect guard_subsidy_items_filing_freeze and subsidy_item_filings_immutable

SELECT strpos(pg_catalog.pg_get_functiondef('public.claim_receipt_cleanup(text,uuid)'::regprocedure),
              'subsidy_item_filings') > 0 AS retention_checked;
```

After 6b: deployed app version, action error logs; no production writes.

After 6c:

```sql
SELECT tgname FROM pg_catalog.pg_trigger
WHERE tgrelid = 'public.subsidy_items'::regclass AND tgname = 'guard_subsidy_items_linked_content';
```

plus the baseline queries. Never run a write, even a rolled-back one, as a
"read-only" check.

## 12. Risks and open technical questions

| # | Risk / question | Mitigation |
|---|---|---|
| R1 | `DROP` + `CREATE` of `set_subsidy_status` leaves a short window until PostgREST reloads its schema cache; a status change in that window fails. | Deploy outside 会計 working hours; the old app retries manually; verify one overload afterwards. |
| R2 | `FOR SHARE` on all linked transactions makes linked status changes wait behind purchase edits (and vice versa). | Short transactions; bounded `lock_timeout` in tests; conflicts are `55000`, never class 40. |
| R3 | The classifier grows complex and could alter legacy behaviour. | Separate `private.classify_linked_subsidy_status`; legacy classifier byte-identical; full legacy matrix test unchanged. |
| R4 | Deferred I4 check on an item group change locks sibling transactions after the item lock, which can deadlock with a filing holding transaction locks first. | 6c refuses group changes on linked items with links before the deferred trigger is queued; until 6c only linked items (none in production) are exposed. |
| R5 | Filed items become permanently frozen (Q1 = A); a mistaken filing cannot be undone in-app. | Dialog states the consequence; filing preview requires explicit confirmation; corrections after filing are consult until a procedure is agreed. |
| R6 | The correction RPC is a powerful admin tool. | Admin only, self-correction allowed but flagged in the audit and the UI (Q2 = B), reason, dry-run preview, full before/after audit, refuses frozen/C/grant items. |
| R7 | Pending-grant semantics are undefined until PR7 (O1 and D6 block any live grant link). | PR7 spec must revisit O1, D6 and the user's "confirmed grant" wording. |
| R8 | Existing PR2 tests that assert "linked blocked" will look like weakened tests. | Replacement is specified in §9.1; reviewers check that the new matrix tests cover every former assertion. |
| R9 | Snapshot JSON size for items with many receipts. | Bounded by purchases per item (small); no receipts content, only paths. |
| Q-T1 | Applicants cannot see filing history in PR6 (snapshots are manager-only to avoid bypassing transaction RLS). | If applicants need it, add a definer read RPC that returns only item-level totals and filing dates, and purchase details only for transactions the caller can currently read. |
| R10 | Receipt cleanup regresses if the `service_role` SELECT grant on filings is missing (reference check fails closed, nothing is ever deleted). | Grant in §3.1; regression test in §9.1 and vitest for `removeUnreferencedReceipt`. |
| Q-T2 | `requested_amount` changes on linked items without links remain possible after 6c. | Intended: before purchases exist, the request can still be corrected. |
