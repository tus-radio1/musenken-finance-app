import { z } from "zod";
import { Constants, type Database } from "@/lib/database.types";
import { getStatusDisplay } from "@/lib/status-display";

export const SUBSIDY_STATUS_WARNINGS = [
  "legacy_ledger_recalculated",
  "legacy_subsidy_income_removed",
  "legacy_expense_may_disappear",
  "reopen_item",
  "transactions_preserved",
] as const;

export type SubsidyStatusWarning = (typeof SUBSIDY_STATUS_WARNINGS)[number];
export type SubsidyTransitionClass = "allow" | "warn" | "consult" | "forbidden";
export type SubsidyStatus = Database["public"]["Enums"]["subsidy_status"];

/** UI hard stops mirror only the RPC's explicit PR2 lifecycle boundary. */
export function getSubsidyStatusTargetRestriction(
  from: SubsidyStatus,
  to: SubsidyStatus,
  ledgerMode: "legacy_virtual" | "linked",
): "consult" | "forbidden" | null {
  if (from === to) return null;
  if (to === "rejected" && from !== "accounting_received") return "forbidden";
  if (ledgerMode === "linked") return "consult";
  if ((from === "paid" || to === "paid") && !(from === "receipt_submitted" && to === "paid")) return "consult";
  return null;
}

const statusResultSchema = z.object({
  schema_version: z.literal(1),
  id: z.string().uuid(),
  ledger_mode: z.enum(["legacy_virtual", "linked"]),
  from: z.enum(Constants.public.Enums.subsidy_status),
  to: z.enum(Constants.public.Enums.subsidy_status),
  version: z.number().int().positive(),
  result_version: z.number().int().positive(),
  class: z.enum(["allow", "warn", "consult", "forbidden"]),
  can_execute: z.boolean(),
  dry_run: z.boolean(),
  applied: z.boolean(),
  idempotent: z.boolean(),
  reason_required: z.boolean(),
  effective_approved_amount: z.number().int().nullable(),
  effects: z.object({
    transactions: z.literal("unchanged"),
    amount_fields: z.literal("preserved"),
    receipt_fields: z.literal("preserved"),
    filing_locked_before: z.boolean(),
    filing_locked_after: z.boolean(),
    legacy_ledger_may_change: z.boolean(),
  }),
  warnings: z.array(z.enum(SUBSIDY_STATUS_WARNINGS)),
  blockers: z.array(z.object({
    code: z.string().min(1),
    field: z.enum(["reason", "approved_amount", "receipt_url", "actual_amount"]).nullable(),
  })),
});

export type SubsidyStatusResult = z.infer<typeof statusResultSchema>;

export function decodeSubsidyStatusResult(value: unknown): SubsidyStatusResult | null {
  const parsed = statusResultSchema.safeParse(value);
  return parsed.success ? parsed.data : null;
}

const STATUS_ERROR_MESSAGES = {
  subsidy_auth_required: "ログインし直してください",
  subsidy_status_permission_denied: "ステータスを変更する権限がありません",
  subsidy_password_change_required: "パスワードを変更してから操作してください",
  subsidy_group_filing_denied: "この会計グループでは操作できません",
  subsidy_past_year_denied: "過去年度の変更には管理者権限が必要です",
  subsidy_item_not_found: "対象の申請が見つかりません。再読み込みしてください",
  subsidy_status_conflict: "申請が更新されています。再読み込みして確認し直してください",
  subsidy_invalid_input: "入力データが不正です",
  subsidy_approved_amount_required: `${getStatusDisplay("subsidy", "approved").label}にするには算定額を入力してください`,
  subsidy_reason_required: "変更理由を入力してください",
  subsidy_receipt_required: "領収書を登録してから変更してください",
  subsidy_actual_amount_required: "実経費額を入力してから変更してください",
  subsidy_rejected_from_invalid: "却下にできるのは受付済の申請のみです",
  subsidy_transition_consult_required: "この変更には会計処理の確認が必要です。現在は実行できません",
  linked_lifecycle_not_available: "この申請の状況変更は、購入・提出・入金処理の対応後に利用できます",
  subsidy_status_rpc_required: "画面を再読み込みして、状況変更から操作してください",
  subsidy_version_managed_by_database: "申請の更新情報が不正です。再読み込みしてください",
} as const;

export type SubsidyStatusErrorKey = keyof typeof STATUS_ERROR_MESSAGES;
export type SubsidyStatusActionErrorKey = SubsidyStatusErrorKey | "concurrency" | "unknown";

const EXPECTED_SQLSTATES: Record<SubsidyStatusErrorKey, readonly string[]> = {
  subsidy_auth_required: ["42501"],
  subsidy_status_permission_denied: ["42501"],
  subsidy_password_change_required: ["42501"],
  subsidy_group_filing_denied: ["42501"],
  subsidy_past_year_denied: ["42501"],
  subsidy_item_not_found: ["P0002"],
  subsidy_status_conflict: ["55000"],
  subsidy_invalid_input: ["22023"],
  subsidy_approved_amount_required: ["22023"],
  subsidy_reason_required: ["22023"],
  subsidy_receipt_required: ["22023"],
  subsidy_actual_amount_required: ["22023"],
  subsidy_rejected_from_invalid: ["42501"],
  subsidy_transition_consult_required: ["42501"],
  linked_lifecycle_not_available: ["42501"],
  subsidy_status_rpc_required: ["42501"],
  subsidy_version_managed_by_database: ["42501"],
};

export function getSubsidyStatusErrorKey(error: unknown): SubsidyStatusActionErrorKey {
  if (!error || typeof error !== "object") return "unknown";
  const errorRecord = error as { code?: unknown; message?: unknown };
  const code = typeof errorRecord.code === "string" ? errorRecord.code : "";
  const message = typeof errorRecord.message === "string" ? errorRecord.message : "";
  if (code === "40P01" || code === "55P03") return "concurrency";

  for (const key of Object.keys(STATUS_ERROR_MESSAGES) as SubsidyStatusErrorKey[]) {
    if (message === key && EXPECTED_SQLSTATES[key].includes(code)) return key;
  }
  return "unknown";
}

export function mapSubsidyStatusError(key: SubsidyStatusActionErrorKey): string {
  if (key === "concurrency") return "他の操作と競合しました。再読み込みして確認し直してください";
  if (key === "unknown") return "ステータスの更新に失敗しました";
  return STATUS_ERROR_MESSAGES[key];
}

const WARNING_MESSAGES: Record<SubsidyStatusWarning, string> = {
  legacy_ledger_recalculated: "従来方式の支援金集計が再計算されます。",
  legacy_subsidy_income_removed: "支援金の収入計上が外れます。",
  legacy_expense_may_disappear: "支援金に含まれる支出が表示から外れる場合があります。",
  reopen_item: "申請の状況が前の段階に戻ります。",
  transactions_preserved: "取引は変更・削除されず、そのまま残ります。",
};

export function mapSubsidyStatusWarning(warning: SubsidyStatusWarning): string {
  return WARNING_MESSAGES[warning];
}

export function subsidyStatusBlockerMessage(code: string): string {
  if (code in STATUS_ERROR_MESSAGES) {
    return mapSubsidyStatusError(code as SubsidyStatusErrorKey);
  }
  return "状況変更の条件を満たしていません。入力内容を確認してください";
}
