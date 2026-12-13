import { beforeEach, describe, expect, it, vi } from "vitest";
import { revalidatePath } from "next/cache";
import { createSupabaseMock, writesTo, type QueryCall, type QueryResult } from "../helpers/supabase-mock";

const ACTOR_ID = "11111111-1111-4111-8111-111111111111";
const ITEM_ID = "33333333-3333-4333-8333-333333333333";
const GROUP_ID = "44444444-4444-4444-8444-444444444444";
const OTHER_GROUP_ID = "55555555-5555-4555-8555-555555555555";

type ItemFacts = { status: string; filing_locked: boolean; ledger_mode: string; accounting_group_id: string; applicant_id: string; requested_amount: number };
let item: ItemFacts;
let linkCount: number;
let statusResult: Record<string, unknown> | null;
let writeError: { code: string; message: string } | null;

const linkedResult = (args: Record<string, unknown>) => ({
  schema_version: 1, id: ITEM_ID, ledger_mode: "linked", from: args.p_expected_from, to: args.p_to,
  version: 5, result_version: 6, class: "allow", can_execute: true, dry_run: args.p_dry_run, applied: !args.p_dry_run,
  idempotent: false, reason_required: false, effective_approved_amount: 10000,
  effects: {
    transactions: "unchanged", amount_fields: "preserved", receipt_fields: "preserved",
    filing_locked_before: false, filing_locked_after: false, legacy_ledger_may_change: false, filing_snapshot: "none",
  },
  warnings: ["linked_purchases_preserved", "partial_purchase"],
  blockers: [],
  linked: {
    purchase_link_count: 1, confirmed_count: 1, confirmed_total: 9000, pending_count: 0, invalid_count: 0,
    rejected_count: 0, requested_amount: 12000, approved_amount: 10000, partial_purchase: true,
    partial_acknowledgement_required: true, grant_link_count: 0, filing_count: 0, next_filing_no: 1,
  },
});

function resolveQuery(call: QueryCall): QueryResult {
  if (call.table === "set_subsidy_status") {
    return { data: statusResult ?? linkedResult(call.payload as Record<string, unknown>) };
  }
  if (call.table === "soft_delete_subsidy_item") return writeError ? { error: writeError } : { data: ITEM_ID };
  if (call.table === "subsidy_item_links") return { data: Array.from({ length: linkCount }, (_, index) => ({ id: `${index}` })) };
  if (call.table === "subsidy_items" && call.op === "select") {
    return { data: { receipt_url: null, evidence_url: null, ...item } };
  }
  if (call.table === "subsidy_items" && call.op === "update") {
    return writeError ? { error: writeError } : { data: [{ id: ITEM_ID, version: 9 }] };
  }
  return {};
}

let db: ReturnType<typeof createSupabaseMock>;

vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn(), unstable_cache: (fn: unknown) => fn }));
vi.mock("@/lib/system-config", () => ({}));
vi.mock("@/lib/receipt-storage", () => ({ removeReplacedReceipt: vi.fn() }));
vi.mock("@/lib/auth/context", () => ({
  resolveAuthWithRoles: vi.fn(async () => ({
    ok: true,
    context: { supabase: db.client, user: { id: ACTOR_ID }, userId: ACTOR_ID, profileId: ACTOR_ID, studentNumber: null },
    access: { roles: [], isTier7: false, isAdmin: true, hasAccountingRole: false, canManageMembers: true, groupRoleTypes: {} },
  })),
}));

const LINKED_CONTENT_LOCKED_MESSAGE = "購入が紐付いている申請は、会計グループ・申請者・年度を変更できません。申請額は審査通過前のみ変更できます";

const { updateSubsidyStatus, updateSubsidyItem, deleteSubsidyItem } = await import(
  "@/app/(authenticated)/subsidies/manage/actions"
);

beforeEach(() => {
  vi.clearAllMocks();
  db = createSupabaseMock(resolveQuery);
  item = { status: "approved", filing_locked: false, ledger_mode: "linked", accounting_group_id: GROUP_ID, applicant_id: ACTOR_ID, requested_amount: 12000 };
  linkCount = 1;
  statusResult = null;
  writeError = null;
});

const statusInput = { id: ITEM_ID, expectedFrom: "approved", expectedVersion: 5, to: "receipt_received" };

describe("updateSubsidyStatus with linked items", () => {
  it("passes the partial acknowledgement and reports a committed linked change as success", async () => {
    const result = await updateSubsidyStatus({ ...statusInput, partialPurchaseConfirmed: true, dryRun: false });
    expect(result).toMatchObject({ success: true, result: { applied: true, linked: { confirmed_total: 9000 } } });
    expect(db.calls[0].payload).toMatchObject({ p_partial_purchase_confirmed: true, p_dry_run: false });
    expect(revalidatePath).toHaveBeenCalled();
  });

  it("omits the acknowledgement when it was not given (RPC default NULL)", async () => {
    await updateSubsidyStatus({ ...statusInput, dryRun: true });
    expect((db.calls[0].payload as Record<string, unknown>).p_partial_purchase_confirmed).toBeUndefined();
    expect(revalidatePath).not.toHaveBeenCalled();
  });

  it("refuses a result for another item or target", async () => {
    statusResult = { ...linkedResult({ p_expected_from: "approved", p_to: "unexecuted", p_dry_run: true }) };
    expect(await updateSubsidyStatus({ ...statusInput, dryRun: true })).toMatchObject({ errorKey: "unknown" });
  });

  it("rejects a non-boolean acknowledgement before the RPC", async () => {
    expect(await updateSubsidyStatus({ ...statusInput, partialPurchaseConfirmed: "yes" as unknown as boolean, dryRun: true })).toEqual({ error: "入力データが不正です" });
    expect(db.calls).toHaveLength(0);
  });
});

describe("manager item edits under the PR6 locks", () => {
  it("allows only 備考 on a filed item and refuses anything else before writing", async () => {
    item = { ...item, filing_locked: true };
    expect(await updateSubsidyItem(ITEM_ID, { remarks: "支援課へ再確認済み" })).toMatchObject({ success: true });
    expect(writesTo(db.calls, "subsidy_items")[0].payload).toEqual({ remarks: "支援課へ再確認済み" });

    db.calls.length = 0;
    expect(await updateSubsidyItem(ITEM_ID, { remarks: "x", name: "changed" })).toEqual({
      error: "支援課へ提出済みの申請内容は変更・削除できません（備考を除く）",
    });
    expect(writesTo(db.calls, "subsidy_items")).toHaveLength(0);
  });

  it("refuses group, applicant and amount changes on a linked item with purchases", async () => {
    for (const updates of [{ accounting_group_id: OTHER_GROUP_ID }, { requested_amount: 13000 }, { applicant_id: GROUP_ID }]) {
      db.calls.length = 0;
      expect(await updateSubsidyItem(ITEM_ID, { name: "same", ...updates })).toEqual({
        error: LINKED_CONTENT_LOCKED_MESSAGE,
      });
      expect(writesTo(db.calls, "subsidy_items")).toHaveLength(0);
    }
  });

  it.each(["pending", "accounting_received", "application_in_progress"])("lets 会計 change the 申請額 of a linked item with purchases while it is %s, but not its group or applicant (#215)", async (status) => {
    item = { ...item, status };
    expect(await updateSubsidyItem(ITEM_ID, { name: "same", requested_amount: 13000 })).toMatchObject({ success: true });
    expect(writesTo(db.calls, "subsidy_items")[0].payload).toEqual({ name: "same", requested_amount: 13000 });
    for (const updates of [{ accounting_group_id: OTHER_GROUP_ID }, { applicant_id: GROUP_ID }]) {
      db.calls.length = 0;
      expect(await updateSubsidyItem(ITEM_ID, { ...updates, requested_amount: 13000 })).toEqual({ error: LINKED_CONTENT_LOCKED_MESSAGE });
      expect(writesTo(db.calls, "subsidy_items")).toHaveLength(0);
    }
  });

  it.each(["approved", "receipt_received", "receipt_submitted", "paid"])("keeps the 申請額 locked once the item is %s", async (status) => {
    item = { ...item, status };
    expect(await updateSubsidyItem(ITEM_ID, { requested_amount: 13000 })).toEqual({ error: LINKED_CONTENT_LOCKED_MESSAGE });
    expect(writesTo(db.calls, "subsidy_items")).toHaveLength(0);
  });

  it("lets unchanged values, link-less linked items and legacy items through", async () => {
    expect(await updateSubsidyItem(ITEM_ID, { accounting_group_id: GROUP_ID, requested_amount: 12000, name: "renamed" })).toMatchObject({ success: true });
    linkCount = 0;
    expect(await updateSubsidyItem(ITEM_ID, { requested_amount: 13000 })).toMatchObject({ success: true });
    item = { ...item, ledger_mode: "legacy_virtual" };
    linkCount = 1;
    expect(await updateSubsidyItem(ITEM_ID, { requested_amount: 14000 })).toMatchObject({ success: true });
  });

  it("maps the DB guard errors on update and delete", async () => {
    writeError = { code: "42501", message: "subsidy_item_linked_content_locked" };
    item = { ...item, ledger_mode: "legacy_virtual" };
    expect(await updateSubsidyItem(ITEM_ID, { name: "x" })).toEqual({
      error: LINKED_CONTENT_LOCKED_MESSAGE,
    });
    writeError = { code: "42501", message: "subsidy_item_filing_locked" };
    expect(await deleteSubsidyItem(ITEM_ID)).toEqual({ error: "支援課へ提出済みの申請内容は変更・削除できません（備考を除く）" });
    writeError = { code: "42501", message: "subsidy_item_linked_delete_locked" };
    expect(await deleteSubsidyItem(ITEM_ID)).toEqual({
      error: "購入や入金が紐付いている申請は削除できません。実際に支出した購入は「未執行」にしてください。誤って紐付けた購入の場合だけ、購入を削除するか、管理者に紐付けの訂正を依頼してください",
    });
    writeError = { code: "42501", message: "something else" };
    expect(await deleteSubsidyItem(ITEM_ID)).toEqual({ error: "申請の削除に失敗しました" });
  });
});
