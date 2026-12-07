# Subsidy PR4 — Link foundation: binding implementation spec

Date: 2026-12-07. Issue: #90. Branch: `feat/subsidy-pr4-link-foundation`.
Source design: `.claude/docs/plans/subsidy-ledger-design.md` (§0, §1, §3, §4,
§8, §9, §11, §12 item 4). This spec is binding where it differs from the design
doc; every difference is listed in section 2.

Status: spec only. Nothing under `app/`, `lib/`, `components/`, `supabase/`,
`tests/`, `e2e/` or `docs/` has been changed by this document.

---

## 1. Summary

PR4 lays the data foundation for Option A and changes exactly one visible
number: legacy 未執行 items with `actual_amount > 0` start to count as an
expense. Concretely:

1. **Schema.** `subsidy_items.ledger_mode` (`legacy_virtual` | `linked`,
   default `legacy_virtual`, every existing row becomes legacy) and
   `subsidy_items.filing_locked`; a new table `public.subsidy_item_links`
   (purchase / grant allocations) with no direct write path for any role.
2. **RLS.** Links are readable exactly when the caller can read the linked
   transaction or the linked item through their own RLS (GHSA-7pq8 rules,
   Tier 7 own-only, password-pending denied). Nobody writes links through the
   Data API; future RPCs (PR5, PR7, PR8) are the only writers.
3. **Guards.** A new trigger on `transactions` protects linked transactions
   from direct edits and deletion for every Data API caller including
   会計/admin, and freezes them for every caller once a linked item is
   locked or paid. A new trigger on `subsidy_items` makes `ledger_mode` /
   `filing_locked` immutable through the Data API and keeps the lifecycle
   of `linked` items on RPCs. Deferred constraint triggers enforce the link
   invariants at commit. Links are audited by `private.audit_row_change()`.
4. **Feature flag.** `system_config` key `subsidy_linked_ledger_enabled`,
   default `'false'`. It decides only the `ledger_mode` of newly created
   items (and, from PR5, whether link-creating RPCs and UI run). With the flag
   off, every item is `legacy_virtual` and no link can exist.
5. **Dual-mode aggregation.** `get_budget_usage` (SQL) and
   `synthesizeLedgerRows` / `readLedgerTransactions` (TS) branch on
   `ledger_mode`: legacy items keep today's virtual rows plus the 未執行
   rule; linked items produce no virtual rows, their real transactions are
   counted exactly once, and grant income counts only when `received`.
6. **Legacy 未執行 rule (all fiscal years).** Status `unexecuted` on a legacy
   item yields one virtual expense row of `actual_amount` only when
   `actual_amount > 0`, no income row, labelled as not subsidy-funded.

PR4 has **no hard dependency on PR2** (section 7.3). It ships in **two
releases**: 4a (DB foundation, zero visible change) and 4b (aggregation SQL +
app), section 7.

---

## 2. Delta vs design doc (2026-12-03 → 2026-12-07 code)

| # | What landed / changed | Where | How PR4 adapts |
|---|---|---|---|
| D1 | #94 wallet guard (design PR3) is done: `financial_account_id` left the owner-editable list; wallet rules for applicant / 会計 / admin; `private.transaction_wallet_guard_state()` pattern (invoker trigger + private definer helper returning booleans, `FOR SHARE` locking). | `supabase/migrations/20261206140000_issue94_wallet_selection.sql` | The design §8 bullet "reject `financial_account_id` from restricted writers" is already satisfied. PR4 does **not** re-copy `guard_transactions_write`; it adds a **separate** trigger and follows the same invoker+private-helper pattern. |
| D2 | #84 rejected-transition guard: `guard_subsidy_items_write` now runs two status checks for all roles before its privileged early return. | `20261207100000_issue84_subsidy_rejected_transition.sql` | PR4 does not redefine `guard_subsidy_items_write` (avoids copying the body); a separate trigger `guard_subsidy_items_ledger_mode` carries the new rules. |
| D3 | GHSA-7pq8 read visibility: `can_read_group`, `is_active_member`, `is_tier7`, restrictive `visibility_*` and `tier7_*` policies; `get_budget_usage` now rejects null UID / password-pending / Tier 7 with `42501` and filters by `can_read_group`. | `20261204180000_enforce_read_visibility.sql` (latest `get_budget_usage`) | The links table gets the same layered policies (section 4.1). The new `get_budget_usage` keeps the preamble, `can_read_group` filter, signature, owner and grants **verbatim**. |
| D4 | Trusted audit: `private.audit_row_change()` with a hard-coded table allowlist and a single-column key (`id`, `year`, `key`); `audit_logs.record_id` is `text`. App-side `logAuditEvent` is not used for new writes. | `20261204140000_…`, latest body `20261204150000_expand_trusted_audit_coverage.sql` | Design §3 composite PK `(subsidy_item_id, transaction_id)` is replaced by a surrogate `id uuid` PK plus `UNIQUE (subsidy_item_id, transaction_id)`. `audit_row_change` is re-created from the 20261204150000 body with `subsidy_item_links` added to the allowlist (key `id`). |
| D5 | `delete_group_year_data` is now a SECURITY DEFINER RPC (not the service-role `deleteGroupYearData` at `budget/actions.ts:266` that the design cites). Its live body also contains the Tier 7 guard **injected by a DO block** in 20261204180000, which is not present in any migration file text. | `20261204160000_authenticated_privileged_mutations.sql:447`, `20261204180000_…:505-545` | PR4 re-creates it from `pg_get_functiondef` of a freshly reset DB (so the injected Tier 7 guard is kept) and adds the link check (section 4.5). |
| D6 | Fiscal year: unique partial index "one current year", catch-up cron. "Past FY" still means `fiscal_years.is_current = false`; no `closed_at`. | `20261204170000_close_fiscal_year_and_password_audit_gaps.sql` | No change. Past-FY write rules are not relaxed anywhere; PR4 adds no write path. |
| D7 | PR1 landed: `receipt_received` is in the legacy filters (TS and SQL); 未執行 no longer deletes transactions. | `20261204100000_subsidy_pr1_status_fixes.sql`, `lib/ledger.ts:94-99` | Design §9.2 "未執行 rule only for the current FY" is **superseded** by the 2026-12-07 decision: all FYs, `actual_amount > 0` only, no fallback, no income. |
| D8 | Design §3 sets `ledger_mode DEFAULT 'linked'`. | — | **Changed.** Default is `legacy_virtual`; a BEFORE INSERT trigger sets the mode of Data API inserts from the flag. Otherwise items created while the flag is off would be `linked`, lose their virtual rows and have no purchase path (PR5), a silent ledger change. |
| D9 | Design §3 lists `version`; §12 assigns it to PR2. | — | `version` is **not** added by PR4 (owned by PR2, which consumes it). |
| D10 | The existing `guard_transactions_write` trigger is `BEFORE INSERT OR UPDATE` only. | `20261022120000_…:186` | The new linked-transaction guard is `BEFORE INSERT OR UPDATE OR DELETE` (hard delete of a linked purchase must be stopped). |
| D11 | `lib/ledger-data.ts:115` ignores the `subsidy_items` query error (`subsidyResult.data ?? []`), silently dropping virtual rows. | `lib/ledger-data.ts` | PR4b makes it fail closed (returns the existing generic error), and the new links query fails closed the same way. |
| D12 | Design §8 `confirm_subsidy_grant` second person → §0.3 one confirmation. | — | Not PR4 (PR7). PR4's grant rule "income counts only when `received`" does not depend on it. |
| D13 | Audit-log UI has a closed table label list. | `lib/audit-log-display.ts:6-17` | PR4b adds `subsidy_item_links: "支援金の紐づけ"`. |
| D14 | Virtual subsidy rows render `StatusBadge domain="subsidy"` with `approval_status` `refunded`, which has no subsidy label, so the raw string `refunded` is shown (pre-existing). | `components/ledger/ledger-desktop-table.tsx:311`, `ledger-mobile-cards.tsx:138`, `lib/status-display.ts` | Out of scope for existing rows (flag-off parity). The new 未執行 row uses the item status instead (section 5.3). Listed in Risks. |

---

## 3. Data model

All DDL goes into migration **4a** (`20261208100000_subsidy_pr4_link_foundation.sql`),
wrapped in `BEGIN; … COMMIT;` like 20261204180000.

### 3.1 `subsidy_items` columns

```sql
ALTER TABLE public.subsidy_items
  ADD COLUMN ledger_mode text NOT NULL DEFAULT 'legacy_virtual'
    CONSTRAINT subsidy_items_ledger_mode_check
    CHECK (ledger_mode IN ('legacy_virtual', 'linked')),
  ADD COLUMN filing_locked boolean NOT NULL DEFAULT false;
```

- A constant default backfills every existing row as `legacy_virtual` /
  `false` without a rewrite and without firing row triggers.
- Follow with a `DO` assertion: `RAISE EXCEPTION` if any row has
  `ledger_mode <> 'legacy_virtual'` or `filing_locked` (defensive; fails the
  migration rather than shipping a mixed state).
- No enum changes. `subsidy_status` and `approval_status` are untouched;
  `role` and `ledger_mode` are `text` + `CHECK` (design §3).
- `actual_amount`, `receipt_url`, `transactions.subsidy_item_id` stay as
  legacy columns. New code never writes `transactions.subsidy_item_id` for
  `linked` items (enforced, section 4.3).

### 3.2 `subsidy_item_links`

```sql
CREATE TABLE public.subsidy_item_links (
  id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  subsidy_item_id   uuid NOT NULL REFERENCES public.subsidy_items(id) ON DELETE RESTRICT,
  transaction_id    uuid NOT NULL REFERENCES public.transactions(id)  ON DELETE RESTRICT,
  role              text NOT NULL
    CONSTRAINT subsidy_item_links_role_check CHECK (role IN ('purchase', 'grant')),
  allocated_amount  integer NOT NULL
    CONSTRAINT subsidy_item_links_allocated_amount_check CHECK (allocated_amount > 0),
  actual_quantity   numeric(12, 3)
    CONSTRAINT subsidy_item_links_actual_quantity_check CHECK (actual_quantity IS NULL OR actual_quantity > 0),
  actual_unit_price integer
    CONSTRAINT subsidy_item_links_actual_unit_price_check CHECK (actual_unit_price IS NULL OR actual_unit_price >= 0),
  purchase_note     text
    CONSTRAINT subsidy_item_links_purchase_note_check CHECK (purchase_note IS NULL OR char_length(purchase_note) <= 500),
  created_by        uuid NOT NULL REFERENCES public.profiles(id),
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT subsidy_item_links_item_transaction_key UNIQUE (subsidy_item_id, transaction_id),
  CONSTRAINT subsidy_item_links_grant_fields_check CHECK (
    role = 'purchase'
    OR (actual_quantity IS NULL AND actual_unit_price IS NULL AND purchase_note IS NULL)
  )
);
CREATE INDEX subsidy_item_links_transaction_id_idx
  ON public.subsidy_item_links (transaction_id);
-- (subsidy_item_id, …) lookups use the UNIQUE index.
COMMENT ON TABLE public.subsidy_item_links IS
  'Breakdown of a real transaction across subsidy items. Never an extra ledger row. Written only by SECURITY DEFINER RPCs.';
```

Notes:

- `ON DELETE RESTRICT` on both FKs: a linked transaction or item can never be
  hard-deleted; soft delete (`deleted_at`) keeps links as history.
  `accounting_groups` → `transactions` / `subsidy_items` is `ON DELETE
  CASCADE`, so a hard group delete is blocked once links exist; there is no
  hard group delete path today (`toggle_accounting_group_active` only).
- Allocation semantics (design §1, Codex): a purchase allocation is the full
  amount bought for that item, not the covered part.
- One transaction carries one role only (purchase ⇒ expense, grant ⇒ income);
  enforced by the invariant trigger, section 4.4.

### 3.3 Feature flag row

```sql
INSERT INTO public.system_config (key, value, description)
VALUES ('subsidy_linked_ledger_enabled', 'false',
        'When true, new subsidy items use the linked ledger model (#90). Keep false until PR2, PR5, PR6 and PR7 are released.')
ON CONFLICT (key) DO NOTHING;
```

The insert is audited by the existing `system_config` row trigger (actor
`unknown` / migration).

### 3.4 Privileges

```sql
REVOKE ALL ON TABLE public.subsidy_item_links FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.subsidy_item_links TO authenticated;
ALTER TABLE public.subsidy_item_links ENABLE ROW LEVEL SECURITY;
```

`service_role` gets no privilege (the app uses the service role only for
Storage; nothing needs it, and fail closed). No sequence exists (uuid PK).

---

## 4. RLS and guards

Terminology. *Data API caller* = `current_user IN ('authenticated', 'anon')`
inside a SECURITY INVOKER trigger (existing convention). *Trusted caller* =
anything else: SECURITY DEFINER RPCs (current_user `postgres`), migrations,
`service_role`. Errors use SQLSTATE `42501` for permission refusals and
`23514` for invariant violations; messages are short and generic (security
rule "Error Messages").

### 4.1 `subsidy_item_links` policies

```sql
CREATE POLICY subsidy_item_links_select_visible ON public.subsidy_item_links
  FOR SELECT TO authenticated
  USING (
    EXISTS (SELECT 1 FROM public.transactions AS t WHERE t.id = subsidy_item_links.transaction_id)
    OR EXISTS (SELECT 1 FROM public.subsidy_items AS si WHERE si.id = subsidy_item_links.subsidy_item_id)
  );
CREATE POLICY visibility_subsidy_item_links_select ON public.subsidy_item_links
  AS RESTRICTIVE FOR SELECT TO authenticated
  USING ((SELECT auth.uid()) IS NOT NULL);
CREATE POLICY temp_password_gate_subsidy_item_links ON public.subsidy_item_links
  AS RESTRICTIVE FOR ALL TO authenticated
  USING (NOT (SELECT public.password_change_pending()))
  WITH CHECK (NOT (SELECT public.password_change_pending()));
```

The `EXISTS` subqueries run under the caller's RLS on `transactions` and
`subsidy_items`, so every GHSA-7pq8 rule (open / restricted / club groups,
own-row exception, Tier 7 own-only, admin sees soft-deleted rows) is
inherited without restating it. No INSERT / UPDATE / DELETE policy exists.

| Role | SELECT links | INSERT / UPDATE / DELETE links |
|---|---|---|
| anon | denied (no privilege) | denied (no privilege) |
| Password-change pending | denied (restrictive gate) | denied |
| Tier 7 | only links whose transaction or item is their own non-deleted row | denied |
| Member (open group) | links of readable transactions/items (all open-group rows, own rows) | denied |
| Member of restricted group / non-member | as their transaction/item visibility (member: group rows; non-member: own rows only) | denied |
| 部長 / 副部長 | all non-deleted (officer reader) | denied |
| 会計 | all non-deleted | denied (Data API); PR5/PR7 RPCs |
| admin | all, including links of soft-deleted rows | denied (Data API); PR5/PR7/PR8 RPCs |
| service_role | no privilege | no privilege |
| Trusted definer RPC | full (owner) | full (owner); none exist in PR4 |

Rationale for "transaction OR item": an applicant must see grant allocations
to their own item although 会計 created the grant transaction (実受領額 in
PR7); a group reader sees both sides anyway because a link's item and
transaction share one group (invariant I4).

### 4.2 Audit

- Re-create `private.audit_row_change()` from the body in
  `20261204150000_expand_trusted_audit_coverage.sql` with exactly one change:
  add `'subsidy_item_links'` to the `TG_TABLE_NAME NOT IN (...)` allowlist
  (key `id` via the `ELSE 'id'` branch). Keep owner `postgres`, `SECURITY
  DEFINER`, `search_path = ''`, and the `REVOKE ALL … FROM PUBLIC, anon,
  authenticated, service_role`. Diff the new body against
  `pg_get_functiondef` of a freshly reset DB; the only difference must be the
  allowlist line.
- `CREATE TRIGGER audit_row_change AFTER INSERT OR UPDATE OR DELETE ON
  public.subsidy_item_links FOR EACH ROW EXECUTE FUNCTION
  private.audit_row_change();`
- New `subsidy_items` columns are covered automatically by the existing
  `subsidy_items` row trigger; the flag flip by the `system_config` trigger.

### 4.3 Guard on `transactions` (new trigger)

Function `public.guard_transactions_subsidy_links()` — `LANGUAGE plpgsql`,
SECURITY INVOKER, `SET search_path = ''`. Trigger
`guard_transactions_subsidy_links BEFORE INSERT OR UPDATE OR DELETE ON
public.transactions FOR EACH ROW`. It is independent of
`guard_transactions_write` (both only raise; order does not matter).

Helper `private.transaction_subsidy_link_state(p_transaction_id uuid)
RETURNS TABLE (has_links boolean, has_grant boolean, any_item_locked boolean)`
— `LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = ''`, owner
`postgres`, `REVOKE ALL FROM PUBLIC`, `GRANT EXECUTE TO authenticated`
(`USAGE ON SCHEMA private` is already granted by 20261206140000). It returns
booleans only (no row data). It takes `FOR SHARE` locks on the linked
`subsidy_items` rows in `id` order, so a concurrent lock-setting RPC (PR6) and
a transaction edit serialize.

`any_item_locked` is true when any linked item has `filing_locked = true`, or
`status = 'paid'`, or has a grant link on a non-deleted transaction whose
`approval_status = 'received'` (design §7 rows 領収書提出済 / 受領済 /
confirmed grant).

T1 needs the item's mode regardless of the caller's item visibility, so it
uses a second definer helper `private.subsidy_item_is_linked(p_item_id uuid)
RETURNS boolean` (same attributes and grant as above).

Rules, evaluated in this order:

| # | Applies to | Condition | Result |
|---|---|---|---|
| T1 | every caller, INSERT/UPDATE | `NEW.subsidy_item_id` is non-null, changed (or INSERT), and references an item with `ledger_mode = 'linked'` | raise `42501` `transactions: legacy subsidy link not allowed for linked item` |
| T2 | every caller | INSERT, or OLD row has no links (`has_links = false`) | return (no further checks) |
| T3 | Data API caller, any role incl. 会計/admin | DELETE | raise `42501` `transactions: linked subsidy transaction cannot be deleted` |
| T4 | Data API caller | UPDATE changing any of `amount`, `transaction_kind`, `accounting_group_id`, `fiscal_year_id`, `date`, `receipt_url`, `deleted_at`, `subsidy_item_id`, `transfer_id`, `created_by` | raise `42501` `transactions: linked subsidy transaction must be changed through its RPC` |
| T5 | Data API caller | `has_grant` and any of `approval_status`, `approved_by`, `approved_at`, `rejected_reason` changes | raise `42501` (grant confirmation belongs to PR7) |
| T6 | every caller (Data API and trusted) | `any_item_locked` and (DELETE, or any T4 column changes) | raise `42501` `transactions: linked subsidy transaction is locked` |
| T7 | every caller | `any_item_locked`, purchase row, `approval_status` changes to anything other than `approved → refunded` | raise `42501` (reimbursement stays allowed after submission, design §7) |
| T8 | — | otherwise | return `NEW` (or `OLD` for DELETE) |

Still allowed on a linked purchase through the Data API (subject to the
unchanged `guard_transactions_write` and RLS): approve / reject / reset by
会計/admin (no self-approval, wallet rules from #94), `refunded`,
`financial_account_id`, `description`, `remarks`, `updated_at`.
Unlinked transactions: behaviour is byte-for-byte unchanged (T2 returns).

### 4.4 Link invariants (deferred constraint triggers)

Function `private.assert_subsidy_link_invariants(p_transaction_id uuid)
RETURNS void` — SECURITY DEFINER, `VOLATILE`, `search_path = ''`, owner
`postgres`, no EXECUTE grant to API roles. It first locks the transaction row
(`SELECT … FROM public.transactions WHERE id = $1 FOR NO KEY UPDATE`), then
re-reads all links of that transaction (fresh snapshot per statement), so two
concurrent link writers to the same receipt serialize and the second one sees
the first one's committed allocations. When the transaction has no links it
returns immediately. Otherwise it raises `23514` unless all hold:

| # | Invariant |
|---|---|
| I1 | `transaction_kind <> 'transfer'` and `transfer_id IS NULL`. |
| I2 | All links of the transaction have the same `role`. `purchase` ⇒ `transaction_kind = 'expense'` and `amount < 0`. `grant` ⇒ `transaction_kind = 'income'` and `amount > 0`. |
| I3 | Purchase: `SUM(allocated_amount) <= abs(amount)`. Grant: `SUM(allocated_amount) = amount`. |
| I4 | Every linked item has `accounting_group_id = transaction.accounting_group_id` (first version; cross-group receipts are split per group). |
| I5 | `transaction.subsidy_item_id IS NULL`. |
| I6 | Every linked item has `ledger_mode = 'linked'`. |

Row-level checks on the link itself (same function family,
`private.check_subsidy_item_link_row()`): on INSERT the item must be
non-deleted (`deleted_at IS NULL`) and `linked`; on UPDATE,
`subsidy_item_id`, `transaction_id`, `role` and `created_by` are immutable
(re-allocation to another item = delete + insert inside an RPC).

Triggers (all `DEFERRABLE INITIALLY DEFERRED`, `FOR EACH ROW`):

```sql
CREATE CONSTRAINT TRIGGER subsidy_item_links_invariants
  AFTER INSERT OR UPDATE OR DELETE ON public.subsidy_item_links
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
  EXECUTE FUNCTION private.check_subsidy_item_link_row();      -- calls assert for OLD/NEW transaction_id

CREATE CONSTRAINT TRIGGER transactions_subsidy_link_invariants
  AFTER UPDATE ON public.transactions
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
  WHEN (OLD.amount IS DISTINCT FROM NEW.amount
     OR OLD.transaction_kind IS DISTINCT FROM NEW.transaction_kind
     OR OLD.accounting_group_id IS DISTINCT FROM NEW.accounting_group_id
     OR OLD.subsidy_item_id IS DISTINCT FROM NEW.subsidy_item_id
     OR OLD.transfer_id IS DISTINCT FROM NEW.transfer_id)
  EXECUTE FUNCTION private.check_transaction_subsidy_links();

CREATE CONSTRAINT TRIGGER subsidy_items_link_invariants
  AFTER UPDATE ON public.subsidy_items
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
  WHEN (OLD.accounting_group_id IS DISTINCT FROM NEW.accounting_group_id
     OR OLD.ledger_mode IS DISTINCT FROM NEW.ledger_mode)
  EXECUTE FUNCTION private.check_subsidy_item_links();          -- asserts each linked transaction
```

The invariants bind trusted callers too: they are what PR5/PR7/PR8 RPCs rely
on. Soft deletion and rejection do not break them; such transactions simply
drop out of derived amounts (design §3).

### 4.5 Guard on `subsidy_items` (new trigger)

Function `public.guard_subsidy_items_ledger_mode()` — SECURITY INVOKER,
`search_path = ''`. Trigger `guard_subsidy_items_ledger_mode BEFORE INSERT OR
UPDATE ON public.subsidy_items FOR EACH ROW`. Helpers
`private.subsidy_linked_ledger_enabled() RETURNS boolean` (definer, STABLE;
true only when the `system_config` value is exactly `'true'`; a missing row,
NULL or any other text is false — fail closed; `GRANT EXECUTE TO
authenticated`) and `private.subsidy_item_has_links(uuid) RETURNS boolean`
(definer, STABLE, booleans only, `GRANT EXECUTE TO authenticated`).

| # | Applies to | Rule |
|---|---|---|
| S1 | Data API INSERT | `NEW.ledger_mode := CASE WHEN private.subsidy_linked_ledger_enabled() THEN 'linked' ELSE 'legacy_virtual' END` (client value ignored); `NEW.filing_locked` must be false, else `42501`. |
| S2 | Trusted INSERT | values kept as given (seeds, pgTAP fixtures, future RPCs). |
| S3 | Data API UPDATE, any role incl. admin | `ledger_mode` or `filing_locked` changed → `42501`. |
| S4 | Data API UPDATE of an item with `OLD.ledger_mode = 'linked'` | change of `status`, `approved_amount`, `actual_amount` or `receipt_url` → `42501`. Linked lifecycle moves through `set_subsidy_status` (PR2) and the PR5–PR7 RPCs; `actual_amount` is derived; the item-level receipt is retired (design §3). |
| S5 | every caller | `filing_locked` true → false → `42501` (design §3: not cleared by moving status back). |
| S6 | every caller | `ledger_mode` `linked → legacy_virtual` while the item has links → `42501`. `legacy_virtual → linked` is allowed only for trusted callers (S3), i.e. the PR8 conversion RPC. |
| S7 | every caller | `accounting_group_id` change while links exist is rejected at commit by I4 (section 4.4). |

`#84`'s rejected-only-from-`accounting_received` rule stays in
`guard_subsidy_items_write` and applies to linked items too. The applicant
path `update_own_subsidy_item` is a trusted definer RPC and is not affected;
PR5 must stop it from writing `receipt_url` on linked items (follow-up, not
PR4). Hard delete of an item with links fails on the FK (`23503`); applicant
delete in 受付中 is unaffected because an applicant cannot create links.

### 4.6 `delete_group_year_data`

Re-create from `pg_get_functiondef('public.delete_group_year_data(uuid,integer)'::regprocedure)`
taken after `npx supabase db reset --local` (this includes the Tier 7 guard
injected in 20261204180000). Add, after the permission checks and before the
first `DELETE`:

```sql
IF EXISTS (
  SELECT 1 FROM public.subsidy_item_links AS l
  JOIN public.transactions AS t ON t.id = l.transaction_id
  WHERE t.accounting_group_id = p_group_id AND t.fiscal_year_id = p_fiscal_year
) THEN
  RAISE EXCEPTION 'Group year has subsidy-linked transactions' USING ERRCODE = '23503';
END IF;
```

Keep signature, owner, `SECURITY DEFINER`, `search_path = ''`, ACL. Verify
`strpos(pg_get_functiondef(...), 'public.is_tier7()') > 0` in pgTAP.
PR4b maps `23503` in `app/(authenticated)/budget/actions.ts`
`deleteGroupYearData` to 「支援金と結びついた取引があるため削除できません」.

### 4.7 Per-role summary for PR4 surfaces

| Operation | Tier 7 | Member | 部長/副部長 | 会計 | admin | Trusted RPC |
|---|---|---|---|---|---|---|
| Read links | own only | per group visibility | all | all | all + deleted | all |
| Write links | no | no | no | no | no | yes (none in PR4) |
| Edit/delete linked tx (T4/T3) | no (already no writes) | no | no | no | no | yes unless locked (T6/T7) |
| Approve/reject linked purchase | no | no | no (no approval right) | yes, not own row, unless locked (T7) | yes (break-glass rules unchanged), unless locked | yes unless locked |
| Change `ledger_mode`/`filing_locked` | no | no | no | no | no | yes (S5/S6 bind) |
| Status/算定額/actual/receipt of linked item via Data API | no | no | no | no (S4) | no (S4) | yes |
| Flip feature flag | no | no | no | no | yes (`system_config_admin_all`, audited) | yes |
| `get_budget_usage` | `42501` | readable groups | all | all | all | n/a |

Past-FY rule (admin-only for past years) is untouched: PR4 adds no write path
that could bypass it; PR5+ RPCs must re-check it.

---

## 5. Ledger and budget aggregation

### 5.1 Common rules (both TS and SQL)

- **Item classes.** `legacy` = `ledger_mode = 'legacy_virtual'` (TS: any value
  other than `'linked'`, including `undefined`, so old callers and fixtures
  stay legacy). `linked` = `ledger_mode = 'linked'`. Soft-deleted items are
  ignored in both classes (as today).
- **Legacy statuses that produce virtual rows:** `approved`,
  `receipt_received`, `receipt_submitted`, `paid`, `unexecuted`.
- **Virtual expense row** for a legacy item iff `COALESCE(actual_amount, 0) > 0`
  (null and 0 and negatives produce nothing). Amount `-actual_amount`,
  `approval_status 'refunded'` (counts as executed).
- **Virtual income row** for a legacy item iff `status <> 'unexecuted'` and
  `COALESCE(approved_amount, 0) > 0`. Unchanged otherwise (`paid` →
  `refunded`, else `approved`).
- **Hidden legacy FK rows.** A transaction with `subsidy_item_id = X` is hidden
  iff X is a legacy item in the five statuses **and** (`X.status <>
  'unexecuted'` **or** X emits a virtual expense row). So for the four
  existing statuses nothing changes; for 未執行 the FK transactions are hidden
  only when the virtual row replaces them (never both, never neither). Prod:
  0 FK rows reference 未執行 items (2026-12-07), so this clause moves no
  number today.
- **Fiscal year.** No cutoff: the rule applies to every FY, including past
  ones. The item's FY decides the virtual row (unchanged); FK hiding is
  evaluated among transactions of the same FY (unchanged).
- **Linked items.** No virtual rows, no FK hiding. Their purchases and grants
  are ordinary transactions and are counted exactly once each, whatever the
  item status. Link existence is tested with `EXISTS` (SQL) or a
  per-transaction summary keyed by `transaction_id` (TS); links are never
  joined into the row set, so a receipt split across items is counted once.
- **Grant income.** A transaction with a `grant` link counts as income only
  when `approval_status = 'received'` (design §0.2: 予算残 excludes 算定額
  until received). Purchase-linked transactions follow the ordinary
  expense rules (executed: `refunded`, `receipt_received`, `received`;
  pending: `pending`, `accepted`, `approved`).

### 5.2 SQL: `get_budget_usage` (migration 4b)

`CREATE OR REPLACE FUNCTION public.get_budget_usage(p_fiscal_year_id integer)`
keeping `RETURNS TABLE(accounting_group_id uuid, expenses numeric, pending
numeric, income numeric)`, `plpgsql STABLE SECURITY DEFINER SET search_path =
''`, the three-check preamble, the `can_read_group` filter, owner and grants
(`REVOKE … FROM PUBLIC, anon; GRANT EXECUTE … TO authenticated`) exactly as in
20261204180000. Query body:

```sql
WITH legacy_items AS (
  SELECT si.id, si.status, si.accounting_group_id,
    COALESCE(si.actual_amount, 0)   AS actual_amount,
    COALESCE(si.approved_amount, 0) AS approved_amount
  FROM public.subsidy_items AS si
  WHERE si.fiscal_year_id = p_fiscal_year_id
    AND si.deleted_at IS NULL
    AND si.ledger_mode = 'legacy_virtual'
    AND si.status IN ('approved', 'receipt_received', 'receipt_submitted', 'paid', 'unexecuted')
), hidden_fk_items AS (
  SELECT li.id FROM legacy_items AS li
  WHERE li.status <> 'unexecuted' OR li.actual_amount > 0
), subsidy_related_tx AS (            -- unchanged
  SELECT DISTINCT ON (t.subsidy_item_id) t.subsidy_item_id, t.accounting_group_id
  FROM public.transactions AS t
  WHERE t.fiscal_year_id = p_fiscal_year_id AND t.subsidy_item_id IS NOT NULL
    AND t.deleted_at IS NULL
  ORDER BY t.subsidy_item_id, t.created_at ASC
), tx_rows AS (
  SELECT t.accounting_group_id, t.approval_status::text AS approval_status, t.amount,
    EXISTS (SELECT 1 FROM public.subsidy_item_links AS l
            WHERE l.transaction_id = t.id AND l.role = 'grant') AS is_subsidy_grant
  FROM public.transactions AS t
  WHERE t.fiscal_year_id = p_fiscal_year_id AND t.deleted_at IS NULL
    AND t.transaction_kind <> 'transfer'
    AND NOT EXISTS (SELECT 1 FROM hidden_fk_items AS h WHERE h.id = t.subsidy_item_id)
), subsidy_expense_rows AS (
  SELECT COALESCE(rt.accounting_group_id, li.accounting_group_id) AS accounting_group_id,
    'refunded'::text AS approval_status, -li.actual_amount AS amount, false AS is_subsidy_grant
  FROM legacy_items AS li LEFT JOIN subsidy_related_tx AS rt ON rt.subsidy_item_id = li.id
  WHERE li.actual_amount > 0
), subsidy_income_rows AS (
  SELECT COALESCE(rt.accounting_group_id, li.accounting_group_id),
    CASE WHEN li.status = 'paid' THEN 'refunded' ELSE 'approved' END::text,
    li.approved_amount, false
  FROM legacy_items AS li LEFT JOIN subsidy_related_tx AS rt ON rt.subsidy_item_id = li.id
  WHERE li.status <> 'unexecuted' AND li.approved_amount > 0
), all_rows AS (
  SELECT * FROM tx_rows UNION ALL SELECT * FROM subsidy_expense_rows
  UNION ALL SELECT * FROM subsidy_income_rows
)
SELECT ar.accounting_group_id,
  COALESCE(SUM(CASE WHEN ar.approval_status IN ('refunded', 'receipt_received', 'received') AND ar.amount < 0 THEN ABS(ar.amount) ELSE 0 END), 0)::numeric,
  COALESCE(SUM(CASE WHEN ar.approval_status IN ('pending', 'accepted', 'approved') AND ar.amount < 0 THEN ABS(ar.amount) ELSE 0 END), 0)::numeric,
  COALESCE(SUM(CASE WHEN ar.amount > 0 AND ar.approval_status <> 'rejected'
                     AND (NOT ar.is_subsidy_grant OR ar.approval_status = 'received')
                    THEN ar.amount ELSE 0 END), 0)::numeric
FROM all_rows AS ar
WHERE ar.accounting_group_id IS NOT NULL
  AND public.can_read_group(ar.accounting_group_id)
GROUP BY ar.accounting_group_id;
```

Equivalence argument for flag-off parity: with every item legacy and no
links, `is_subsidy_grant` is always false, `hidden_fk_items` equals the old
`processed_subsidy_ids` plus 未執行 items with `actual > 0`, and the only new
rows are the 未執行 virtual expenses. `v_ledger_transactions` (raw view, not
used by the app) is not an aggregation and is not changed. There is no other
club-wide or budget aggregation in SQL.

### 5.3 TS: `synthesizeLedgerRows` and `readLedgerTransactions` (release 4b)

File layout: `lib/ledger.ts` is 352 lines; move the subsidy synthesis into a
new `lib/ledger-subsidy.ts` (rules, label constants, `synthesizeLedgerRows`,
`summarizeTransactionSubsidyLinks`) and re-export `synthesizeLedgerRows`
from `lib/ledger.ts` so existing imports keep working.

Types (additive, optional, so existing fixtures compile):

```ts
export type SubsidyLedgerMode = "legacy_virtual" | "linked";
export type TransactionSubsidyLink = {
  role: "purchase" | "grant";
  items: { id: string; name: string | null; status: string | null }[];
};
// TransactionRow and LedgerTransaction gain:
//   subsidy_status?: string | null;               // virtual 未執行 row only
//   subsidy_link?: TransactionSubsidyLink | null;  // real linked rows only
// SubsidyItemData gains: ledger_mode?: SubsidyLedgerMode | null; actual_amount: number | null
```

`synthesizeLedgerRows(txRows, subsidyData, requestedGroupId)`:

1. `legacyItems` = items with `ledger_mode !== "linked"` and status in the
   five legacy statuses.
2. `hiddenFkIds` = legacy items with `status !== "unexecuted"` or
   `(Number(actual_amount) || 0) > 0`.
3. Keep `txRows` whose `subsidy_item_id` is null or not in `hiddenFkIds`.
4. For each legacy item: `actual = Number(item.actual_amount) || 0`,
   `approved = Number(item.approved_amount) || 0`; group and receipt from the
   first FK transaction as today.
   - `actual > 0` and status ≠ `unexecuted`: existing expense row, unchanged.
   - `actual > 0` and status = `unexecuted`: expense row with
     `id: subsidy-expense-<id>`, `date: item.created_at`, `amount: -actual`,
     `approval_status: "refunded"`, `is_subsidy: true`, `subsidy_id`,
     `subsidy_status: "unexecuted"`, and the label in 5.4.
   - `approved > 0` and status ≠ `unexecuted`: existing income row, unchanged.
5. Sort by date descending (unchanged).

`readLedgerTransactions` (`lib/ledger-data.ts`):

- Subsidy query: select adds `ledger_mode`; filter becomes
  `.in("status", ["approved", "receipt_received", "receipt_submitted", "paid", "unexecuted"])`
  plus `.eq("ledger_mode", "legacy_virtual")`. A query error returns
  `{ error: "データの取得に失敗しました" }` (fail closed, D11).
- New links query, in the same `Promise.all`:
  `from("subsidy_item_links").select("transaction_id, role, subsidy_item_id, subsidy_items(name, status), transactions!inner(accounting_group_id, fiscal_year_id)")`
  filtered by `transactions.accounting_group_id = requestedGroupId` and, when
  given, `transactions.fiscal_year_id = fyYear`. If the embedded filter does
  not type-check, query `.in("transaction_id", ids)` in chunks of at most 100
  ids instead. Error → same fail-closed error.
- `summarizeTransactionSubsidyLinks(links)` returns
  `Map<transactionId, TransactionSubsidyLink>` (one entry per transaction,
  items de-duplicated by id, order by item name). Attach as `subsidy_link`
  to each real row. Items hidden by RLS appear as `{ name: null, status: null }`.

Totals (`lib/ledger.ts`): add one shared predicate
`isUncountedSubsidyGrant(row) = row.subsidy_link?.role === "grant" &&
row.approval_status !== "received"`; `filterForAggregation` always drops such
rows (affects `calculateIncomeTotal`, `calculateLedgerTotals`, and the
income of `calculateClubLedgerSummary`). Wallet balances are unchanged
(pending rows are already excluded; #67 is out of scope). With no links this
predicate never matches, so flag-off totals only change by the 未執行 rows.

UI (`components/ledger/ledger-desktop-table.tsx`, `ledger-mobile-cards.tsx`):
extract `components/ledger/subsidy-row-badge.tsx` and use it in both views.

| Row | Badge | Status cell |
|---|---|---|
| Legacy virtual expense/income (4 statuses) | 「支援金」 (unchanged) | unchanged |
| Legacy virtual 未執行 expense | 「支援金対象外（未執行）」 | `StatusBadge domain="subsidy" status={row.subsidy_status}` → 未執行 |
| Real purchase, at least one linked item not 未執行 | 「支援金: {name}」, or 「支援金: {name} ほか{n}件」 | ordinary `ApprovalActions` |
| Real purchase, every linked item 未執行 | 「支援金対象外（未執行）」 | ordinary |
| Real grant | 「支援金入金: {name}」 (same multi-item form) | ordinary (DB refuses Data API approval changes, T5; PR7 adds the UI) |

Audit-log label: `lib/audit-log-display.ts` adds
`subsidy_item_links: "支援金の紐づけ"`.

### 5.4 Label for the legacy 未執行 virtual row (proposal, see Q1)

| Field | Today (`[支援金支出]`) | Proposed for 未執行 |
|---|---|---|
| `description` | `[支援金支出] {name}` | `[未執行] {name}` |
| `remarks` | `支援金対象の支出` | `支援金の対象外（未執行）。購入額を班の支出として計上` |
| Badge | 支援金 | 支援金対象外（未執行） |
| Status cell | raw `refunded` (D14) | 未執行 |

Put the three strings in `lib/ledger-subsidy.ts` constants; tests assert them.

### 5.5 Worked scenarios (shared by pgTAP and vitest; same numbers)

Group G, FY F. Legacy unless stated.

| # | Fixture | Expected (expenses / pending / income) and rows |
|---|---|---|
| A1 | approved, actual 1200, approved 1500 | 1200 / 0 / 1500; rows: expense + income (unchanged) |
| A2 | receipt_received, actual 600, approved 750 | 600 / 0 / 750 (PR1 behaviour kept) |
| A3 | paid, actual 1000, approved 800, FK tx −1000 refunded | 1000 / 0 / 800; FK tx hidden |
| U1 | unexecuted, actual 2198, approved 2000 | 2198 / 0 / 0; one row `[未執行] …` |
| U2 | unexecuted, actual 0, approved 2000 | 0 / 0 / 0; no row |
| U3 | unexecuted, actual NULL | 0 / 0 / 0; no row |
| U4 | unexecuted, actual 500, FK tx −500 refunded | 500 / 0 / 0; FK tx hidden (counted once) |
| U5 | unexecuted, actual 0, FK tx −700 refunded | 700 / 0 / 0; FK tx shown |
| U6 | unexecuted, actual 900, item in a past FY (`is_current = false`) | counted in that FY: 900 / 0 / 0 |
| U7 | unexecuted, actual 900, soft-deleted | nothing |
| L1 | linked approved item, actual 5000, approved 4000, no links | 0 / 0 / 0; no virtual rows |
| L2 | linked items X, Y; one purchase tx −12000 approved, links X 7000 + Y 5000 | 0 / 12000 / 0; one row (not 24000) |
| L3 | L2 tx moved to refunded | 12000 / 0 / 0 |
| L4 | grant tx +6000 pending, link X 6000 | income 0 |
| L5 | same grant tx received | income 6000 |
| L6 | purchase tx rejected | 0 / 0 / 0 |
| L7 | linked item 未執行 with purchase tx −3000 refunded | 3000 / 0 / 0; badge 支援金対象外（未執行） |
| M1 | A1 + U1 + L2 in one group | 3398 / 12000 / 1500 |

---

## 6. Feature flag

| Aspect | Decision |
|---|---|
| Storage | `public.system_config`, key `subsidy_linked_ledger_enabled`, text `'true'` / `'false'`. Readable by authenticated users (existing policy), writable by admin only (existing `system_config_admin_all`), audited by the existing row trigger. |
| Default | `'false'` (migration 4a). Missing row or any value other than exactly `'true'` = off. |
| Reader | SQL: `private.subsidy_linked_ledger_enabled()`. TS: none in PR4 (no UI is gated yet); PR5 adds `lib/feature-flags.ts`. |
| Gates in PR4 | Only the `ledger_mode` of items created through the Data API (S1). |
| Gates later | PR5: 「購入を記録」, the 内訳 section, `record_subsidy_purchase` / `link_existing_subsidy_purchase` refuse when off. PR7: grant RPCs. |
| Never gated | Aggregation (always data-driven by `ledger_mode` and links), the 未執行 rule, all guards and invariants. Turning the flag off after linked items exist only stops new ones; existing linked items stay correct. |
| Enable condition | PR2 (`set_subsidy_status` + `version`), PR5, PR6 and PR7 released. Enabling earlier is fail-closed, not silent: new linked items cannot change status through the Data API (S4). |

Flag-off acceptance: with the flag off, the only observable change after 4b
is the 未執行 rule (scenario table U1–U7 and the prod numbers in 7.4).

---

## 7. Migration file plan and release order

### 7.1 Files

| Release | File | Content |
|---|---|---|
| 4a | `supabase/migrations/20261208100000_subsidy_pr4_link_foundation.sql` | 3.1–3.4, 4.1–4.6 (columns, links table, privileges, RLS, audit allowlist + trigger, flag row, helpers, both guards, invariant triggers, `delete_group_year_data`). |
| 4a | `lib/database.types.ts` | Regenerated with Supabase CLI **2.120.0** (CI pin; 2.121 adds a known view-nullability drift). Types only; no runtime effect. |
| 4b | `supabase/migrations/20261208110000_subsidy_pr4_budget_usage_dual_mode.sql` | 5.2 `get_budget_usage`. |
| 4b | `lib/ledger.ts`, new `lib/ledger-subsidy.ts`, `lib/ledger-data.ts`, `components/ledger/ledger-desktop-table.tsx`, `components/ledger/ledger-mobile-cards.tsx`, new `components/ledger/subsidy-row-badge.tsx`, `lib/audit-log-display.ts`, `app/(authenticated)/budget/actions.ts` (23503 mapping) | 5.3, 4.6. |

Timestamps must sort after `20261207100000`; adjust if another migration
lands first.

### 7.2 Compatibility matrix

| Deployed app | DB | Result |
|---|---|---|
| current (pre-PR4) | 4a | Works unchanged: new inserts become `legacy_virtual`; `updateSubsidyItem`/`updateSubsidyStatus` touch only legacy items (S3/S4 do not fire); no links exist so T3–T7 never fire; `delete_group_year_data` finds no links. Zero visible change. |
| 4b app | 4a only | Works: columns and links table exist. Budget page lacks the 未執行 expense until 4b's migration is approved (ledger page already shows it). |
| 4b app | 4a + 4b | Target state. |
| current app | 4a + 4b | Only if the app is rolled back: budget page counts 未執行, ledger page does not. Safe (no linked data with the flag off). |
| 4b app | pre-4a | **Breaks** the ledger page (unknown column `ledger_mode`, missing table) — fail closed. Must not happen; hence 4a first. |

### 7.3 PR2 dependency verdict

**No hard dependency.** PR4 neither calls `set_subsidy_status` nor needs
`version`: aggregation reads `status`, the guards and invariants are
independent of how status changes, and with the flag off no linked item or
link exists. PR2 is a hard prerequisite for **enabling the flag** (S4 blocks
Data API status / 算定額 changes on linked items, and consult-class
transitions of linked items can only be blocked by PR2's transition table)
and for PR5 (its RPCs take `p_expected_items` with `version`). See Q2.

### 7.4 Release order verdict

1. **Release 4a (DB foundation).** PR to develop → staging; release PR to
   main; user approves the Production DB deploy. Old app keeps working
   (7.2). After deploy, read-only checks: every item `legacy_virtual`, 0
   links, flag row `'false'`, triggers and policies present,
   `delete_group_year_data` still contains `public.is_tier7()`.
2. **Before 4b**, read-only prod checks (user or main agent via MCP):
   ```sql
   -- Q-a: legacy 未執行 with actual > 0 (expect FY2026: 10 items, 43,837 yen; FY2025: 0)
   SELECT si.fiscal_year_id, si.accounting_group_id, count(*), sum(si.actual_amount)
   FROM public.subsidy_items si
   WHERE si.deleted_at IS NULL AND si.ledger_mode = 'legacy_virtual'
     AND si.status = 'unexecuted' AND COALESCE(si.actual_amount, 0) > 0
   GROUP BY 1, 2 ORDER BY 1, 2;
   -- Q-b: FK transactions pointing at 未執行 items (expect 0)
   SELECT count(*) FROM public.transactions t
   JOIN public.subsidy_items si ON si.id = t.subsidy_item_id
   WHERE si.status = 'unexecuted' AND t.deleted_at IS NULL;
   ```
   Data action for the user (not code): 2 FY2026 未執行 items have a receipt
   file but `actual_amount = 0`; 会計 should enter the actual amounts if they
   were bought, otherwise they stay out of the ledger by rule.
3. **Release 4b (aggregation + app).** Code and the 4b migration ship
   together; approve the DB deploy right after the main merge. During the
   approval wait the budget page lags the ledger page by the 未執行 amounts
   only. After deploy: FY2025 budget usage identical to before; FY2026
   `expenses` per group increased by exactly Q-a's per-group sums; income and
   pending unchanged.

Rollback: the app can roll back to pre-PR4 at any time while the flag is off
(no linked data). Once linked items exist, the rollback target must be a
dual-mode app (design §9.6).

---

## 8. Tests

Implementer acceptance (all must pass):

```bash
npm run lint && npm run typecheck && npx vitest run && npm run build
npx supabase db reset --local && npx supabase db lint --local && npx supabase test db --local
npm run db:types   # with CLI 2.120.0; git diff --exit-code lib/database.types.ts
E2E_PORT=3100 npm run e2e   # once at the end; export SUPABASE_URL, NEXT_PUBLIC_SUPABASE_URL,
                            # NEXT_PUBLIC_SUPABASE_ANON_KEY, SUPABASE_SERVICE_ROLE_KEY from
                            # `npx supabase status -o env` before build/e2e
```

Existing suites must stay green without weakening; in particular
`read_visibility`, `temp_password_gate`, `audit_log_expansion`,
`definer_search_path`, `transaction_wallet_permissions`,
`transaction_db_guards`, `subsidy_applicant_writes`,
`subsidy_rejected_transition`, `privileged_mutation_rpcs`.

### 8.1 pgTAP (new files in `supabase/tests/database/`)

Fixtures as the migration owner; dedicated FYs 2091 (current-like) and 2090
(past, `is_current = false`) and uuid prefix `f9040000-…` to avoid
collisions; switch actors with `SET LOCAL ROLE authenticated` +
`request.jwt.claims` as in `subsidy_rejected_transition.test.sql`.

**`subsidy_links_schema.test.sql` (4a)**
- columns, types, defaults, NOT NULL of `ledger_mode`, `filing_locked` and
  every links column; CHECK names exist; UNIQUE and index on `transaction_id`.
- an owner insert that omits both columns gets `legacy_virtual` / `false`;
  no row in the table has another value after reset.
- privileges: authenticated has SELECT only; anon and service_role have
  none; RLS enabled; the three policies exist.
- `audit_row_change` trigger on links; an owner INSERT/UPDATE/DELETE on a link
  writes `audit_logs` rows with `table_name = 'subsidy_item_links'`,
  `record_id = id::text`, `source = 'db_trigger'`.
- new definer helpers: owner `postgres`, `search_path=''`, no EXECUTE for
  anon; flag row exists with `'false'`.
- `delete_group_year_data` definition still contains `public.is_tier7()`.

**`subsidy_links_rls.test.sql` (4a)**
- SELECT visibility per actor on fixtures in an open group, a restricted
  group and the club group: applicant (own item, 会計-created grant visible),
  open-group member, restricted-group member, restricted non-member (0 rows),
  部長, 会計, admin (also links of a soft-deleted transaction), Tier 7 own vs
  other, password-pending (0 rows), anon (permission denied).
- INSERT / UPDATE / DELETE on links denied (`42501`) for member, 会計, admin
  and Tier 7; service_role denied.

**`subsidy_links_guards.test.sql` (4a)**
- S1: Data API insert by an applicant with the flag `'false'` → `legacy_virtual`;
  flag `'true'` → `linked`; flag `'TRUE'`, `'yes'`, `''` and a deleted
  row → `legacy_virtual` (`system_config.value` is NOT NULL); client-supplied `ledger_mode = 'linked'`
  with flag off → stored as `legacy_virtual`; `filing_locked = true` on
  insert → `42501`.
- S3: 会計 and admin Data API update of `ledger_mode` / `filing_locked` → `42501`.
- S4: on a linked item, 会計/admin Data API change of `status`,
  `approved_amount`, `actual_amount`, `receipt_url` → `42501`; unchanged
  values resent → allowed; same changes on a legacy item → allowed
  (regression for the manage page).
- S5/S6: owner (trusted) `filing_locked` true→false → `42501`;
  linked→legacy with links → `42501`; legacy→linked as owner → allowed.
- T1: 会計 sets `subsidy_item_id` to a linked item → `42501`; to a legacy
  item → allowed (unchanged behaviour).
- T3/T4: on a linked purchase, member owner (pending), 会計 and admin: DELETE
  → `42501`; changing amount / kind / group / fiscal_year_id / date /
  receipt_url / deleted_at → `42501`; description / remarks → allowed.
- Approval on a linked purchase: 会計 approves another user's row → allowed;
  会計 own row → refused by the existing guard (no self-approval).
- T5: 会計 changes `approval_status` on a grant transaction → `42501`.
- T6/T7: item `filing_locked = true` (owner fixture): admin and owner
  (trusted) amount change / delete → `42501`; 会計 `approved → refunded` →
  allowed; `approved → rejected` → `42501`. Same with item `paid` and with a
  received grant.
- Unlinked transactions: one regression each for member edit, 会計 approve,
  admin delete — unchanged.
- Invariants (owner inserts, checked at commit via `SET CONSTRAINTS ALL
  IMMEDIATE` inside `throws_ok`): purchase link on income tx (I2), on a
  transfer (I1), purchase sum > |amount| (I3), grant sum ≠ amount (I3),
  item in another group (I4), tx with `subsidy_item_id` (I5), link to a
  legacy item (I6), link to a soft-deleted item, mixed roles on one tx,
  changing a linked tx amount below the allocation sum, changing a linked
  item's group, changing a link's `transaction_id`. Each → `23514`. Boundary:
  purchase sum = |amount| → passes; grant sum = amount → passes.
- Hard delete of a linked item / transaction as owner → `23503`.
- `delete_group_year_data`: 会計 (current FY) with links → `23503`; without
  links → unchanged deletion; admin past FY with links → `23503`; Tier 7 →
  `42501` (guard preserved).

**`subsidy_budget_usage_dual_mode.test.sql` (4b)**
- Every scenario A1–A3, U1–U7, L1–L7, M1 from 5.5, called as a 会計 actor.
- Legacy parity: for a fixture with all statuses, compare the new result to
  an inline copy of the 20261204180000 formula; `pending` and `income`
  equal; `expenses` differ by exactly the 未執行 `actual > 0` sum.
- Past FY: U6 counted in FY 2090.
- Access preamble unchanged: null UID, password-pending, Tier 7 → `42501`;
  restricted group omitted for a non-member; anon has no EXECUTE.

### 8.2 vitest

**`tests/lib/ledger.test.ts` (extend)** — `synthesizeLedgerRows`:
- U1/U2/U3: 未執行 actual > 0 / 0 / null → one row with the 5.4 label,
  `subsidy_status "unexecuted"`, amount −actual, no income row / no row / no row.
- U4/U5: FK hiding only when the virtual row exists.
- item without `ledger_mode` behaves as legacy (old fixtures).
- L1: linked item with actual/approved → no rows; its FK-free transactions
  pass through.
- past FY: rule applied when `subsidy_data` FY differs (no FY logic in TS).
- existing four-status cases unchanged (keep current tests as they are).
- totals: `calculateLedgerTotals` and `calculateClubLedgerSummary` exclude a
  grant-linked row unless `received`; purchase-linked rows counted once.

**`tests/lib/ledger-subsidy.test.ts` (new)** —
`summarizeTransactionSubsidyLinks`: one entry per transaction for a two-item
receipt, de-duplication of a repeated item, RLS-hidden item
(`name: null`), grant vs purchase role carried through, empty input.

**`tests/lib/ledger-data.test.ts` (extend)**:
- subsidy query filter includes `unexecuted` and `.eq("ledger_mode", "legacy_virtual")`.
- links query issued with group (and FY) filters; returned links attached as
  `subsidy_link`.
- subsidy query error → `{ error }` (fail closed); links query error → `{ error }`.
- flag-off parity: no links → rows identical to the pre-PR4 output except
  the 未執行 row.

**`tests/components/subsidy-row-badge.test.ts` (new)** —
`renderToStaticMarkup`: 支援金 for legacy virtual rows; 支援金対象外（未執行） for
the 未執行 virtual row and for a purchase whose items are all 未執行;
「支援金: A ほか1件」 for a two-item purchase; 「支援金入金: A」 for a grant;
no badge for an ordinary row.

**`tests/actions/budget-actions.test.ts` (extend)** — `deleteGroupYearData`
maps RPC `23503` to the new message; other codes unchanged.

**`tests/lib/audit-log-display.test.ts` (extend)** — `subsidy_item_links`
label and accepted as a `table` filter value.

E2E: no new spec required; run the full suite once.

---

## 9. Docs to update (release 4b, Japanese, `docs/manual/**`)

- `docs/manual/business-flows/flows.md`
  - §3 bullet at line 183 lists only `approved`・`receipt_submitted`・`paid`;
    `receipt_received` was added by PR1 → list the five legacy statuses and
    state the 未執行 rule (actual > 0 only, no income, all FYs, label).
  - Line 181 code references: point to `lib/ledger-subsidy.ts` and
    `lib/ledger-data.ts` new lines.
  - 「支援金と出納帳の関係」: "実装は未着手" → PR4 で土台（紐づけ表・DB の
    ガード・集計の両対応）を入れ、機能フラグはオフ。
  - 「現状との差異」 row 1 is stale: its 「領収書受領済の間は一時的に消え」
    part was fixed by PR1, and the cited `20260612120000…:164/189/201` is no
    longer the live definition. After 4b the 未執行 part is fixed too → move
    the row to 解消した差異 (PR1 + PR4). Row 2: reword to "紐づけ表は PR4 で
    用意済み、購入を記録する経路は PR5".
- `docs/manual/business-flows/by-screen.md` lines 252, 254, 260, 265, 268:
  still say 未執行 deletes related transactions and list three statuses
  (stale since PR1); update to the PR4 behaviour.
- `docs/manual/business-flows/by-role.md` line 197: same stale 未執行 note.
- `docs/manual/project-status/features.md` line 61 (仮想行 note: add
  dual-mode and 未執行), lines 83/94 (`get_budget_usage` semantics).
- `docs/manual/security/visibility-policy.md`: add a 支援金の紐づけ row
  (transaction OR item visibility; no direct writes).

---

## 10. Risks

| Risk | Impact | Mitigation |
|---|---|---|
| Re-created functions drop live logic (`audit_row_change` body, the injected Tier 7 guard in `delete_group_year_data`) | Silent loss of audit coverage or of the Tier 7 refusal | Copy from `pg_get_functiondef` after reset; pgTAP asserts `is_tier7()` presence and audit rows for every audited table still written. |
| Flag enabled before PR2/PR5–PR7 | New items become `linked` with no purchase path and no status path | Fail closed (S4); flag description says when to enable; admin-only write, audited. |
| Releasing 4b app before 4a DB | Ledger page error | Two-release order (7.4); 4b CI runs against migrations that include 4a. |
| 未執行 rule changes FY2026 budget numbers (+43,837 yen across groups) | Users notice higher expenses | Expected per user decision; give 会計 the Q-a per-group list before release. |
| Concurrent link writes / lock races (future RPCs) | Over-allocation, edits after lock | Invariant function locks the transaction row; guard helper takes `FOR SHARE` on items; PR5+ RPCs must lock transactions first (id order), then items (id order) — the same order as the guard helper; the reverse order deadlocks (40P01). Add two-session concurrency tests in PR5/PR6 (Codex review 2026-12-07). |
| Deferred invariant errors surface at COMMIT with `23514` | Generic UI error | Acceptable in PR4 (no app writer); PR5 RPCs pre-validate and map errors. |
| Existing ledger UI still offers edit/delete on linked rows | DB refusal with a generic error | No linked rows while the flag is off; PR5 switches the UI to the RPCs. |
| Group-ledger totals still include pending/rejected rows; club wallet balances not cumulative (#67) | Pre-existing inconsistency with `get_budget_usage` | Out of scope (design §4 / §12 item 9). |
| Raw `refunded` status label on legacy virtual rows (D14) | Cosmetic | Out of scope; fix with #146 or a follow-up. |
| Links RLS `EXISTS` cost on large ledgers | Slower ledger reads | Index on `transaction_id`, UNIQUE on item; links are few. |

---

## 11. Open decisions for the user

### Q1. Wording for the legacy 未執行 virtual row

| Option | Content | Pros | Cons |
|---|---|---|---|
| **A (recommended)** | 摘要 `[未執行] {品名}`, 備考 「支援金の対象外（未執行）。購入額を班の支出として計上」, バッジ 「支援金対象外（未執行）」, 状態 「未執行」 | Matches the badge already chosen for linked items (design §4); never reads as subsidy-funded; the status cell shows a real label instead of raw `refunded` | New wording that 会計 has to learn |
| B | Keep `[支援金支出] {品名}`, change only 備考 to 「未執行のため支援金なし」 | Smallest change; same prefix as other subsidy rows | The prefix still suggests the subsidy paid it, which the 2026-12-07 decision rules out |
| C | 摘要 `[部費負担] {品名}` | States who pays | Asserts 部費 even when the group may later handle it differently (flows.md says 「部費で賄うことがある」); differs from the linked-item badge |

### Q2. Where PR2 (`set_subsidy_status`) sits in the series

PR4 does not need PR2, but enabling the flag does (7.3).

| Option | Content | Pros | Cons |
|---|---|---|---|
| **A (recommended)** | Do PR2 next, in parallel with PR5; enable the flag only after PR2, PR5, PR6, PR7 | Keeps each PR reviewable; consult-class transitions of linked items are blocked from the first linked item; PR5's `p_expected_items` can use `version` | One more PR before the feature is visible |
| B | Fold PR2 into PR6 (status RPC together with the receipt/filing lock) | One fewer PR; transition rules land next to the preconditions they check | PR5 must ship without `version` (status-only optimistic checks) or wait for PR6; PR6 becomes large |
| C | Drop PR2 for linked items; relax S4 so 会計 changes linked status through the existing form | Fastest path to a usable feature | Consult transitions (e.g. → 受領済 without a payment) cannot be blocked, contradicting the 2026-12-03 decision 2; no version check; not fail closed |
