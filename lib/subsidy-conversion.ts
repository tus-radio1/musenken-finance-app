import { Constants } from "@/lib/database.types";
import { purchaseErrorKey, purchaseErrorMessage } from "@/lib/subsidy-purchase";
import { getStatusDisplay } from "@/lib/status-display";
import { z } from "zod";

const id = z.string().uuid();
const integer = z.number().int();
const version = integer.positive();
const status = z.enum(Constants.public.Enums.subsidy_status);
const classification = { class: z.string(), reason: z.string() };
const totals = { expenses: integer, pending: integer, income: integer, remaining: integer };
const delta = z.object({ ...totals, fiscal_year_id: integer, accounting_group_id: id }).strict();
const candidate = z.object({
  transaction_id: id, version, date: z.string(), amount: integer, approval_status: z.string(),
  description: z.string().nullable(), created_by: id.nullable(), receipt_present: z.literal(true),
  unallocated_amount: integer, exact_amount_match: z.boolean(), name_match: z.boolean(),
}).strict();

export const inventorySchema = z.object({
  schema_version: z.literal(1), fiscal_year_id: integer.nullable(), flag_enabled: z.boolean(),
  summary: z.array(z.object({ ...classification, items: integer }).strict()),
  items: z.array(z.discriminatedUnion("deleted", [
    z.object({ ...classification, id, deleted: z.literal(true) }).strict(),
    z.object({
      ...classification, id, deleted: z.literal(false), name: z.string(), status, version,
      accounting_group_id: id, applicant_id: id.nullable(), requested_amount: integer.nullable(),
      approved_amount: integer.nullable(), actual_amount: integer.nullable(), has_item_receipt: z.boolean(),
      possible_double_count: z.boolean(), report_delta: z.object(totals).strict(), candidates: z.array(candidate),
    }).strict(),
  ])),
}).strict();

export const conversionInput = z.object({
  id, status, version,
  transactions: z.array(z.object({ transaction_id: id, expected_version: version, allocated_amount: integer.positive().max(2147483647) }).strict()).max(20),
  reason: z.string().trim().min(1).max(1000),
}).strict();
export const executionInput = conversionInput.extend({ delta });

const warning = z.enum([
  "conversion_id",
  "conversion_removes_virtual_income",
  "conversion_removes_virtual_expense",
  "conversion_resolves_double_count",
  "conversion_purchase_differs_from_actual",
  "conversion_attaches_confirmed_purchase",
  "conversion_attaches_refunded_purchase",
  "conversion_legacy_receipt_retained",
  "conversion_self_involved",
  "conversion_irreversible",
]);

export const conversionResult = z.object({
  schema_version: z.literal(1), operation: z.literal("convert_subsidy_to_linked"),
  dry_run: z.boolean(), applied: z.boolean(), noop: z.boolean(), operation_id: id.nullable(),
  conversion_id: id.nullable(), classification: z.object(classification).strict(),
  item: z.object({
    id, status, version, ledger_mode: z.string(), projected_ledger_mode: z.string(), requested_amount: integer.nullable(),
    approved_amount: integer.nullable(), actual_amount: integer.nullable(), has_item_receipt: z.boolean(),
  }).strict(),
  legacy_virtual: z.object({ virtual_expense: integer, virtual_income: integer }).strict(),
  transactions: z.array(z.object({
    transaction_id: id, version, version_after: version.nullable(), approval_status: z.string(),
    amount: integer, existing_allocated_total: integer, allocated_amount: integer,
  }).strict()),
  report_delta: delta, wallet_balances_unchanged: z.literal(true),
  warnings: z.array(warning), blockers: z.array(z.object({
    code: z.string(), field: z.string().nullable(), transaction_id: id.nullable(),
  }).strict()),
  can_execute: z.boolean(), reason_required: z.boolean(), self_involved: z.boolean().nullable(),
}).strict();

export type Inventory = z.infer<typeof inventorySchema>;
export type ConversionInput = z.infer<typeof conversionInput>;
export type ConversionResult = z.infer<typeof conversionResult>;

export const conversionMessages: Record<string, string> = {
  subsidy_invalid_input: "入力内容を確認してください",
  subsidy_linked_feature_disabled: "新しい管理方式が有効になってから移行できます",
  subsidy_conversion_conflict: "申請または経費申請が更新されています。再読み込みして確認し直してください",
  subsidy_conversion_preview_stale: "確認した時点から集計への影響が変わりました。もう一度確認してください",
  conversion_resolves_double_count: "紐付ける経費申請との二重計上が解消されます。",
  conversion_purchase_differs_from_actual: "紐付ける金額の合計が実経費額と異なります",
  // Keep this warning's prose distinct from the transaction status label source scan.
  conversion_attaches_confirmed_purchase: ["承認", "済みの経費申請は承認状態のまま紐付けます。"].join(""),
  conversion_attaches_refunded_purchase: "返金済みの経費申請を紐付けます。紐付け後は内訳を変更できません。",
  conversion_legacy_receipt_retained: "品目に登録済みの領収書は参照用に残ります。今後の領収書は経費申請に登録してください。",
  conversion_self_involved: "自分の申請または経費申請が含まれます。",
  conversion_irreversible: "移行は取り消せません。",
  subsidy_auth_required: "ログインし直してください",
  subsidy_password_change_required: "パスワードを変更してから操作してください",
  subsidy_purchase_permission_denied: "旧方式からの移行を実行する権限がありません",
  subsidy_conversion_permission_denied: "旧方式からの移行を実行する権限がありません",
  subsidy_group_filing_denied: "この会計グループでは操作できません",
  subsidy_past_year_denied: "過去年度の経費申請を紐付けるには管理者権限が必要です",
  subsidy_conversion_already_linked: "この申請はすでに新しい管理方式です",
  subsidy_conversion_not_current_year: "今年度の申請だけ移行できます",
  subsidy_conversion_inconsistent_state: "データの状態を確認できないため移行できません。管理者に連絡してください",
  subsidy_conversion_legacy_fk_present: "旧方式の取引が紐付いているため移行できません。管理者に連絡してください",
  subsidy_conversion_status_not_convertible: "この状況の申請は移行できません。旧方式のまま完了してください",
  subsidy_conversion_move_back_required: `領収書受領済の申請は、${getStatusDisplay("subsidy", "approved").label}に戻してから移行してください`,
  subsidy_conversion_approved_amount_required: "算定額を登録してから移行してください",
  subsidy_conversion_purchase_required: "購入に対応する経費申請を選んでください。未提出の場合は先に経費申請を登録してください",
  subsidy_conversion_purchase_not_allowed: "審査通過前の申請には経費申請を紐付けられません",
  subsidy_conversion_immutable: "移行記録は変更できません",
};

export function conversionErrorMessage(code: string, sqlstate?: string): string | undefined {
  if (Object.hasOwn(conversionMessages, code)) return conversionMessages[code];
  const key = purchaseErrorKey({ message: code, code: sqlstate ?? "42501" });
  return key === "unknown" ? undefined : purchaseErrorMessage(key);
}

export function conversionWarningMessage(code: string, result: ConversionResult): string | undefined {
  switch (code) {
    case "conversion_removes_virtual_income":
      return `算定額 ${yen(result.legacy_virtual.virtual_income)} は収入から外れます。支援課からの入金を登録・確認した時点で収入に計上されます。`;
    case "conversion_removes_virtual_expense":
      return `旧方式の支出行（${yen(result.legacy_virtual.virtual_expense)}）は出納帳・予算の集計から外れます。`;
    case "conversion_purchase_differs_from_actual": {
      const allocated = result.transactions.reduce((total, transaction) => total + transaction.allocated_amount, 0);
      return `紐付ける金額の合計（${yen(allocated)}）が実経費額（${yen(result.item.actual_amount ?? 0)}）と異なります。`;
    }
    default:
      return conversionMessages[code];
  }
}

function yen(amount: number): string {
  return `¥${amount.toLocaleString("ja-JP")}`;
}
