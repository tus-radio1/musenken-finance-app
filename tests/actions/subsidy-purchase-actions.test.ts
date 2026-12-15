import { beforeEach, describe, expect, it, vi } from "vitest";
import { revalidatePath } from "next/cache";
import { resolveAuthWithRoles } from "@/lib/auth/context";
import { removeReplacedReceipt } from "@/lib/receipt-storage";
import { buildRoleAccess } from "@/lib/roles/parse";
import { recordSubsidyPurchase, linkExistingSubsidyPurchase, updateLinkedPurchase, deleteLinkedPurchase, unlinkSubsidyPurchase, decideLinkedPurchase } from "@/app/(authenticated)/subsidies/purchase-actions";
import { createSupabaseMock } from "../helpers/supabase-mock";
vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn() }));
vi.mock("@/lib/auth/context", () => ({ resolveAuthWithRoles: vi.fn() }));
vi.mock("@/lib/receipt-storage", () => ({ removeReplacedReceipt: vi.fn() }));
const id = "11111111-1111-4111-8111-111111111111";
const item = "22222222-2222-4222-8222-222222222222";
const base = { transaction_id: id, expected_tx_version: 3, expected_items: [{ id: item, status: "approved" as const, version: 2 }] };
const allocations = [{ subsidy_item_id: item, allocated_amount: 12000 }];
const purchase = { date: "2026-12-08", amount: 15000, description: "mixed", accounting_group_id: item, receipt_url: `${id}/new.pdf`, remarks: null };
let rpcError: unknown = null;
let noop = false;
let replayed = false;
let malformed = false;
let throws = false;
let replayResult: Record<string, unknown> | null = null;
const db = createSupabaseMock((call) => {
  if (throws) throw new Error("network timeout");
  if (replayResult) return { data: replayResult };
  return { error: rpcError, data: malformed ? {} : { schema_version: 1, operation: call.table, transaction_id: id, transaction_version: 4,
    approval_status: "pending", items: base.expected_items, noop, replayed, old_receipt_url: `${id}/old.pdf`, new_receipt_url: `${id}/new.pdf` } };
});
const cases = [
  ["record_subsidy_purchase", () => recordSubsidyPurchase({ transaction_id: id, expected_items: base.expected_items, purchase, allocations })],
  ["link_existing_subsidy_purchase", () => linkExistingSubsidyPurchase({ ...base, allocations })],
  ["update_linked_purchase", () => updateLinkedPurchase({ ...base, changes: { description: "change" }, allocations: null, reason: "correction" })],
  ["delete_linked_purchase", () => deleteLinkedPurchase({ ...base, reason: "duplicate" })],
  ["unlink_subsidy_purchase", () => unlinkSubsidyPurchase({ ...base, reason: "duplicate" })],
  ["decide_linked_purchase", () => decideLinkedPurchase({ ...base, decision: "approve", financial_account_id: item, receipt_confirmations: [], reason: null })],
] as const;
beforeEach(() => {
  vi.clearAllMocks(); db.calls.length = 0;
  rpcError = null; noop = false; replayed = false; malformed = false; throws = false; replayResult = null;
  vi.mocked(resolveAuthWithRoles).mockResolvedValue({ ok: true, context: { supabase: db.client, userId: id, profileId: id }, access: buildRoleAccess([]) } as unknown as Awaited<ReturnType<typeof resolveAuthWithRoles>>);
});
describe.each(cases)("%s wrapper", (operation, action) => {
  it("uses the authenticated exact RPC and revalidates all six affected routes on mutation", async () => {
    expect(await action()).toMatchObject({ success: true });
    expect(db.calls[0]).toMatchObject({ table: operation, op: "rpc", payload: { p_transaction_id: id, p_expected_items: base.expected_items } });
    expect(vi.mocked(revalidatePath).mock.calls.map((c) => c[0])).toEqual(["/applications", "/ledger", "/budget", "/subsidies", "/subsidies/manage", "/"]);
    expect(removeReplacedReceipt).toHaveBeenCalledTimes(operation === "update_linked_purchase" ? 1 : 0);
  });
  it.each(["noop", "replayed"])("does not revalidate or clean up on %s", async (mode) => {
    noop = mode === "noop"; replayed = mode === "replayed";
    expect(await action()).toMatchObject({ success: true });
    expect(revalidatePath).not.toHaveBeenCalled(); expect(removeReplacedReceipt).not.toHaveBeenCalled();
  });
  it("refuses Tier 7 before RPC", async () => {
    const auth = await resolveAuthWithRoles();
    if (auth.ok) vi.mocked(resolveAuthWithRoles).mockResolvedValue({ ...auth, access: { ...auth.access, isTier7: true, isAdmin: true } });
    expect(await action()).toMatchObject({ error: "この購入を操作する権限がありません" }); expect(db.calls).toHaveLength(0);
  });
  it("validates RPC results and retains uploaded receipts for an uncertain outcome", async () => {
    malformed = true;
    expect(await action()).toMatchObject({ uncertain: true });
    expect(revalidatePath).not.toHaveBeenCalled(); expect(removeReplacedReceipt).not.toHaveBeenCalled();
  });
  it("maps stable conflicts and never exposes SQL", async () => {
    rpcError = { code: "55000", message: "subsidy_purchase_conflict" };
    expect(await action()).toMatchObject({ error: "購入内容が更新されています。再読み込みして確認し直してください", uncertain: false });
    expect(revalidatePath).not.toHaveBeenCalled();
  });
  it.each([
    ["42501", "receipt_not_owned", "自分でアップロードした書類だけ添付できます"],
    ["23514", "receipt_object_missing", "添付する書類が見つかりません。もう一度アップロードしてください"],
    ["23514", "receipt_object_invalid", "書類の形式またはサイズが正しくありません"],
    ["23514", "receipt_upload_unverified", "書類のアップロードが完了していません。もう一度アップロードしてください"],
  ])("shows the Japanese receipt message for %s %s instead of a generic failure", async (code, message, expected) => {
    rpcError = { code, message };
    expect(await action()).toEqual({ error: expected });
    expect(revalidatePath).not.toHaveBeenCalled(); expect(removeReplacedReceipt).not.toHaveBeenCalled();
  });
  it("retains receipts for unknown/network errors", async () => {
    throws = true;
    expect(await action()).toMatchObject({ uncertain: true }); expect(removeReplacedReceipt).not.toHaveBeenCalled();
  });
});
it("rejects unknown create fields and fractional yen without RPC", async () => {
  expect(await recordSubsidyPurchase({ transaction_id: id, expected_items: base.expected_items, allocations, purchase: { ...purchase, amount: 1.5 } })).toMatchObject({ errorKey: "subsidy_invalid_input" });
  expect(db.calls).toHaveLength(0);
});
it("keeps the same create UUID and receipt path across a timeout and retry", async () => {
  throws = true;
  expect(await cases[0][1]()).toMatchObject({ uncertain: true });
  throws = false;
  replayResult = { schema_version: 1, operation: "record_subsidy_purchase", transaction_id: id,
    transaction_version: 4, approval_status: "pending", items: base.expected_items, noop: false,
    replayed: true, old_receipt_url: `${id}/old.pdf`, new_receipt_url: `${id}/new.pdf` };
  const retry = await cases[0][1]();
  expect(retry).toEqual({ success: true, data: replayResult });
  expect(db.calls).toHaveLength(2);
  expect(db.calls[0].payload).toEqual(db.calls[1].payload);
  expect((db.calls[1].payload as { p_transaction_id: string }).p_transaction_id).toBe(id);
});
it("validates all maintenance and decision inputs before RPC", async () => {
  const forged = { ...base, reason: null, forbidden_field: true };
  expect(await deleteLinkedPurchase(forged)).toMatchObject({ errorKey: "subsidy_invalid_input" });
  expect(await linkExistingSubsidyPurchase({ ...base, allocations: [] })).toMatchObject({ errorKey: "subsidy_invalid_input" });
  expect(await updateLinkedPurchase({ ...base, changes: { amount: 0 }, allocations: null, reason: null })).toMatchObject({ errorKey: "subsidy_invalid_input" });
  expect(await decideLinkedPurchase({ ...base, decision: "reject", reason: "", financial_account_id: null, receipt_confirmations: [] })).toMatchObject({ errorKey: "subsidy_invalid_input" });
  expect(db.calls).toHaveLength(0);
});
it("uses only RPC-returned replacement paths", async () => {
  await cases[2][1]();
  expect(removeReplacedReceipt).toHaveBeenCalledWith({ oldPath: `${id}/old.pdf`, newPath: `${id}/new.pdf`, actorUserId: id });
});
it("refuses unauthenticated users without touching the RPC", async () => {
  vi.mocked(resolveAuthWithRoles).mockResolvedValue({ ok: false, error: "認証が必要です" });
  expect(await cases[0][1]()).toEqual({ error: "認証が必要です" });
  expect(db.calls).toHaveLength(0);
});
describe("unlinkSubsidyPurchase (issue #215 B2)", () => {
  it("sends exactly the four RPC arguments, with a null reason when none was given", async () => {
    expect(await unlinkSubsidyPurchase({ ...base, reason: null })).toMatchObject({ success: true });
    expect(db.calls[0]).toMatchObject({ table: "unlink_subsidy_purchase", op: "rpc", payload: {
      p_transaction_id: id, p_expected_tx_version: 3, p_expected_items: base.expected_items, p_reason: null } });
    expect(Object.keys(db.calls[0].payload as object).sort()).toEqual(["p_expected_items", "p_expected_tx_version", "p_reason", "p_transaction_id"]);
  });
  it("validates the input before the RPC: unknown fields, a missing version, empty expected items", async () => {
    expect(await unlinkSubsidyPurchase({ ...base, reason: null, forbidden_field: true } as never)).toMatchObject({ errorKey: "subsidy_invalid_input" });
    expect(await unlinkSubsidyPurchase({ transaction_id: id, expected_items: base.expected_items, reason: null } as never)).toMatchObject({ errorKey: "subsidy_invalid_input" });
    expect(await unlinkSubsidyPurchase({ ...base, expected_items: [], reason: null })).toMatchObject({ errorKey: "subsidy_invalid_input" });
    expect(await unlinkSubsidyPurchase({ ...base, reason: "x".repeat(1001) })).toMatchObject({ errorKey: "subsidy_invalid_input" });
    expect(db.calls).toHaveLength(0);
  });
  it.each([
    ["42501", "subsidy_purchase_permission_denied", "この経費申請の紐付けを外す権限がありません"],
    ["42501", "subsidy_transition_consult_required", "精算済みの経費申請、または未執行・領収書受領済の品目を含む経費申請は、ここでは紐付けを外せません"],
    ["22023", "subsidy_purchase_state_invalid", "却下済みの経費申請などは、紐付けを外せません"],
    ["22023", "subsidy_reason_required", "承認された経費申請から外すには、理由を入力してください"],
    ["P0002", "subsidy_purchase_not_found", "対象の経費申請に紐付けはありません"],
  ])("explains %s %s in terms of the unlink", async (code, key, text) => {
    rpcError = { code, message: key };
    const result = await unlinkSubsidyPurchase({ ...base, reason: null });
    expect(result).toMatchObject({ errorKey: key, uncertain: false });
    expect((result as { error: string }).error).toContain(text);
    expect(revalidatePath).not.toHaveBeenCalled();
  });
  it("keeps the shared text for the other refusals (locked, conflicts)", async () => {
    rpcError = { code: "42501", message: "subsidy_purchase_locked" };
    expect(await unlinkSubsidyPurchase({ ...base, reason: null })).toMatchObject({ error: "提出済みまたは受領済みの購入内容は変更できません" });
    rpcError = { code: "55000", message: "subsidy_status_conflict" };
    expect(await unlinkSubsidyPurchase({ ...base, reason: null })).toMatchObject({ error: "申請が更新されています。再読み込みして確認し直してください" });
  });
});
