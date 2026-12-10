import { z } from "zod";
import { Constants } from "@/lib/database.types";
import { isValidReceiptPath } from "@/lib/receipt-upload";

/**
 * Subsidy grant (支援課入金) contract of PR7 (spec 4, 5, 7, 8). Strict request
 * schemas, the versioned RPC result decoder, Japanese messages and the pure
 * form/preview rules the dialogs use. Kept free of React and server-only
 * imports so every gate can be unit-tested.
 *
 * Q4 = C: nothing here computes an expected grant. Amounts are only the
 * actual payments entered by 会計 and the totals the database returns.
 */

export const GRANT_MAX_YEN = 2_147_483_647;
export const GRANT_DEFAULT_DESCRIPTION = "支援課入金";
const MAX_TEXT = 1000;

const uuid = z.string().uuid();
const version = z.number().int().positive();
const safeInt = z.number().int().refine(Number.isSafeInteger);
const grantYen = z.number().int().min(1).max(GRANT_MAX_YEN);
const subsidyStatus = z.enum(Constants.public.Enums.subsidy_status);
const optionalText = z.string().trim().max(MAX_TEXT).nullable();

export const GRANT_OPERATIONS = [
  "create_subsidy_grant",
  "confirm_subsidy_grant",
  "cancel_subsidy_grant",
  "complete_subsidy_grant_items",
  "void_subsidy_grant",
] as const;
export type GrantOperation = (typeof GRANT_OPERATIONS)[number];

export const GRANT_WARNINGS = [
  "grant_short_final_payment",
  "grant_over_approved_amount",
  "grant_over_purchase_total",
  "grant_payment_preserved",
  "grant_confirmation_invalidated",
  "grant_items_reopened",
  "grant_zero_additional_payment",
  "grant_past_year_change",
] as const;
export type GrantWarning = (typeof GRANT_WARNINGS)[number];

export const GRANT_BLOCKER_FIELDS = [
  "reason",
  "item_completions",
  "overpayment_confirmed",
  "recording_error_confirmed",
] as const;

// ---------------------------------------------------------------------------
// Request schemas (one key per SQL argument, never an arbitrary patch)
// ---------------------------------------------------------------------------

export const expectedGrantItemsSchema = z.array(z.strictObject({
  id: uuid, status: subsidyStatus, version,
})).min(1).max(100).refine((rows) => new Set(rows.map((row) => row.id)).size === rows.length);
export type ExpectedGrantItem = z.infer<typeof expectedGrantItemsSchema>[number];

export const grantAllocationsSchema = z.array(z.strictObject({
  subsidy_item_id: uuid, allocated_amount: grantYen,
})).min(1).max(100)
  .refine((rows) => new Set(rows.map((row) => row.subsidy_item_id)).size === rows.length)
  .transform((rows) => [...rows].sort((a, b) => a.subsidy_item_id.localeCompare(b.subsidy_item_id)));
export type GrantAllocation = z.input<typeof grantAllocationsSchema>[number];

export const grantInputSchema = z.strictObject({
  date: z.iso.date(),
  amount: grantYen,
  accounting_group_id: uuid,
  financial_account_id: uuid,
  description: z.string().trim().min(1).max(MAX_TEXT),
  receipt_url: z.string().min(1).max(1024).refine(isValidReceiptPath).nullable(),
  remarks: optionalText,
  reason: optionalText,
});
export type GrantInput = z.infer<typeof grantInputSchema>;

function sameIdSet(left: readonly string[], right: readonly string[]): boolean {
  return left.length === right.length && left.every((id) => right.includes(id));
}

export const createSubsidyGrantSchema = z.strictObject({
  transaction_id: uuid,
  grant: grantInputSchema,
  allocations: grantAllocationsSchema,
  expected_items: expectedGrantItemsSchema,
}).refine((value) => grantAllocationTotal(value.allocations) === value.grant.amount, {
  message: "入金額と品目ごとの内訳合計を一致させてください",
}).refine((value) => sameIdSet(value.expected_items.map((item) => item.id), value.allocations.map((row) => row.subsidy_item_id)));
export type CreateSubsidyGrantInput = z.input<typeof createSubsidyGrantSchema>;

const reasonInput = z.string().trim().max(MAX_TEXT).nullable();

export const confirmSubsidyGrantSchema = z.strictObject({
  transaction_id: uuid,
  expected_tx_version: version,
  item_completions: z.array(z.strictObject({ subsidy_item_id: uuid, complete: z.boolean() })).min(1).max(100),
  expected_items: expectedGrantItemsSchema,
  reason: reasonInput,
  overpayment_confirmed: z.boolean(),
  dry_run: z.boolean(),
}).refine((value) => sameIdSet(value.expected_items.map((item) => item.id), value.item_completions.map((row) => row.subsidy_item_id)));
export type ConfirmSubsidyGrantInput = z.input<typeof confirmSubsidyGrantSchema>;

export const cancelSubsidyGrantSchema = z.strictObject({
  transaction_id: uuid,
  expected_tx_version: version,
  expected_items: expectedGrantItemsSchema,
  reason: z.string().trim().min(1).max(MAX_TEXT),
  dry_run: z.boolean(),
});
export type CancelSubsidyGrantInput = z.input<typeof cancelSubsidyGrantSchema>;

export const completeSubsidyGrantItemsSchema = z.strictObject({
  expected_items: expectedGrantItemsSchema,
  reason: z.string().trim().min(1).max(MAX_TEXT),
  dry_run: z.boolean(),
});
export type CompleteSubsidyGrantItemsInput = z.input<typeof completeSubsidyGrantItemsSchema>;

export const voidSubsidyGrantSchema = z.strictObject({
  transaction_id: uuid,
  expected_tx_version: version,
  expected_items: expectedGrantItemsSchema,
  reason: z.string().trim().min(1).max(MAX_TEXT),
  recording_error_confirmed: z.boolean(),
  dry_run: z.boolean(),
});
export type VoidSubsidyGrantInput = z.input<typeof voidSubsidyGrantSchema>;

// ---------------------------------------------------------------------------
// Result decoder (spec 4.4)
// ---------------------------------------------------------------------------

const grantItemResultSchema = z.strictObject({
  id: uuid,
  status: subsidyStatus,
  version,
  received_total: safeInt,
  pending_grant_total: safeInt,
  correction_in_progress: z.boolean(),
  // Returned by the 7a engine; a comparison value, never an entitlement.
  club_burden: safeInt.optional(),
});
export type GrantItemResult = z.infer<typeof grantItemResultSchema>;

const grantResultSchema = z.strictObject({
  schema_version: z.literal(1),
  operation: z.enum(GRANT_OPERATIONS),
  transaction_id: uuid.nullable(),
  transaction_version: version.nullable(),
  approval_status: z.enum(["pending", "received", "rejected"]).nullable(),
  dry_run: z.boolean(),
  applied: z.boolean(),
  noop: z.boolean(),
  replayed: z.boolean(),
  operation_id: uuid.nullable(),
  items: z.array(grantItemResultSchema),
  warnings: z.array(z.enum(GRANT_WARNINGS)),
  blockers: z.array(z.strictObject({
    code: z.string().min(1),
    field: z.enum(GRANT_BLOCKER_FIELDS).nullable(),
    subsidy_item_id: uuid.nullable(),
  })),
  can_execute: z.boolean(),
  reason_required: z.boolean(),
  old_receipt_url: z.string().nullable(),
  new_receipt_url: z.string().nullable(),
});
export type GrantResult = z.infer<typeof grantResultSchema>;

/**
 * Decode an RPC result and check it belongs to the request: same operation,
 * same transaction, same dry-run mode and a consistent applied/dry-run shape.
 * Anything else is malformed (null), never a partial success.
 */
export function decodeGrantResult(
  value: unknown,
  expected: { operation: GrantOperation; transactionId: string | null; dryRun: boolean },
): GrantResult | null {
  const parsed = grantResultSchema.safeParse(value);
  if (!parsed.success) return null;
  const result = parsed.data;
  if (result.operation !== expected.operation || result.dry_run !== expected.dryRun) return null;
  if (result.transaction_id !== expected.transactionId) return null;
  if (expected.operation === "complete_subsidy_grant_items") {
    if (result.transaction_version !== null || result.approval_status !== null) return null;
  } else if (result.transaction_version === null || result.approval_status === null) {
    return null;
  }
  if (result.dry_run) {
    if (result.applied || result.operation_id !== null) return null;
  } else if (!result.applied || result.operation_id === null || !result.can_execute) {
    return null;
  }
  return result;
}

/**
 * A replayed create returns historical states and versions (spec 3.4). Only a
 * fresh, applied, non-replayed result may seed a later expectation, and even
 * then the dialogs refetch before the next mutation.
 */
export function resultVersionsAreUsable(result: GrantResult): boolean {
  return result.applied && !result.dry_run && !result.replayed;
}

// ---------------------------------------------------------------------------
// Errors, warnings and blockers (spec 7)
// ---------------------------------------------------------------------------

const GRANT_ERRORS = {
  subsidy_auth_required: ["42501", "ログインし直してください"],
  subsidy_password_change_required: ["42501", "パスワードを変更してから操作してください"],
  subsidy_grant_permission_denied: ["42501", "この入金を操作する権限がありません"],
  subsidy_group_filing_denied: ["42501", "この会計グループでは操作できません"],
  subsidy_past_year_denied: ["42501", "過去年度の変更には管理者権限が必要です"],
  subsidy_linked_feature_disabled: ["42501", "支援課入金の新規登録は現在利用できません"],
  subsidy_grant_not_found: ["P0002", "対象の入金が見つかりません"],
  subsidy_item_not_found: ["P0002", "対象の申請が見つかりません"],
  subsidy_grant_conflict: ["55000", "入金または申請が更新されています。再読み込みして確認し直してください"],
  subsidy_grant_idempotency_conflict: ["55000", "同じ登録番号で異なる内容が送信されました"],
  subsidy_invalid_input: ["22023", "入力データが不正です"],
  subsidy_reason_required: ["22023", "理由を入力してください"],
  subsidy_grant_allocation_mismatch: ["22023", "入金額と品目ごとの内訳合計を一致させてください"],
  subsidy_grant_state_invalid: ["22023", "現在の入金状態では操作できません"],
  subsidy_grant_wallet_required: ["22023", "入金先の財布を選択してください"],
  subsidy_grant_wallet_invalid: ["22023", "有効な財布を選択してください"],
  subsidy_grant_date_invalid: ["22023", "入金日と年度を確認してください"],
  subsidy_grant_item_not_submitted: ["42501", "品目を領収書提出済にしてから入金を処理してください"],
  subsidy_grant_filing_required: ["42501", "提出記録を確認してください"],
  subsidy_grant_pending_completion_blocked: ["42501", "この品目には未確認の入金があります"],
  subsidy_grant_received_required: ["42501", "確認済みの入金がある品目だけ受領を完了できます"],
  subsidy_grant_overpayment_confirmation_required: ["22023", "算定額または購入額を上回る入金であることを確認してください"],
  subsidy_grant_recording_error_confirmation_required: ["22023", "実際の返金ではなく記録の訂正であることを確認してください"],
  subsidy_grant_rpc_required: ["42501", "受領の完了は支援課入金の操作から行ってください"],
  subsidy_grant_prevents_unexecuted: ["42501", "確認済みの入金があるため未執行にはできません"],
  subsidy_pending_grant_requires_cancel: ["42501", "未確認の入金を確認または取消してから状況を変更してください"],
  subsidy_grant_rpc_required_for_write: ["42501", "支援課入金の専用操作から変更してください"],
  subsidy_transition_consult_required: ["42501", "この変更には会計処理の確認が必要です"],
  subsidy_grant_received_immutable: ["42501", "確認済みの入金の内容は変更できません"],
  subsidy_receipt_not_owned: ["42501", "証憑ファイルを確認してください。自分でアップロードしたファイルだけ添付できます"],
  subsidy_item_filing_locked: ["42501", "支援課へ提出済みの申請内容は変更・削除できません（備考を除く）"],
} as const satisfies Record<string, readonly [string, string]>;

export type GrantErrorKey = keyof typeof GRANT_ERRORS;
export type GrantActionErrorKey = GrantErrorKey | "concurrency" | "invariant" | "unknown";

/** Map an RPC error to a stable key; the SQLSTATE must match the key's contract. */
export function grantErrorKey(error: unknown): GrantActionErrorKey {
  if (!error || typeof error !== "object") return "unknown";
  const { code, message } = error as { code?: unknown; message?: unknown };
  if (code === "40P01" || code === "40001" || code === "55P03") return "concurrency";
  if (code === "23514") return "invariant";
  if (typeof message !== "string" || !Object.hasOwn(GRANT_ERRORS, message)) return "unknown";
  const key = message as GrantErrorKey;
  return GRANT_ERRORS[key][0] === code ? key : "unknown";
}

export function grantErrorMessage(key: GrantActionErrorKey): string {
  if (key === "concurrency") return "他の操作と競合しました。再読み込みして確認し直してください";
  if (key === "invariant") return "入金の整合性を確認できませんでした。再読み込みしてください";
  if (key === "unknown") return "入金の操作に失敗しました。再読み込みして確認してください";
  return GRANT_ERRORS[key][1];
}

/** Japanese text for a dry-run blocker code; unknown codes stay generic. */
export function grantBlockerMessage(code: string): string {
  if (Object.hasOwn(GRANT_ERRORS, code)) return GRANT_ERRORS[code as GrantErrorKey][1];
  return "この操作の条件を満たしていません。内容を確認してください";
}

const GRANT_WARNING_MESSAGES: Record<GrantWarning, string> = {
  grant_short_final_payment: "実受領額が算定額より少ないまま受領を完了します。理由を記録してください。",
  grant_over_approved_amount: "実受領額が算定額を上回ります。",
  grant_over_purchase_total: "実受領額が確認済みの購入額を上回ります。",
  grant_payment_preserved: "入金記録は保持されます。",
  grant_confirmation_invalidated: "この入金の確認を取り消し、実受領額・出納帳・予算・財布の集計から除きます。",
  grant_items_reopened: "受領済の品目は領収書提出済に戻ります。確認後、改めて受領の完了が必要です。",
  grant_zero_additional_payment: "記録済みの入金で受領を完了します。新しい入金は登録しません。",
  grant_past_year_change: "過去年度の記録を変更します。理由が記録されます。",
};

export function grantWarningMessage(warning: GrantWarning): string {
  return GRANT_WARNING_MESSAGES[warning];
}

/** De-duplicated warnings in first-seen order (the engine repeats per item). */
export function uniqueGrantWarnings(warnings: readonly GrantWarning[]): GrantWarning[] {
  return [...new Set(warnings)];
}

export const GRANT_CONFLICT_KEYS: readonly string[] = ["subsidy_grant_conflict", "concurrency"];

export type GrantFailureAction = "refresh" | "uncertain" | "show";

/**
 * Conflicts refresh authoritative data without retrying (spec 8.3); an
 * execution whose outcome is unknown blocks further attempts until reload;
 * everything else is shown in place.
 */
export function classifyGrantFailure(failure: { errorKey?: string; uncertain?: boolean }): GrantFailureAction {
  if (GRANT_CONFLICT_KEYS.includes(failure.errorKey ?? "")) return "refresh";
  if (failure.uncertain === true) return "uncertain";
  return "show";
}

export function grantConfirmDefiniteFailureMessage(
  errorKey: string | undefined,
  input: { overpayment_confirmed?: boolean },
): string | undefined {
  if (errorKey !== "subsidy_invalid_input" || input.overpayment_confirmed !== true) return undefined;
  return "確認内容が変わりました。確認し直してください";
}

export function shouldDiscardGrantEvidence(input: {
  pathExists: boolean;
  registered: boolean;
  uncertain: boolean;
}): boolean {
  return input.pathExists && !input.registered && !input.uncertain;
}

export type GrantActionResult =
  | { success: true; data: GrantResult }
  | { error: string; errorKey?: GrantActionErrorKey; uncertain?: boolean };

// ---------------------------------------------------------------------------
// Amount helpers
// ---------------------------------------------------------------------------

/** Positive integer yen within the transaction limit, else null. */
export function parseGrantYen(value: string): number | null {
  const trimmed = value.trim();
  if (!/^[0-9]+$/.test(trimmed)) return null;
  const parsed = Number(trimmed);
  return Number.isSafeInteger(parsed) && parsed >= 1 && parsed <= GRANT_MAX_YEN ? parsed : null;
}

/** Exact sum of allocations (BigInt, so no float drift). */
export function grantAllocationTotal(rows: readonly { allocated_amount: number }[]): number {
  return Number(rows.reduce((sum, row) => sum + BigInt(Number.isSafeInteger(row.allocated_amount) ? row.allocated_amount : 0), BigInt(0)));
}

// ---------------------------------------------------------------------------
// Registration form (spec 8.2)
// ---------------------------------------------------------------------------

export type GrantCandidate = {
  id: string;
  name: string;
  status: ExpectedGrantItem["status"];
  version: number;
  accounting_group_id: string;
  applicant_name: string | null;
  requested_amount: number;
  approved_amount: number | null;
  fiscal_year_id: number;
};

export type GrantWallet = { id: string; name: string; type: string; is_active: boolean };

export type GrantDraftRow = { itemId: string; amount: string };
export type GrantDraft = {
  groupId: string;
  date: string;
  amount: string;
  walletId: string;
  description: string;
  remarks: string;
  reason: string;
  rows: GrantDraftRow[];
};

/**
 * Active wallets with bank accounts first. Exactly one active bank account is
 * preselected (spec 8.2); otherwise the manager must choose. The wallet is
 * never inferred from its display name.
 */
export function grantWalletChoices(wallets: readonly GrantWallet[]): { options: GrantWallet[]; defaultId: string } {
  const active = wallets.filter((wallet) => wallet.is_active);
  const banks = active.filter((wallet) => wallet.type === "bank");
  const others = active.filter((wallet) => wallet.type !== "bank");
  return { options: [...banks, ...others], defaultId: banks.length === 1 ? banks[0].id : "" };
}

/** Option label: bank wallets are marked as 口座 unless the name already says so. */
export function grantWalletLabel(wallet: Pick<GrantWallet, "name" | "type">): string {
  return wallet.type === "bank" && !wallet.name.includes("口座") ? `${wallet.name}（口座）` : wallet.name;
}

export function emptyGrantDraft(defaultWalletId: string, date: string): GrantDraft {
  return {
    groupId: "", date, amount: "", walletId: defaultWalletId,
    description: GRANT_DEFAULT_DESCRIPTION, remarks: "", reason: "", rows: [],
  };
}

/** Changing the group clears every allocation (spec 8.2). */
export function changeGrantGroup(draft: GrantDraft, groupId: string): GrantDraft {
  if (draft.groupId === groupId) return draft;
  return { ...draft, groupId, rows: [] };
}

/** Candidates of the selected group only; different applicants are allowed. */
export function grantCandidatesForGroup(candidates: readonly GrantCandidate[], groupId: string): GrantCandidate[] {
  return candidates.filter((candidate) => candidate.accounting_group_id === groupId);
}

/** Select or deselect an item. A new row starts empty: never a proportional prefill. */
export function toggleGrantRow(draft: GrantDraft, candidates: readonly GrantCandidate[], itemId: string): GrantDraft {
  if (draft.rows.some((row) => row.itemId === itemId)) {
    return { ...draft, rows: draft.rows.filter((row) => row.itemId !== itemId) };
  }
  const candidate = candidates.find((item) => item.id === itemId);
  if (!candidate || candidate.accounting_group_id !== draft.groupId) return draft;
  return { ...draft, rows: [...draft.rows, { itemId, amount: "" }] };
}

export type GrantDraftProblem =
  | "group_required" | "items_required" | "amount_invalid" | "allocation_invalid"
  | "allocation_mismatch" | "wallet_required" | "date_required" | "description_required"
  | "candidate_missing";

export const GRANT_DRAFT_PROBLEM_MESSAGES: Record<GrantDraftProblem, string> = {
  group_required: "会計グループを選択してください",
  items_required: "入金を配分する品目を選択してください",
  amount_invalid: "入金額は1円以上の整数で入力してください",
  allocation_invalid: "品目ごとの配分額は1円以上の整数で入力してください",
  allocation_mismatch: "入金額と品目ごとの内訳合計を一致させてください",
  wallet_required: "入金先の財布を選択してください",
  date_required: "入金日を入力してください",
  description_required: "摘要を入力してください",
  candidate_missing: "選択した品目の情報が古くなっています。再読み込みしてください",
};

export type GrantDraftEvaluation =
  | { ok: true; input: Omit<CreateSubsidyGrantInput, "transaction_id">; total: number }
  | { ok: false; problems: GrantDraftProblem[]; total: number | null };

/**
 * Validate a draft into the exact RPC input. Expected item states come from
 * the server-provided candidates; a selected item that is no longer a
 * candidate makes the draft unusable rather than guessing its version.
 */
export function evaluateGrantDraft(
  draft: GrantDraft,
  candidates: readonly GrantCandidate[],
  receiptPath: string | null,
): GrantDraftEvaluation {
  const problems: GrantDraftProblem[] = [];
  const amount = parseGrantYen(draft.amount);
  const allocations = draft.rows.map((row) => ({ subsidy_item_id: row.itemId, allocated_amount: parseGrantYen(row.amount) }));
  const allValid = allocations.every((row) => row.allocated_amount !== null);
  const total = allValid ? grantAllocationTotal(allocations as { allocated_amount: number }[]) : null;
  const expected = draft.rows.map((row) => candidates.find((item) => item.id === row.itemId));

  if (!draft.groupId) problems.push("group_required");
  if (draft.rows.length === 0) problems.push("items_required");
  if (amount === null) problems.push("amount_invalid");
  if (!allValid) problems.push("allocation_invalid");
  if (amount !== null && total !== null && draft.rows.length > 0 && total !== amount) problems.push("allocation_mismatch");
  if (!draft.walletId) problems.push("wallet_required");
  if (!/^\d{4}-\d{2}-\d{2}$/.test(draft.date)) problems.push("date_required");
  if (!draft.description.trim()) problems.push("description_required");
  if (expected.some((item) => !item || item.accounting_group_id !== draft.groupId)) problems.push("candidate_missing");
  if (problems.length > 0 || amount === null) return { ok: false, problems, total };

  return {
    ok: true,
    total: total ?? 0,
    input: {
      grant: {
        date: draft.date,
        amount,
        accounting_group_id: draft.groupId,
        financial_account_id: draft.walletId,
        description: draft.description.trim(),
        receipt_url: receiptPath,
        remarks: draft.remarks.trim() || null,
        reason: draft.reason.trim() || null,
      },
      allocations: allocations as GrantAllocation[],
      expected_items: (expected as GrantCandidate[]).map((item) => ({ id: item.id, status: item.status, version: item.version })),
    },
  };
}

/**
 * Business payload of a create, the same fields the DB stores for replay
 * (grant and allocations, never the expected versions). The UUID is reused
 * only for this exact payload, so a resend after a refresh still replays.
 */
export function grantCreateKey(input: Omit<CreateSubsidyGrantInput, "transaction_id">): string {
  const allocations = [...input.allocations]
    .map((row) => ({ subsidy_item_id: row.subsidy_item_id, allocated_amount: row.allocated_amount }))
    .sort((a, b) => a.subsidy_item_id.localeCompare(b.subsidy_item_id));
  const grant = input.grant;
  return JSON.stringify({
    date: grant.date, amount: grant.amount, accounting_group_id: grant.accounting_group_id,
    financial_account_id: grant.financial_account_id, description: grant.description.trim(),
    receipt_url: grant.receipt_url ?? null, remarks: grant.remarks?.trim() || null, reason: grant.reason?.trim() || null,
    allocations,
  });
}

/**
 * Create idempotency (spec 8.3). After an uncertain outcome only the same
 * payload may be resent under the same UUID; a deliberate new payment gets a
 * new UUID. A definite failure leaves no reservation, so the UUID is kept.
 */
export type GrantCreateAttempt = { transactionId: string; uncertainKey: string | null };

export function canSendGrantCreate(attempt: GrantCreateAttempt, key: string): boolean {
  return attempt.uncertainKey === null || attempt.uncertainKey === key;
}

export const GRANT_CREATE_UNCERTAIN_MESSAGE = "登録が反映されたか確認できませんでした。同じ内容で再送信すると、二重に登録されずに結果を確認できます";
export const GRANT_CREATE_NUMBER_TAKEN_MESSAGE = "この登録番号の入金がすでに登録されている可能性があります。最新の状態を読み込み、入金履歴を確認してください";

/** A failed create send: thrown before any result, or a returned failure. */
export type GrantCreateFailure =
  | { thrown: true }
  | { thrown: false; error: string; errorKey?: string; uncertain?: boolean };

export type GrantCreateFailureOutcome = { attempt: GrantCreateAttempt; message: string; refresh: boolean };

/**
 * Next create attempt after a failed send (spec 8.3, 12). The UUID never
 * changes here: a thrown or uncertain send, and an idempotency conflict
 * (which almost always means an earlier send committed), freeze the draft
 * under the same UUID. Only the explicit 「新しい入金として入力し直す」 issues
 * a new UUID. A conflict on item versions refreshes the page, never retries.
 */
export function grantCreateFailureOutcome(attempt: GrantCreateAttempt, key: string, failure: GrantCreateFailure): GrantCreateFailureOutcome {
  const frozen = { transactionId: attempt.transactionId, uncertainKey: key };
  if (failure.thrown) return { attempt: frozen, message: GRANT_CREATE_UNCERTAIN_MESSAGE, refresh: false };
  if (failure.errorKey === "subsidy_grant_idempotency_conflict") {
    return { attempt: frozen, message: GRANT_CREATE_NUMBER_TAKEN_MESSAGE, refresh: false };
  }
  const action = classifyGrantFailure(failure);
  if (action === "uncertain") return { attempt: frozen, message: GRANT_CREATE_UNCERTAIN_MESSAGE, refresh: false };
  return { attempt, message: failure.error, refresh: action === "refresh" };
}

/** A replacement after cancellation copies the business fields into a new draft (new UUID). */
export function replacementGrantDraft(entry: GrantHistoryEntry, defaultWalletId: string): GrantDraft {
  return {
    groupId: entry.accountingGroupId ?? "",
    date: entry.date,
    amount: String(entry.amount),
    walletId: entry.walletActive ? entry.walletId ?? defaultWalletId : defaultWalletId,
    description: entry.description ?? GRANT_DEFAULT_DESCRIPTION,
    remarks: entry.remarks ?? "",
    reason: "",
    rows: entry.allocations.map((row) => ({ itemId: row.itemId, amount: String(row.allocatedAmount) })),
  };
}

// ---------------------------------------------------------------------------
// History and aggregates (spec 3.5, 8.2)
// ---------------------------------------------------------------------------

export type GrantEntryState = "pending" | "received" | "cancelled" | "voided" | "rejected" | "deleted" | "other";

export type GrantAllocationView = {
  itemId: string;
  name: string | null;
  status: string | null;
  version: number | null;
  allocatedAmount: number;
};

export type GrantHistoryEntry = {
  transactionId: string;
  version: number;
  date: string;
  amount: number;
  description: string | null;
  remarks: string | null;
  approvalStatus: string;
  state: GrantEntryState;
  rejectedReason: string | null;
  accountingGroupId: string | null;
  walletId: string | null;
  walletName: string | null;
  walletActive: boolean;
  createdByName: string | null;
  approvedByName: string | null;
  approvedAt: string | null;
  receiptUrl: string | null;
  /** Every allocation of the transaction; hidden items have a null name. */
  allocations: GrantAllocationView[];
};

export type ItemGrantSummary = {
  /** False when a contributing grant transaction is hidden: totals are unknown. */
  available: boolean;
  receivedTotal: number;
  pendingTotal: number;
  confirmedCount: number;
  pendingCount: number;
  /** Every grant link ever made, including rejected or deleted transactions (N2). */
  historicalLinkCount: number;
  correctionInProgress: boolean;
  history: GrantHistoryEntry[];
};

export const GRANT_UNAVAILABLE_MESSAGE = "入金情報は会計に確認してください";
export const GRANT_NO_EXPECTED_MESSAGE = "受領見込みは自動計算しません。支援課から確定した金額を入金として登録してください";
export const GRANT_COMPLETE_EXISTING_MESSAGE = "記録済みの入金で受領を完了します。新しい入金は登録しません。";
export const GRANT_VOID_ACKNOWLEDGEMENT = "これは実際の返金ではなく、入金記録の誤りの訂正です。出納帳・予算・財布の受領額からこの記録が除かれます。";

const ENTRY_LABELS: Record<GrantEntryState, string> = {
  pending: "入金確認待ち",
  received: "確認済み",
  cancelled: "入金取消",
  voided: "確認取消",
  rejected: "取消済み",
  deleted: "削除済み",
  other: "状態不明",
};

export function grantEntryLabel(state: GrantEntryState): string {
  return ENTRY_LABELS[state];
}

/**
 * Item badges (spec 8.2): 入金確認待ち for a live pending grant, 修正中 for
 * received money on a non-paid item. Rejected history alone shows nothing.
 */
export function itemGrantBadges(summary: ItemGrantSummary | null | undefined, status: string): string[] {
  if (!summary || !summary.available) return [];
  const badges: string[] = [];
  if (summary.pendingCount > 0) badges.push("入金確認待ち");
  if (summary.receivedTotal > 0 && status !== "paid") badges.push("修正中");
  return badges;
}

/** The complete-existing action is offered only where the DB could accept it. */
export function canCompleteWithExistingGrants(
  summary: ItemGrantSummary | null | undefined,
  item: { status: string; filing_locked: boolean },
): boolean {
  return !!summary?.available && item.status === "receipt_submitted" && item.filing_locked
    && summary.receivedTotal > 0 && summary.confirmedCount > 0 && summary.pendingCount === 0;
}

/**
 * The exact expected set of a grant transaction; null when an allocated item
 * is unreadable or its state is unknown (controls stay disabled).
 */
export function grantExpectedItems(entry: Pick<GrantHistoryEntry, "allocations">): ExpectedGrantItem[] | null {
  const parsed = expectedGrantItemsSchema.safeParse(entry.allocations.map((row) => ({
    id: row.itemId, status: row.status, version: row.version,
  })));
  return parsed.success ? parsed.data : null;
}

// ---------------------------------------------------------------------------
// Preview discipline (spec 8.3)
// ---------------------------------------------------------------------------

export type GrantCompletion = { subsidy_item_id: string; complete: boolean };

/** Per-item completion flags start unchecked; nothing completes implicitly. */
export function initialGrantCompletions(entry: Pick<GrantHistoryEntry, "allocations">): GrantCompletion[] {
  return entry.allocations.map((row) => ({ subsidy_item_id: row.itemId, complete: false }));
}

export function setGrantCompletion(rows: readonly GrantCompletion[], itemId: string, complete: boolean): GrantCompletion[] {
  return rows.map((row) => row.subsidy_item_id === itemId ? { ...row, complete } : row);
}

export function anyGrantCompletion(rows: readonly GrantCompletion[]): boolean {
  return rows.some((row) => row.complete);
}

/** A preview is valid only for the exact inputs it was made for. */
export function grantPreviewKey(input: Record<string, unknown>): string {
  const normalized = Object.fromEntries(Object.entries(input)
    .filter(([key]) => key !== "dry_run")
    .map(([key, value]): [string, unknown] => [key, typeof value === "string" ? value.trim() : value])
    .sort(([a], [b]) => a.localeCompare(b)));
  return JSON.stringify(normalized);
}

/** The overpayment acknowledgement is requested only after the DB reported an overpayment. */
export function previewNeedsOverpaymentAcknowledgement(preview: GrantResult | null): boolean {
  if (!preview) return false;
  return preview.warnings.some((warning) => warning === "grant_over_approved_amount" || warning === "grant_over_purchase_total")
    || preview.blockers.some((blocker) => blocker.field === "overpayment_confirmed");
}

export type GrantExecuteGate = {
  preview: GrantResult | null;
  previewKey: string | null;
  currentKey: string;
  pending: boolean;
  uncertain: boolean;
  reason: string;
  /** Operation-specific confirmation (overpayment / recording error), when required. */
  acknowledgementRequired?: boolean;
  acknowledged?: boolean;
};

/** Execution needs a fresh, executable dry-run for exactly the current inputs. */
export function canExecuteGrantPreview(gate: GrantExecuteGate): boolean {
  const { preview } = gate;
  if (!preview || !preview.dry_run || !preview.can_execute || preview.blockers.length > 0) return false;
  if (gate.pending || gate.uncertain || gate.previewKey !== gate.currentKey) return false;
  if (preview.reason_required && gate.reason.trim().length === 0) return false;
  if (gate.acknowledgementRequired && !gate.acknowledged) return false;
  return true;
}

/**
 * After a grant change the page data stays stale until a refreshed copy
 * arrives (a new object). Until then every grant action is disabled, so no
 * replayed or pre-change version can become a mutation expectation.
 */
export function grantDataIsStale(staleSnapshot: { value: unknown } | null, current: unknown): boolean {
  return staleSnapshot !== null && staleSnapshot.value === current;
}

/**
 * The confirmation offered after a create (fresh or replayed) starts only
 * from a successful fresh read of a still-pending grant (spec 3.4, 10.3).
 */
export function confirmationTargetFromFetch(
  fetched: { entry: GrantHistoryEntry } | { error: string },
): { entry: GrantHistoryEntry } | { error: string } {
  if ("error" in fetched) return { error: fetched.error };
  if (fetched.entry.state !== "pending") return { error: "この入金はすでに確認または取消されています。履歴を確認してください" };
  if (!grantExpectedItems(fetched.entry)) return { error: "閲覧できない品目が含まれるため確認できません。再読み込みしてください" };
  return { entry: fetched.entry };
}
