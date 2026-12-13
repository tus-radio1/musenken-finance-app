import { z } from "zod";
import { Constants, type Database } from "@/lib/database.types";
import { getStatusDisplay, SUBSIDY_PRE_APPROVAL_STATUSES } from "@/lib/status-display";

/**
 * Every warning key `set_subsidy_status` can return: the PR2 legacy keys and
 * the PR6 linked keys (migration 20261208160000). A key outside this list is
 * an unknown contract and fails closed.
 */
export const SUBSIDY_STATUS_WARNINGS = [
  "legacy_ledger_recalculated",
  "legacy_subsidy_income_removed",
  "legacy_expense_may_disappear",
  "reopen_item",
  "transactions_preserved",
  "linked_purchases_preserved",
  "partial_purchase",
  "filing_lock_set",
  "filing_snapshot_recorded",
  "filing_lock_retained",
  "linked_purchases_counted_as_group_expense",
  "linked_pending_purchases_remain",
] as const;

/** Blocker fields of both classifiers; `null` marks a non-field blocker. */
export const SUBSIDY_STATUS_BLOCKER_FIELDS = [
  "reason",
  "approved_amount",
  "receipt_url",
  "actual_amount",
  "partial_purchase_confirmed",
] as const;

export type SubsidyStatusWarning = (typeof SUBSIDY_STATUS_WARNINGS)[number];
export type SubsidyTransitionClass = "allow" | "warn" | "consult" | "forbidden";
export type SubsidyStatus = Database["public"]["Enums"]["subsidy_status"];

export type SubsidyStatusRestriction = "consult" | "forbidden" | null;

/** Link facts of one linked item that the UI hint needs (PR6 spec 4.3, PR7 spec 6.1). */
export type LinkedStatusContext = {
  filingLocked: boolean;
  hasPurchaseLinks: boolean;
  /** Any grant link ever made, including rejected or deleted transactions (N2). */
  hasGrantLinks: boolean;
  /** A live grant awaiting confirmation. */
  hasPendingGrants?: boolean;
  /** Positive received grant income. */
  hasReceivedGrants?: boolean;
};

/** Before 審査 has decided: the shared registry list plus the two terminal rejections. */
const PRE_APPROVAL_STATUSES: readonly SubsidyStatus[] = [
  ...SUBSIDY_PRE_APPROVAL_STATUSES, "rejected", "application_rejected",
];
const RECEIPT_STAGE_STATUSES: readonly SubsidyStatus[] = ["receipt_received", "receipt_submitted"];
/** Backward moves from linked 受領済 that keep the received money (spec 6.1). */
const PAID_RETURN_TARGETS: readonly SubsidyStatus[] = ["approved", "receipt_received", "receipt_submitted"];

/**
 * UI hint for a linked item, mirroring only the evidence-independent cells
 * of the PR7 linked classifier (spec 6.1): status-only completion is never
 * possible, pending grants block every real change, received money blocks
 * 未執行, and a paid item may move back only to the receipt stages or approved.
 * Evidence-dependent outcomes are left to the dry-run, which is authoritative.
 */
export function getLinkedSubsidyStatusTargetRestriction(
  from: SubsidyStatus,
  to: SubsidyStatus,
  context: LinkedStatusContext,
): SubsidyStatusRestriction {
  if (from === to) return null;
  if (to === "rejected" && from !== "accounting_received") return "forbidden";
  if (to === "paid") return "consult";
  if (context.hasPendingGrants) return "consult";
  if (from === "paid" && !context.hasReceivedGrants) return "consult";
  if (context.hasReceivedGrants && to === "unexecuted") return "consult";
  if (from === "paid") return PAID_RETURN_TARGETS.includes(to) ? null : "consult";
  if (context.filingLocked && PRE_APPROVAL_STATUSES.includes(to)) return "consult";
  if (PRE_APPROVAL_STATUSES.includes(from) && RECEIPT_STAGE_STATUSES.includes(to)) return "consult";
  // O6: back to 受付中 with grant history is always a consult; with purchase links
  // only it is a consult except from 受付済 / 申請中 (issue #215, warn + reason in SQL).
  if (
    to === "pending" &&
    (context.hasGrantLinks ||
      (context.hasPurchaseLinks && from !== "accounting_received" && from !== "application_in_progress"))
  ) {
    return "consult";
  }
  if (from === "receipt_submitted" && PRE_APPROVAL_STATUSES.includes(to)) return "consult";
  return null;
}

/**
 * UI hard stops. Legacy items mirror the PR2 lifecycle boundary. A linked
 * item uses the linked matrix when its link facts are known; without them
 * every linked change stays a consult hint (fail closed).
 */
export function getSubsidyStatusTargetRestriction(
  from: SubsidyStatus,
  to: SubsidyStatus,
  ledgerMode: "legacy_virtual" | "linked",
  linkedContext?: LinkedStatusContext | null,
): SubsidyStatusRestriction {
  if (from === to) return null;
  if (to === "rejected" && from !== "accounting_received") return "forbidden";
  if (ledgerMode === "linked") {
    return linkedContext ? getLinkedSubsidyStatusTargetRestriction(from, to, linkedContext) : "consult";
  }
  if ((from === "paid" || to === "paid") && !(from === "receipt_submitted" && to === "paid")) return "consult";
  return null;
}

const nonNegativeInt = z.number().int().min(0);

/** Aggregates the linked classifier returns; never transaction rows. */
const linkedEvidenceSchema = z.object({
  purchase_link_count: nonNegativeInt,
  confirmed_count: nonNegativeInt,
  confirmed_total: nonNegativeInt,
  pending_count: nonNegativeInt,
  invalid_count: nonNegativeInt,
  rejected_count: nonNegativeInt,
  requested_amount: z.number().int().nullable(),
  approved_amount: z.number().int().nullable(),
  partial_purchase: z.boolean(),
  partial_acknowledgement_required: z.boolean(),
  grant_link_count: nonNegativeInt,
  filing_count: nonNegativeInt,
  next_filing_no: z.number().int().positive(),
  // PR7 7a: optional grant aggregates (spec 6.1). Absent on pre-7a databases.
  received_total: nonNegativeInt.optional(),
  confirmed_grant_count: nonNegativeInt.optional(),
  pending_grant_count: nonNegativeInt.optional(),
  pending_grant_total: nonNegativeInt.optional(),
  correction_in_progress: z.boolean().optional(),
  historical_grant_link_count: nonNegativeInt.optional(),
});

export type SubsidyLinkedEvidence = z.infer<typeof linkedEvidenceSchema>;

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
    filing_snapshot: z.enum(["none", "created"]).optional(),
  }),
  warnings: z.array(z.enum(SUBSIDY_STATUS_WARNINGS)),
  blockers: z.array(z.object({
    code: z.string().min(1),
    field: z.enum(SUBSIDY_STATUS_BLOCKER_FIELDS).nullable(),
  })),
  linked: linkedEvidenceSchema.optional(),
});

export type SubsidyStatusResult = z.infer<typeof statusResultSchema>;

export function decodeSubsidyStatusResult(value: unknown): SubsidyStatusResult | null {
  const parsed = statusResultSchema.safeParse(value);
  return parsed.success ? parsed.data : null;
}

/**
 * `subsidy_item_linked_content_locked`: with purchase links the group, applicant
 * and year never change; 申請額 stays editable until the 審査 passed (issue #215).
 */
export const LINKED_CONTENT_LOCKED_MESSAGE =
  "購入が紐付いている申請は、会計グループ・申請者・年度を変更できません。申請額は審査通過前のみ変更できます";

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
  linked_lifecycle_not_available: "受領済への変更・受領済からの変更は、支援課からの入金処理の対応後に利用できます",
  subsidy_purchase_confirmation_incomplete: "未承認の購入または購入内容を確認してください",
  subsidy_purchase_partial_confirmation_required: "一部購入であることを確認してください",
  subsidy_item_filing_locked: "支援課へ提出済みの申請内容は変更・削除できません（備考を除く）",
  subsidy_item_linked_content_locked: LINKED_CONTENT_LOCKED_MESSAGE,
  subsidy_item_linked_delete_locked: `購入や入金が紐付いている申請は削除できません。実際に支出した購入は「${getStatusDisplay("subsidy", "unexecuted").label}」にしてください。誤って紐付けた購入の場合だけ、購入を削除するか、管理者に紐付けの訂正を依頼してください`,
  subsidy_filing_immutable: "提出記録は変更・削除できません",
  subsidy_status_rpc_required: "画面を再読み込みして、状況変更から操作してください",
  subsidy_version_managed_by_database: "申請の更新情報が不正です。再読み込みしてください",
  subsidy_grant_rpc_required: "受領の完了は支援課入金の操作から行ってください",
  subsidy_grant_prevents_unexecuted: "確認済みの入金があるため未執行にはできません",
  subsidy_pending_grant_requires_cancel: "未確認の入金を確認または取消してから状況を変更してください",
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
  subsidy_purchase_confirmation_incomplete: ["22023"],
  subsidy_purchase_partial_confirmation_required: ["22023"],
  subsidy_item_filing_locked: ["42501"],
  subsidy_item_linked_content_locked: ["42501"],
  subsidy_item_linked_delete_locked: ["42501"],
  subsidy_filing_immutable: ["42501"],
  subsidy_status_rpc_required: ["42501"],
  subsidy_version_managed_by_database: ["42501"],
  subsidy_grant_rpc_required: ["42501"],
  subsidy_grant_prevents_unexecuted: ["42501"],
  subsidy_pending_grant_requires_cancel: ["42501"],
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
  linked_purchases_preserved: "紐付いている購入（経費申請）は変更・削除されず、そのまま残ります。",
  partial_purchase: "購入合計が申請額より少ない一部購入です。",
  filing_lock_set: "提出すると、この品目の購入内容は変更できなくなります。",
  filing_snapshot_recorded: "提出時点の品目と購入の内容を提出記録として保存します。",
  filing_lock_retained: "支援課へ提出済みのため、状況を戻しても購入内容は変更できないままです。",
  linked_purchases_counted_as_group_expense: "購入は班の支出として残り、支援金の対象外になります。",
  linked_pending_purchases_remain: "未承認の購入は、通常の経費申請として承認待ちのまま残ります。",
};

/**
 * Extra explanation for a status change of an item that purchases are linked to
 * (issue #215), shown with the preview. The classifier and the reason rule come
 * from the RPC; this only says what the change means for the linked purchases.
 */
export function linkedStatusChangeNote(from: SubsidyStatus, to: SubsidyStatus, purchaseLinkCount: number): string | null {
  if (purchaseLinkCount <= 0) return null;
  if (to === "pending" && (from === "accounting_received" || from === "application_in_progress")) {
    return `紐付いた購入はそのまま残ります。${getStatusDisplay("subsidy", "pending").label}の間、申請者は申請額などを編集できます（会計グループは変更できません）`;
  }
  if (to === "rejected" || to === "application_rejected") {
    return "紐付いた購入は残り、部費の負担になります";
  }
  return null;
}

/** The note for a preview; none while the change cannot be executed (it would contradict the blockers). */
export function previewLinkedStatusChangeNote(
  from: SubsidyStatus,
  to: SubsidyStatus,
  preview: SubsidyStatusResult | null,
): string | null {
  if (!preview?.can_execute) return null;
  return linkedStatusChangeNote(from, to, preview.linked?.purchase_link_count ?? 0);
}

export function mapSubsidyStatusWarning(warning: SubsidyStatusWarning): string {
  return WARNING_MESSAGES[warning];
}

/**
 * Warning text in the context of one preview. For a linked item with received
 * grant money, the existing `transactions_preserved` key means the payment
 * record stays (PR7 spec 6.1): 「入金記録は保持されます」.
 */
export function subsidyStatusWarningMessage(warning: SubsidyStatusWarning, linked?: Pick<SubsidyLinkedEvidence, "received_total"> | null): string {
  if (warning === "transactions_preserved" && (linked?.received_total ?? 0) > 0) {
    return "入金記録は保持されます。実受領額は変わりません。";
  }
  return WARNING_MESSAGES[warning];
}

export function subsidyStatusBlockerMessage(code: string): string {
  if (code in STATUS_ERROR_MESSAGES) {
    return mapSubsidyStatusError(code as SubsidyStatusErrorKey);
  }
  return "状況変更の条件を満たしていません。入力内容を確認してください";
}

const ITEM_GUARD_ERROR_KEYS: readonly SubsidyStatusErrorKey[] = [
  "subsidy_item_filing_locked",
  "subsidy_item_linked_content_locked",
  "subsidy_item_linked_delete_locked",
];

/** Item-write errors raised by the PR6 DB guards, for the item edit and delete actions. */
export function getSubsidyItemGuardMessage(error: unknown): string | null {
  if (typeof error === "object" && error !== null && "message" in error
      && error.message === "subsidy_items: linked item must be changed through its RPC") {
    return "新しい管理方式の申請は、この項目を直接変更できません";
  }
  const key = getSubsidyStatusErrorKey(error);
  if (key === "concurrency" || key === "unknown" || !ITEM_GUARD_ERROR_KEYS.includes(key)) return null;
  return STATUS_ERROR_MESSAGES[key];
}
