import { z } from "zod";
import { Constants } from "@/lib/database.types";
import { isValidReceiptPath } from "@/lib/receipt-upload";
import type { TransactionSubsidyLink } from "@/lib/ledger";
import { SUBSIDY_STATUS_DISPLAY, isPreApprovalSubsidyStatus } from "@/lib/status-display";
import { LINKED_CONTENT_LOCKED_MESSAGE } from "@/lib/subsidy-status";

export const purchaseYenSchema = z.number().int().min(1).max(2147483647);
const uuid = z.string().uuid();
const version = z.number().int().positive();
const receipt = z.string().min(1).refine(isValidReceiptPath);
const date = z.iso.date();
export const purchaseAllocationSchema = z.strictObject({
  subsidy_item_id: uuid,
  allocated_amount: purchaseYenSchema,
  actual_quantity: z.number().positive().max(999999999.999).refine((n) => Number(n.toFixed(3)) === n).nullable().optional(),
  actual_unit_price: z.number().int().min(0).max(2147483647).nullable().optional(),
  purchase_note: z.string().max(500).nullable().optional(),
});
export type PurchaseAllocation = z.infer<typeof purchaseAllocationSchema>;
export const purchaseAllocationsSchema = z.array(purchaseAllocationSchema).min(1).max(100)
  .refine((rows) => new Set(rows.map((r) => r.subsidy_item_id)).size === rows.length)
  .transform((rows) => [...rows].sort((a, b) => a.subsidy_item_id.localeCompare(b.subsidy_item_id)));
export const expectedPurchaseItemsSchema = z.array(z.strictObject({
  id: uuid, status: z.enum(Constants.public.Enums.subsidy_status), version,
})).min(1).max(200).refine((rows) => new Set(rows.map((r) => r.id)).size === rows.length);
export type ExpectedPurchaseItem = z.infer<typeof expectedPurchaseItemsSchema>[number];
export const purchaseSchema = z.strictObject({
  date, amount: purchaseYenSchema, accounting_group_id: uuid,
  description: z.string().trim().min(1).max(1000), receipt_url: receipt,
  remarks: z.string().nullable(), financial_account_id: uuid.optional(),
});
const base = { transaction_id: uuid, expected_items: expectedPurchaseItemsSchema };
const existing = { ...base, expected_tx_version: version };
export const recordSubsidyPurchaseSchema = z.strictObject({ ...base, purchase: purchaseSchema, allocations: purchaseAllocationsSchema })
  .refine((v) => allocationTotal(v.allocations) <= v.purchase.amount, { message: "内訳の合計が領収書の金額を超えています" })
  .refine((v) => sameIds(v.expected_items.map((i) => i.id), v.allocations.map((a) => a.subsidy_item_id)));
export const linkExistingSubsidyPurchaseSchema = z.strictObject({ ...existing, allocations: purchaseAllocationsSchema });
export const updateLinkedPurchaseSchema = z.strictObject({
  ...existing,
  // The RPC may retain an unchanged legacy URL; replacements are checked against
  // the actor's storage prefix by the locked-row RPC, never by a client hint.
  changes: purchaseSchema.omit({ accounting_group_id: true }).partial().extend({ receipt_url: z.string().min(1).optional() }),
  allocations: purchaseAllocationsSchema.nullable(), reason: z.string().trim().max(1000).nullable(),
});
export const deleteLinkedPurchaseSchema = z.strictObject({ ...existing, reason: z.string().trim().max(1000).nullable() });
/** Issue #215 B2: remove every purchase link of one expense. The reason is required by the RPC for an approved expense only. */
export const unlinkSubsidyPurchaseSchema = z.strictObject({ ...existing, reason: z.string().trim().max(1000).nullable() });
export const decideLinkedPurchaseSchema = z.strictObject({
  ...existing, decision: z.enum(["approve", "reject", "refund"]), financial_account_id: uuid.nullable(),
  receipt_confirmations: z.array(z.strictObject({ subsidy_item_id: uuid, partial_purchase_confirmed: z.boolean() }))
    .refine((rows) => new Set(rows.map((r) => r.subsidy_item_id)).size === rows.length),
  reason: z.string().trim().max(1000).nullable(),
}).refine((v) => v.decision === "approve" || (v.financial_account_id === null && v.receipt_confirmations.length === 0))
  .refine((v) => v.decision !== "reject" || !!v.reason);
export const PURCHASE_OPERATIONS = ["record_subsidy_purchase", "link_existing_subsidy_purchase", "update_linked_purchase", "delete_linked_purchase", "decide_linked_purchase", "unlink_subsidy_purchase"] as const;
export const purchaseResultSchema = z.strictObject({
  schema_version: z.literal(1), operation: z.enum(PURCHASE_OPERATIONS), transaction_id: uuid,
  transaction_version: version, approval_status: z.enum(Constants.public.Enums.approval_status),
  items: expectedPurchaseItemsSchema, noop: z.boolean(), replayed: z.boolean(),
  old_receipt_url: z.string().nullable(), new_receipt_url: z.string().nullable(),
});
export type PurchaseResult = z.infer<typeof purchaseResultSchema>;
/** Correction (PR6): the complete intended set; an empty array unlinks all. */
export const correctionAllocationsSchema = z.array(purchaseAllocationSchema).min(0).max(100)
  .refine((rows) => new Set(rows.map((r) => r.subsidy_item_id)).size === rows.length)
  .transform((rows) => [...rows].sort((a, b) => a.subsidy_item_id.localeCompare(b.subsidy_item_id)));
export const correctLinkedPurchaseAllocationSchema = z.strictObject({
  ...existing, allocations: correctionAllocationsSchema,
  reason: z.string().trim().min(1).max(1000), dry_run: z.boolean(),
}).refine((v) => v.allocations.every((a) => v.expected_items.some((i) => i.id === a.subsidy_item_id)));
export type CorrectLinkedPurchaseAllocationInput = z.input<typeof correctLinkedPurchaseAllocationSchema>;
export const CORRECTION_ITEM_WARNINGS = ["item_without_confirmed_purchase", "item_now_below_requested_amount"] as const;
const previewAllocationSchema = z.strictObject({
  subsidy_item_id: uuid, allocated_amount: z.number().int(),
  actual_quantity: z.number().nullable(), actual_unit_price: z.number().int().nullable(), purchase_note: z.string().nullable(),
});
export const correctionResultSchema = z.strictObject({
  schema_version: z.literal(1), operation: z.literal("correct_linked_purchase_allocation"), transaction_id: uuid,
  transaction_version: version, approval_status: z.enum(Constants.public.Enums.approval_status),
  items: expectedPurchaseItemsSchema, noop: z.boolean(), replayed: z.boolean(),
  old_receipt_url: z.string().nullable(), new_receipt_url: z.string().nullable(),
  dry_run: z.boolean(), applied: z.boolean(), self_involved: z.boolean(),
  preview: z.strictObject({
    allocations_before: z.array(previewAllocationSchema), allocations_after: z.array(previewAllocationSchema),
    unallocated_before: z.number().int(), unallocated_after: z.number().int(),
    items: z.array(z.strictObject({
      id: uuid, status: z.enum(Constants.public.Enums.subsidy_status),
      confirmed_total_before: z.number().int(), confirmed_total_after: z.number().int(),
      warnings: z.array(z.enum(CORRECTION_ITEM_WARNINGS)),
    })),
  }),
});
export type CorrectionResult = z.infer<typeof correctionResultSchema>;
export type CorrectionActionResult = { success: true; data: CorrectionResult } | { error: string; errorKey?: string; uncertain?: boolean };
export function correctionItemWarningMessage(key: typeof CORRECTION_ITEM_WARNINGS[number]): string {
  return key === "item_without_confirmed_purchase"
    ? "この品目の確認済みの購入がなくなります"
    : "この品目の確認済み購入額が申請額を下回ります";
}

export type PurchaseActionResult = { success: true; data: PurchaseResult } | { error: string; errorKey?: string; uncertain?: boolean };
export type EligiblePurchaseItem = ExpectedPurchaseItem & {
  name: string; accounting_group_id: string; requested_amount: number; approved_amount: number | null;
};
export function allocationTotal(rows: readonly Pick<PurchaseAllocation, "allocated_amount">[]): number {
  return Number(rows.reduce((sum, row) => sum + BigInt(Number.isSafeInteger(row.allocated_amount) ? row.allocated_amount : 0), BigInt(0)));
}
/** A submission is a purchase (recordSubsidyPurchase / updateLinkedPurchase) when linked or any allocation exists; otherwise a plain expense (createTransaction). */
export function isPurchaseSubmission(linked: boolean, allocations: readonly unknown[]): boolean {
  return linked || allocations.length > 0;
}
/** Whether the allocations can be sent: every row valid (a blank amount is 0 and fails) and the total within the receipt. */
export function purchaseAllocationsSubmittable(allocations: readonly PurchaseAllocation[], receiptAmount: number): boolean {
  return purchaseAllocationsSchema.safeParse(allocations).success && allocationTotal(allocations) <= receiptAmount;
}
export function purchaseRemainder(receiptAmount: number, rows: readonly Pick<PurchaseAllocation, "allocated_amount">[]): number {
  return Math.abs(receiptAmount) - allocationTotal(rows);
}
function sameIds(a: string[], b: string[]): boolean {
  return a.length === b.length && a.every((id) => b.includes(id));
}
export function isConfirmedPurchase(tx: { approval_status?: string | null; approved_by?: string | null; approved_at?: string | null }): boolean {
  switch (tx.approval_status) {
    case "approved": case "refunded": return true;
    case "accepted": case "receipt_received": return tx.approved_by != null && tx.approved_at != null;
    default: return false;
  }
}
/** Shown to 会計 deciding a purchase that is linked to an item the 支援課 has not decided yet (issue #215). */
export const PRE_APPROVAL_LINK_NOTICE = "審査前の支援金品目を含みます。支援金が出なかった場合、この購入は部費で負担します";
export function linkHasPreApprovalItem(link: Pick<TransactionSubsidyLink, "items">): boolean {
  return link.items.some((i) => i.status != null && isPreApprovalSubsidyStatus(i.status));
}
/**
 * Item statuses that keep 「支援金の紐付けを外す」 from running (issue #215 B2), with what to do about it.
 * The RPC is authoritative; this only lets the row menu explain the refusal up front. 提出済 items that are
 * only filing-locked are not visible here and are refused by the RPC.
 */
const UNLINK_ITEM_BLOCK_REASONS: Readonly<Record<string, string>> = {
  unexecuted: "未執行の品目が含まれています。品目を再開してから外してください",
  receipt_received: `領収書受領済の品目が含まれています。${SUBSIDY_STATUS_DISPLAY.approved.label}に戻してから外してください`,
  receipt_submitted: "提出済みまたは受領済みの品目が含まれているため、外せません",
  paid: "提出済みまたは受領済みの品目が含まれているため、外せません",
};
export function unlinkItemBlockReason(link: Pick<TransactionSubsidyLink, "items">): string | null {
  for (const item of link.items) {
    const reason = item.status ? UNLINK_ITEM_BLOCK_REASONS[item.status] : undefined;
    if (reason) return reason;
  }
  return null;
}
/** Never fabricate an expectation for an RLS-hidden endpoint. */
export function purchaseExpectations(link: TransactionSubsidyLink): ExpectedPurchaseItem[] | null {
  const parsed = expectedPurchaseItemsSchema.safeParse(link.items.map((i) => ({ id: i.id, status: i.status, version: i.version })));
  return parsed.success ? parsed.data : null;
}
export function linkAllocations(link: TransactionSubsidyLink): PurchaseAllocation[] {
  return link.items.map((i) => ({ subsidy_item_id: i.id, allocated_amount: i.allocated_amount ?? 0,
    actual_quantity: i.actual_quantity, actual_unit_price: i.actual_unit_price, purchase_note: i.purchase_note }));
}

export const PURCHASE_ERROR_MESSAGES = {
  subsidy_auth_required: "ログインし直してください",
  subsidy_password_change_required: "パスワードを変更してから操作してください",
  subsidy_purchase_permission_denied: "この購入を操作する権限がありません",
  subsidy_group_filing_denied: "この会計グループでは操作できません",
  subsidy_past_year_denied: "過去年度の変更には管理者権限が必要です",
  subsidy_linked_feature_disabled: "支援金の購入登録は現在利用できません",
  subsidy_purchase_self_decision_denied: "自分の申請は承認・却下できません",
  subsidy_purchase_locked: "提出済みまたは受領済みの購入内容は変更できません",
  subsidy_transition_consult_required: "この変更には会計処理の確認が必要です。現在は実行できません",
  subsidy_purchase_rpc_required: "画面を再読み込みして購入操作から実行してください",
  subsidy_linked_receipt_on_transaction: "領収書は品目ではなく経費申請に登録してください",
  subsidy_wallet_permission_denied: "財布を選択・変更する権限がありません",
  subsidy_receipt_path_denied: "領収書URLの形式が不正です",
  subsidy_purchase_not_found: "対象の経費申請が見つかりません。再読み込みしてください",
  subsidy_item_not_found: "対象の申請が見つかりません。再読み込みしてください",
  subsidy_purchase_conflict: "購入内容が更新されています。再読み込みして確認し直してください",
  subsidy_status_conflict: "申請が更新されています。再読み込みして確認し直してください",
  subsidy_purchase_idempotency_conflict: "同じ登録番号で異なる内容が送信されました。内容を確認してください",
  subsidy_invalid_input: "入力データが不正です",
  subsidy_reason_required: "変更理由を入力してください",
  subsidy_receipt_required: "領収書を登録してから変更してください",
  subsidy_purchase_allocation_exceeded: "内訳の合計が領収書の金額を超えています",
  subsidy_purchase_state_invalid: "現在の状態ではこの購入操作を実行できません",
  subsidy_purchase_confirmation_incomplete: "未承認の購入または購入内容を確認してください",
  subsidy_purchase_partial_confirmation_required: "一部購入であることを確認してください",
  subsidy_wallet_invalid: "有効な財布を選択してください",
  subsidy_purchase_fiscal_year_invalid: "購入日に対応する会計年度を確認してください",
  subsidy_item_filing_locked: "支援課へ提出済みの申請内容は変更・削除できません（備考を除く）",
  subsidy_item_linked_content_locked: LINKED_CONTENT_LOCKED_MESSAGE,
  subsidy_filing_immutable: "提出記録は変更・削除できません",
} as const;
/**
 * Messages for the refusals of unlink_subsidy_purchase that the shared text would blur: the same keys are
 * used by the other purchase operations, so they are applied only to the unlink action.
 */
export const UNLINK_ERROR_MESSAGES: Readonly<Partial<Record<keyof typeof PURCHASE_ERROR_MESSAGES, string>>> = {
  subsidy_purchase_permission_denied: "この経費申請の紐付けを外す権限がありません。他の人の品目が含まれている場合は会計に依頼してください",
  subsidy_transition_consult_required: "精算済みの経費申請、または未執行・領収書受領済の品目を含む経費申請は、ここでは紐付けを外せません。会計に相談してください",
  subsidy_purchase_state_invalid: "却下済みの経費申請などは、紐付けを外せません",
  subsidy_reason_required: "承認された経費申請から外すには、理由を入力してください",
  subsidy_purchase_not_found: "対象の経費申請に紐付けはありません。再読み込みしてください",
};
export type PurchaseErrorKey = keyof typeof PURCHASE_ERROR_MESSAGES | "invariant" | "unknown";
export function purchaseErrorKey(error: unknown): PurchaseErrorKey {
  if (!error || typeof error !== "object") return "unknown";
  const { code, message } = error as { code?: string; message?: string };
  if (code === "23514") return "invariant";
  if (["42501", "P0002", "55000", "22023"].includes(code ?? "") && Object.hasOwn(PURCHASE_ERROR_MESSAGES, message ?? "")) return message as keyof typeof PURCHASE_ERROR_MESSAGES;
  return "unknown";
}
export function purchaseErrorMessage(key: PurchaseErrorKey): string {
  if (key === "unknown") return "購入操作に失敗しました。再読み込みして確認してください";
  if (key === "invariant") return "購入内訳の整合性を確認できませんでした。再読み込みしてください";
  return PURCHASE_ERROR_MESSAGES[key];
}

/** Item actual and pending totals; rejected/deleted evidence never counts. */
export function aggregatePurchaseAllocations(rows: readonly {
  allocated_amount: number; approval_status: string | null; approved_by?: string | null;
  approved_at?: string | null; deleted_at?: string | null;
}[]): { confirmed: number; pending: number } {
  return rows.reduce((sum, row) => {
    if (row.deleted_at || row.approval_status === "rejected") return sum;
    if (isConfirmedPurchase(row)) return { ...sum, confirmed: sum.confirmed + row.allocated_amount };
    if (row.approval_status === "pending") return { ...sum, pending: sum.pending + row.allocated_amount };
    return sum;
  }, { confirmed: 0, pending: 0 });
}
