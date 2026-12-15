"use server";

import { purchaseErrorKey, purchaseErrorMessage } from "@/lib/subsidy-purchase";
import { grantErrorMessage } from "@/lib/subsidy-grant";

/**
 * 取引関連の Server Actions。
 *
 * 権限モデル（判定は lib/roles/permissions.ts）:
 *   - createTransaction: ログイン済みユーザー（approval_status は常に "pending" で開始）
 *   - updateTransactionStatus: 管理者・会計。自分の申請は誰も承認できない
 *     （管理者を含む）。過年度の取引は管理者のみ
 *   - updateTransaction: 管理者・会計、または pending の自分の取引（班長は不可）
 *   - deleteTransaction: 管理者は無条件、作成者は pending のみ削除可
 *
 * 承認フロー (approval_status) の許可遷移:
 *   pending → approved | rejected   (updateTransactionStatus — 管理者・会計)
 *   管理者・会計は updateTransaction で承認ステータスを直接変更できる。
 *   Accounting cannot edit its own or past-year transactions. An admin's self-row approval
 *   correction is recorded by the database row trigger in the mutation transaction and flagged
 *   `break_glass` for review on /audit-logs (#72).
 *   Transfers are created, edited and deleted as a pair by the transfer RPCs
 *   (ledger/actions.ts); individual legs cannot be changed here or in the database.
 */

import { redirect } from "next/navigation";
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { formSchema } from "@/lib/schema";
import { parseRejectedReason } from "@/lib/rejected-reason";
import type { TablesInsert, TablesUpdate } from "@/lib/database.types";
import { formatDateForDatabase } from "@/lib/date";
import { NOT_PENDING_ERROR, STALE_TRANSACTION_ERROR } from "@/lib/transaction-errors";
import {
  getAccountingUserId,
} from "@/lib/system-config";
import {
  updateTransactionStatusSchema,
  updateTransactionReferencesSchema,
  deleteTransactionSchema,
} from "@/lib/validations";
import { resolveAuthContext, resolveAuthWithRoles } from "@/lib/auth/context";
import type { SupabaseServerClient } from "@/lib/auth/types";
import type { RoleAccessContext } from "@/lib/roles/types";
import {
  canDeleteTransaction,
  canEditTransaction,
  canFileTransactionInGroup,
  canReassignTransactionPeople,
  canSetApprovalFieldsDirectly,
  canChangeTransactionWallet,
  checkTransactionApproval,
  isAdmin,
  isAdminOrAccounting,
  isTier7,
  canSelectTransactionWallet,
  isClubGroup,
  type ApprovalDenialReason,
} from "@/lib/roles/permissions";
import {
  approvalFieldsForDecision,
  approvalFieldsForStatusChange,
  type ApprovalFields,
} from "@/lib/transaction-approval";
import { isReceiptPathOwnedBy } from "@/lib/receipt-upload";
import { receiptAttachmentErrorMessage } from "@/lib/receipt-attachment-errors";
import { removeReplacedReceipt, removeUnreferencedReceipt } from "@/lib/receipt-storage";
import { captureError, reportError } from "@/lib/report-error";

const RECEIPT_PATH_ERROR = "領収書URLの形式が不正です";
// Shown when the fiscal-year lookup itself fails.
const FISCAL_YEAR_LOOKUP_ERROR = "会計年度の取得に失敗しました";
// Shown when no fiscal year covers the transaction date.
const FISCAL_YEAR_NOT_FOUND_ERROR = "取引日に対応する会計年度がありません";
// PostgREST code returned by `.single()` when no row matches.
const POSTGREST_NO_ROWS_CODE = "PGRST116";

/**
 * User-facing message for a failed `.single()` fiscal-year lookup (caller
 * checked `fyError || !fy`). A missing row means no fiscal year covers the
 * date; any other error is logged and reported as a lookup failure.
 */
function fiscalYearFailureMessage(
  fyError: { code?: string } | null,
  logLabel: string,
): string {
  if (!fyError || fyError.code === POSTGREST_NO_ROWS_CODE) {
    return FISCAL_YEAR_NOT_FOUND_ERROR;
  }
  reportError(fyError, `${logLabel} Fiscal year fetch error`);
  return FISCAL_YEAR_LOOKUP_ERROR;
}

function normalizeAccountingUserId(
  userId: string | null | undefined,
  accountingUserId: string,
): string | null | undefined {
  if (typeof userId === "undefined") {
    return undefined;
  }

  if (userId === null) {
    return null;
  }

  if (userId === accountingUserId) {
    return accountingUserId;
  }

  return userId;
}

/**
 * Whether the caller may file a transaction into the group. A missing group
 * or a lookup error denies.
 */
async function checkFilingGroup(
  supabase: SupabaseServerClient,
  access: RoleAccessContext,
  accountingGroupId: string,
): Promise<{ ok: true } | { ok: false; error: string }> {
  const { data: group, error } = await supabase
    .from("accounting_groups")
    .select("id, type")
    .eq("id", accountingGroupId)
    .maybeSingle();

  if (error) {
    reportError(error, "checkFilingGroup Group fetch error");
    return { ok: false, error: "会計グループの取得に失敗しました" };
  }
  if (!group) {
    return { ok: false, error: "会計グループが見つかりません" };
  }
  if (canFileTransactionInGroup(access, group)) {
    return { ok: true };
  }
  return {
    ok: false,
    error: isClubGroup(group)
      ? "部全体取引の作成には会計担当または管理者権限が必要です"
      : "この会計グループに登録する権限がありません",
  };
}

/** Reading a club row must never grant the owner permission to write it. */
async function checkExistingClubWrite(
  supabase: SupabaseServerClient,
  access: RoleAccessContext,
  accountingGroupId: string | null,
): Promise<{ ok: true } | { ok: false; error: string }> {
  if (isAdminOrAccounting(access) || !accountingGroupId) return { ok: true };
  const { data: group, error } = await supabase
    .from("accounting_groups")
    .select("id, type")
    .eq("id", accountingGroupId)
    .maybeSingle();
  if (error || !group) {
    return { ok: false, error: "会計グループの取得に失敗しました" };
  }
  if (isClubGroup(group)) {
    return { ok: false, error: "部全体取引を変更する権限がありません" };
  }
  return { ok: true };
}

/**
 * Ordinary transaction actions never write subsidy-linked rows. Purchases go
 * through the purchase RPCs; grants, including cancelled or voided history,
 * go through the grant RPCs. Returns the refusal, or null for unlinked rows.
 * A failed lookup fails closed.
 */
async function refuseSubsidyLinkedTransaction(
  supabase: SupabaseServerClient,
  transactionId: string,
  context: string,
): Promise<{ error: string } | null> {
  const links = await supabase
    .from("subsidy_item_links")
    .select("role")
    .eq("transaction_id", transactionId)
    .in("role", ["purchase", "grant"])
    .limit(1);
  if (links.error) {
    reportError(links.error, `${context} Subsidy links read failed`);
    return { error: "紐付け情報の取得に失敗しました。再読み込みしてください" };
  }
  if (!links.data?.length) return null;
  // A transaction never mixes roles (PR4 invariant), so one row decides.
  if (links.data[0].role === "grant") {
    return { error: grantErrorMessage("subsidy_grant_rpc_required_for_write") };
  }
  return { error: purchaseErrorMessage("subsidy_purchase_rpc_required") };
}

async function getDefaultCashWalletId(
  supabase: SupabaseServerClient,
): Promise<{ id: string | null; error: boolean }> {
  const { data, error } = await supabase
    .from("financial_accounts")
    .select("id")
    .eq("type", "cash")
    .eq("is_active", true)
    .order("display_order", { ascending: true })
    .order("id", { ascending: true })
    .limit(1)
    .maybeSingle();
  if (error) {
    reportError(error, "getDefaultCashWalletId Fetch error");
    return { id: null, error: true };
  }
  return { id: data?.id ?? null, error: false };
}

async function isActiveWallet(
  supabase: SupabaseServerClient,
  walletId: string,
): Promise<boolean> {
  const { data, error } = await supabase
    .from("financial_accounts")
    .select("id, is_active")
    .eq("id", walletId)
    .maybeSingle();
  if (error) {
    reportError(error, "isActiveWallet Fetch error");
    return false;
  }
  return data?.is_active === true;
}

export async function signOut() {
  // パスワード変更が必要なユーザーもログアウトできるようにする
  const authResult = await resolveAuthContext({ allowPendingPasswordChange: true });
  if (authResult.ok) {
    await authResult.context.supabase.auth.signOut();
  }
  redirect("/login");
}

/** Cancel only the authenticated caller's unreferenced upload. */
export async function discardReceiptUpload(path: string) {
  const auth = await resolveAuthWithRoles();
  if (!auth.ok) return { error: auth.error };
  if (isTier7(auth.access)) return { error: "申請の変更権限がありません" };
  if (typeof path !== "string" || !isReceiptPathOwnedBy(path, auth.context.userId)) {
    return { error: RECEIPT_PATH_ERROR };
  }
  const removed = await removeUnreferencedReceipt(path, auth.context.userId);
  return removed ? { success: true } : { error: "参照中または削除できない書類です" };
}

export async function createTransaction(
  values: z.infer<typeof formSchema>,
  receiptPath?: string | null,
  transactionId?: string,
) {
  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (isTier7(authResult.access)) return { error: "申請の作成・変更権限がありません" };
  let saved = false;
  try {
    const result = await persistTransaction(values, receiptPath, transactionId);
    saved = "success" in result;
    return result;
  } finally {
    if (!saved && receiptPath) await discardReceiptUpload(receiptPath);
  }
}

async function persistTransaction(
  values: z.infer<typeof formSchema>,
  receiptPath?: string | null,
  transactionId?: string,
) {
  const recordId = transactionId ?? crypto.randomUUID();

  if (transactionId) {
    const idValidation = z.string().uuid().safeParse(transactionId);
    if (!idValidation.success) {
      return { error: "入力データが不正です" };
    }
  }

  const valuesValidation = formSchema.safeParse({
    ...values,
    receipt_url: receiptPath ?? null,
  });
  if (!valuesValidation.success) {
    return { error: "入力データが不正です" };
  }

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (isTier7(authResult.access)) return { error: "申請の作成・変更権限がありません" };
  const auth = authResult.context;

  // A new receipt must be an object uploaded through the receipt upload flow.
  if (receiptPath != null && !isReceiptPathOwnedBy(receiptPath, auth.userId)) {
    return { error: RECEIPT_PATH_ERROR };
  }

  const parsedValues = valuesValidation.data;
  const transactionDate = formatDateForDatabase(parsedValues.date);

  const { data: fy, error: fyError } = await auth.supabase
    .from("fiscal_years")
    .select("year")
    .lte("start_date", transactionDate)
    .gte("end_date", transactionDate)
    .single();

  // Every transaction must belong to a fiscal year (Issue #66): a date no
  // fiscal year covers would hide the row from the ledger.
  if (fyError || !fy) {
    return { error: fiscalYearFailureMessage(fyError, "createTransaction") };
  }

  const requestedWalletId = parsedValues.financial_account_id || undefined;
  const maySelectWallet = canSelectTransactionWallet(authResult.access);
  const needsDefaultWallet =
    !requestedWalletId || !maySelectWallet || !isAdmin(authResult.access);
  const defaultWallet = needsDefaultWallet
    ? await getDefaultCashWalletId(auth.supabase)
    : { id: null, error: false };
  if (
    (defaultWallet.error && !isAdmin(authResult.access)) ||
    ((!requestedWalletId || !maySelectWallet) && !defaultWallet.id)
  ) {
    return { error: "財布の取得に失敗しました" };
  }
  if (
    !maySelectWallet &&
    requestedWalletId &&
    requestedWalletId !== defaultWallet.id
  ) {
    return { error: "財布を選択する権限がありません" };
  }

  const financialAccountId = requestedWalletId ?? defaultWallet.id;
  if (!financialAccountId) return { error: "財布の取得に失敗しました" };
  if (!(await isActiveWallet(auth.supabase, financialAccountId))) {
    return { error: "有効な財布を選択してください" };
  }

  if (
    requestedWalletId &&
    requestedWalletId !== defaultWallet.id &&
    !isAdmin(authResult.access)
  ) {
    const isCurrent = await isCurrentFiscalYear(auth.supabase, fy.year);
    if (isCurrent !== true) {
      return { error: "過年度の財布を選択できるのは管理者のみです" };
    }
  }

  const finalAmount =
    parsedValues.type === "expense"
      ? -Math.abs(parsedValues.amount)
      : Math.abs(parsedValues.amount);

  // Determine transaction_kind from type (income/expense)
  const transactionKind = parsedValues.type === "expense" ? "expense" : "income";

  // The user must be allowed to file into the chosen group (club-wide groups:
  // accounting/admin only; restricted groups: members of the group).
  const groupCheck = await checkFilingGroup(
    auth.supabase,
    authResult.access,
    parsedValues.accounting_group_id,
  );
  if (!groupCheck.ok) return { error: groupCheck.error };

  const insertData = {
    id: recordId,
    date: formatDateForDatabase(parsedValues.date),
    amount: finalAmount,
    accounting_group_id: parsedValues.accounting_group_id,
    financial_account_id: financialAccountId,
    transaction_kind: transactionKind,
    description: parsedValues.description,
    created_by: auth.profileId,
    fiscal_year_id: fy.year,
    receipt_url: parsedValues.receipt_url ?? null,
    remarks: parsedValues.remarks ?? null,
    // All transactions start as pending; leader/admin approval required.
    // Even admins start as pending to prevent self-approval.
    approval_status: "pending",
  } satisfies TablesInsert<"transactions">;

  const { error: insertError } = await auth.supabase
    .from("transactions")
    .insert(insertData);

  if (insertError) {
    const receiptMessage = receiptAttachmentErrorMessage(insertError);
    if (receiptMessage) return { error: receiptMessage };
    reportError(insertError, "createTransaction Insert error");
    return { error: "登録に失敗しました" };
  }

  revalidatePath("/ledger");
  revalidatePath("/applications");
  return { success: true };
}

const APPROVAL_DENIED_ERRORS: Record<ApprovalDenialReason, string> = {
  forbidden: "承認権限がありません",
  own_transaction: "自分の申請を承認することはできません",
  not_pending: NOT_PENDING_ERROR,
  past_fiscal_year: "過年度の申請は管理者のみ承認できます",
};

/**
 * Whether the fiscal year is the current one. A lookup error returns null so
 * callers can fail closed.
 */
async function isCurrentFiscalYear(
  supabase: SupabaseServerClient,
  fiscalYearId: number,
): Promise<boolean | null> {
  const { data, error } = await supabase
    .from("fiscal_years")
    .select("is_current")
    .eq("year", fiscalYearId)
    .maybeSingle();
  if (error) {
    reportError(error, "isCurrentFiscalYear Fetch error");
    return null;
  }
  return data?.is_current === true;
}

export async function updateTransactionStatus(
  transactionId: string,
  status: "approved" | "rejected",
  reason?: string,
  financialAccountId?: string,
) {
  // Validate inputs
  const validation = updateTransactionStatusSchema.safeParse({
    transactionId,
    status,
    reason,
    financialAccountId,
  });
  if (!validation.success) {
    return { error: "入力データが不正です" };
  }

  // A rejection always carries a reason (trimmed, at most 500 characters).
  let rejectedReason: string | undefined;
  if (validation.data.status === "rejected") {
    const reasonResult = parseRejectedReason(validation.data.reason);
    if (!reasonResult.ok) return { error: reasonResult.error };
    rejectedReason = reasonResult.reason;
  }

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (isTier7(authResult.access)) return { error: "申請の変更権限がありません" };
  const auth = authResult.context;
  const access = authResult.access;

  const { data: transaction, error: txFetchError } = await auth.supabase
    .from("transactions")
    .select(
      "transaction_kind, accounting_group_id, created_by, approval_status, approved_by, approved_at, rejected_reason, fiscal_year_id, financial_account_id",
    )
    .eq("id", transactionId)
    .is("deleted_at", null)
    .single();

  if (txFetchError || !transaction) {
    console.error("[updateTransactionStatus] Fetch error:", txFetchError);
    if (txFetchError?.code !== POSTGREST_NO_ROWS_CODE) {
      captureError(txFetchError ?? new Error("Transaction row missing"), "updateTransactionStatus Fetch error");
    }
    return { error: "対象のデータが見つかりません" };
  }

  const linkRefusal = await refuseSubsidyLinkedTransaction(auth.supabase, transactionId, "updateTransactionStatus");
  if (linkRefusal) return linkRefusal;

  // 承認者は管理者と会計のみ。自分の申請は誰も承認できない（管理者を含む）。
  // 過年度の取引は管理者のみ。
  const isCurrentYear = isAdmin(access)
    ? true
    : await isCurrentFiscalYear(auth.supabase, transaction.fiscal_year_id);
  if (isCurrentYear === null) {
    return { error: "会計年度の取得に失敗しました" };
  }
  const approval = checkTransactionApproval(
    access,
    transaction,
    auth.profileId,
    isCurrentYear,
  );
  if (!approval.ok) {
    return { error: APPROVAL_DENIED_ERRORS[approval.reason] };
  }

  if (validation.data.status === "rejected" && validation.data.financialAccountId) {
    return { error: "却下時に財布は変更できません" };
  }

  const targetWalletId =
    validation.data.financialAccountId ?? transaction.financial_account_id;
  if (
    validation.data.status === "approved" &&
    (!targetWalletId || !(await isActiveWallet(auth.supabase, targetWalletId)))
  ) {
    return { error: "有効な財布を選択してから承認してください" };
  }

  const newStatusData: TablesUpdate<"transactions"> = {
    ...approvalFieldsForDecision(
    validation.data.status,
    auth.profileId,
    new Date().toISOString(),
    rejectedReason,
    ),
    ...(validation.data.status === "approved" && {
      financial_account_id: targetWalletId,
    }),
  };

  // Conditional write: only a still-pending row with the creator and fiscal
  // year read above is decided. A concurrent decision (or RLS) leaves 0 rows.
  let updateQuery = auth.supabase
    .from("transactions")
    .update(newStatusData)
    .eq("id", transactionId)
    .eq("approval_status", "pending")
    .is("deleted_at", null);
  updateQuery =
    transaction.created_by === null
      ? updateQuery.is("created_by", null)
      : updateQuery.eq("created_by", transaction.created_by);
  updateQuery = updateQuery.eq("fiscal_year_id", transaction.fiscal_year_id);
  updateQuery =
    transaction.financial_account_id === null
      ? updateQuery.is("financial_account_id", null)
      : updateQuery.eq("financial_account_id", transaction.financial_account_id);

  const { data: updatedRows, error: updateError } =
    await updateQuery.select("id");

  if (updateError) {
    // A purchase link appeared after the pre-check (e.g. the applicant linked
    // their expense meanwhile, issue #215): the DB guard refuses the direct write.
    if (purchaseErrorKey(updateError) === "subsidy_purchase_rpc_required") {
      return { error: purchaseErrorMessage("subsidy_purchase_rpc_required") };
    }
    reportError(updateError, "updateTransactionStatus Update error");
    return { error: "ステータス更新に失敗しました" };
  }
  if (!updatedRows || updatedRows.length !== 1) {
    return { error: STALE_TRANSACTION_ERROR };
  }

  revalidatePath("/ledger");
  revalidatePath("/applications");
  return { success: true };
}

export async function updateTransaction(
  id: string,
  values: z.infer<typeof formSchema> & { receipt_url?: string | null },
) {
  // UUID columns must be validated before PostgREST casts the JSON payload.
  const referencesValidation = updateTransactionReferencesSchema.safeParse({
    id,
    accountingGroupId: values.accounting_group_id,
    financialAccountId: values.financial_account_id,
  });
  if (!referencesValidation.success) {
    return { error: "入力データが不正です" };
  }

  // Runtime validation of form values
  const valuesValidation = formSchema.safeParse(values);
  if (!valuesValidation.success) {
    const reasonIssue = valuesValidation.error.issues.find(
      (issue) => issue.path[0] === "rejected_reason",
    );
    return { error: reasonIssue?.message ?? "入力データが不正です" };
  }

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (isTier7(authResult.access)) return { error: "申請の変更権限がありません" };
  const auth = authResult.context;
  const access = authResult.access;
  const accountingUserId = await getAccountingUserId();

  const { data: transaction, error: txFetchError } = await auth.supabase
    .from("transactions")
    .select(
      "transaction_kind, accounting_group_id, created_by, approval_status, approved_by, approved_at, rejected_reason, amount, receipt_url, fiscal_year_id, financial_account_id",
    )
    .eq("id", id)
    .is("deleted_at", null)
    .single();

  if (txFetchError || !transaction) {
    console.error("[updateTransaction] Fetch error:", txFetchError);
    if (txFetchError?.code !== POSTGREST_NO_ROWS_CODE) {
      captureError(txFetchError ?? new Error("Transaction row missing"), "updateTransaction Fetch error");
    }
    return { error: "対象のデータが見つかりません" };
  }

  const linkRefusal = await refuseSubsidyLinkedTransaction(auth.supabase, id, "updateTransaction");
  if (linkRefusal) return linkRefusal;

  const requestedWalletId = values.financial_account_id || undefined;
  const walletChanged =
    requestedWalletId !== undefined &&
    requestedWalletId !== transaction.financial_account_id;
  const maySelectWallet = canSelectTransactionWallet(access);
  if (!maySelectWallet && walletChanged) {
    return { error: "財布を変更する権限がありません" };
  }

  const clubWrite = await checkExistingClubWrite(
    auth.supabase,
    access,
    transaction.accounting_group_id,
  );
  if (!clubWrite.ok) return { error: clubWrite.error };

  // 編集できるのは管理者・会計、または pending の自分の取引のみ（班長は不可）。
  if (!canEditTransaction(access, transaction, auth.profileId)) {
    const isOwner = transaction.created_by === auth.profileId;
    return {
      error: isOwner
        ? "受付中以外のデータは編集できません"
        : "更新できませんでした（権限がない可能性があります）",
    };
  }

  // Moving to another group needs permission on the destination. Unchanged
  // groups are not re-checked, so legacy rows stay editable.
  if (values.accounting_group_id !== transaction.accounting_group_id) {
    const groupCheck = await checkFilingGroup(
      auth.supabase,
      access,
      values.accounting_group_id,
    );
    if (!groupCheck.ok) return { error: groupCheck.error };
  }

  // receipt_url: undefined = keep, null = clear, same value = keep (legacy
  // paths included). A changed value must be an object the caller uploaded.
  const previousReceiptPath = transaction.receipt_url;
  const isReceiptChanged =
    values.receipt_url !== undefined &&
    values.receipt_url !== previousReceiptPath;
  if (
    isReceiptChanged &&
    values.receipt_url != null &&
    !isReceiptPathOwnedBy(values.receipt_url, auth.userId)
  ) {
    return { error: RECEIPT_PATH_ERROR };
  }

  const updateDate = formatDateForDatabase(values.date);
  const { data: fy, error: fyError } = await auth.supabase
    .from("fiscal_years")
    .select("year")
    .lte("start_date", updateDate)
    .gte("end_date", updateDate)
    .single();

  // Every transaction must belong to a fiscal year (Issue #66): a date no
  // fiscal year covers would hide the row from the ledger.
  if (fyError || !fy) {
    return { error: fiscalYearFailureMessage(fyError, "updateTransaction") };
  }

  // Moving a past fiscal year's transaction into another year is admin-only;
  // otherwise 会計 could move a past row into the current year and approve it
  // (D7).
  const newFiscalYearId = fy.year;
  if (!isAdmin(access) && newFiscalYearId !== transaction.fiscal_year_id) {
    const isStoredYearCurrent = await isCurrentFiscalYear(
      auth.supabase,
      transaction.fiscal_year_id,
    );
    if (isStoredYearCurrent === null) {
      return { error: "会計年度の取得に失敗しました" };
    }
    if (!isStoredYearCurrent) {
      return { error: "過年度の取引を別の年度に移せるのは管理者のみです" };
    }
  }

  if (walletChanged) {
    const fiscalYears = {
      storedIsCurrent:
        (await isCurrentFiscalYear(auth.supabase, transaction.fiscal_year_id)) ===
        true,
      newIsCurrent:
        (await isCurrentFiscalYear(auth.supabase, newFiscalYearId)) === true,
    };
    if (!canChangeTransactionWallet(access, fiscalYears)) {
      return { error: "過年度の財布を変更できるのは管理者のみです" };
    }
    if (!(await isActiveWallet(auth.supabase, requestedWalletId))) {
      return { error: "有効な財布を選択してください" };
    }
  }

  const effectiveType = values.type;
  const finalAmount =
    effectiveType === "expense"
      ? -Math.abs(values.amount)
      : Math.abs(values.amount);

  const contentUpdates: TablesUpdate<"transactions"> = {
    amount: finalAmount,
    description: values.description,
    fiscal_year_id: newFiscalYearId,
    date: formatDateForDatabase(values.date),
    accounting_group_id: values.accounting_group_id,
    transaction_kind: effectiveType === "expense" ? "expense" : "income",
    ...(values.receipt_url !== undefined && { receipt_url: values.receipt_url }),
    ...(values.remarks !== undefined && { remarks: values.remarks }),
  };

  // 申請者・承認者の付け替えは管理者のみ（それ以外の値は無視する）。
  const canReassign = canReassignTransactionPeople(access);
  const newCreatedBy =
    canReassign && values.created_by !== undefined
      ? (normalizeAccountingUserId(values.created_by, accountingUserId) ??
        values.created_by)
      : transaction.created_by;
  const requestedApprovedBy =
    canReassign && values.approved_by !== undefined
      ? normalizeAccountingUserId(
          values.approved_by === "clear" ? null : values.approved_by,
          accountingUserId,
        )
      : undefined;

  // 承認項目は実際に変わる場合だけ書き込む（フォームは現在値を毎回送るため）。
  // 承認ステータスの直接変更は管理者・会計のみ。通常の承認フローは
  // updateTransactionStatus を使う。
  const requestedStatus = isAdminOrAccounting(access)
    ? values.approval_status
    : undefined;
  const isStatusChanged =
    requestedStatus !== undefined &&
    requestedStatus !== transaction.approval_status;
  const isApprovedByChanged =
    requestedApprovedBy !== undefined &&
    requestedApprovedBy !== transaction.approved_by;

  // A rejection needs a reason: always when the status becomes rejected, and
  // when a different reason is given for an already rejected row. formSchema
  // only checks the length, so an empty reason on an unchanged rejected row
  // (e.g. a legacy row with no reason) is allowed and keeps the stored value.
  let rejectedReason: string | undefined;
  let isReasonChanged = false;
  if (requestedStatus === "rejected") {
    const reasonResult = parseRejectedReason(values.rejected_reason);
    if (!reasonResult.ok && isStatusChanged) {
      return { error: reasonResult.error };
    }
    // An unchanged rejected row saved without a reason keeps the stored one.
    if (reasonResult.ok) {
      rejectedReason = reasonResult.reason;
      isReasonChanged =
        !isStatusChanged && reasonResult.reason !== transaction.rejected_reason;
    }
  }

  const now = new Date().toISOString();
  let approvalUpdates: ApprovalFields = {};

  if (isStatusChanged || isApprovedByChanged || isReasonChanged) {
    const isOwnRow =
      transaction.created_by === auth.profileId ||
      newCreatedBy === auth.profileId;
    const isCurrentYear = isAdmin(access)
      ? true
      : await isCurrentFiscalYearPair(
          auth.supabase,
          transaction.fiscal_year_id,
          newFiscalYearId,
        );
    if (isCurrentYear === null) {
      return { error: "会計年度の取得に失敗しました" };
    }
    if (
      !canSetApprovalFieldsDirectly(access, {
        isOwnRow,
        isCurrentFiscalYear: isCurrentYear,
      })
    ) {
      if (isOwnRow) {
        return { error: "自分の申請の承認ステータスは変更できません" };
      }
      return { error: "過年度の承認ステータスは管理者のみ変更できます" };
    }

    approvalUpdates = {
      ...(isStatusChanged &&
        approvalFieldsForStatusChange(
          requestedStatus,
          auth.profileId,
          now,
          rejectedReason,
        )),
      ...(isReasonChanged && { rejected_reason: rejectedReason }),
      ...(isApprovedByChanged && { approved_by: requestedApprovedBy }),
    };
  }

  if (
    isStatusChanged &&
    requestedStatus === "rejected" &&
    walletChanged
  ) {
    return { error: "却下時に財布は変更できません" };
  }

  if (isStatusChanged && requestedStatus === "approved") {
    const effectiveWalletId = walletChanged
      ? requestedWalletId
      : transaction.financial_account_id;
    if (!effectiveWalletId || !(await isActiveWallet(auth.supabase, effectiveWalletId))) {
      return { error: "有効な財布を選択してから承認してください" };
    }
  }

  const updates: TablesUpdate<"transactions"> = {
    ...contentUpdates,
    ...(walletChanged && requestedWalletId && {
      financial_account_id: requestedWalletId,
    }),
    ...(canReassign &&
      newCreatedBy !== transaction.created_by && { created_by: newCreatedBy }),
    ...approvalUpdates,
  };

  // Conditional write: every value read above that the permission checks depend
  // on must be unchanged, so a concurrent decision or
  // correction is never overwritten. RLS or a concurrent change leaves 0 rows,
  // which is reported as an error.
  let updateQuery = auth.supabase
    .from("transactions")
    .update(updates)
    .eq("id", id)
    .eq("approval_status", transaction.approval_status)
    .is("deleted_at", null);
  updateQuery =
    transaction.created_by === null
      ? updateQuery.is("created_by", null)
      : updateQuery.eq("created_by", transaction.created_by);
  updateQuery =
    transaction.approved_by === null
      ? updateQuery.is("approved_by", null)
      : updateQuery.eq("approved_by", transaction.approved_by);
  updateQuery =
    transaction.approved_at === null
      ? updateQuery.is("approved_at", null)
      : updateQuery.eq("approved_at", transaction.approved_at);
  updateQuery =
    transaction.rejected_reason === null
      ? updateQuery.is("rejected_reason", null)
      : updateQuery.eq("rejected_reason", transaction.rejected_reason);
  updateQuery = updateQuery.eq("fiscal_year_id", transaction.fiscal_year_id);
  updateQuery =
    transaction.financial_account_id === null
      ? updateQuery.is("financial_account_id", null)
      : updateQuery.eq("financial_account_id", transaction.financial_account_id);

  const { data: updatedRows, error: updateError } =
    await updateQuery.select("id");

  if (updateError) {
    const receiptMessage = receiptAttachmentErrorMessage(updateError);
    if (receiptMessage) return { error: receiptMessage };
    reportError(updateError, "updateTransaction Update error");
    return { error: "更新に失敗しました。しばらくしてから再試行してください。" };
  }
  if (!updatedRows || updatedRows.length !== 1) {
    return { error: STALE_TRANSACTION_ERROR };
  }

  // Remove the replaced file only after the record points to the new one.
  // The helper re-checks references, so a no-op update keeps the old file.
  if (isReceiptChanged) {
    await removeReplacedReceipt({
      oldPath: previousReceiptPath,
      newPath: values.receipt_url,
      actorUserId: auth.userId,
    });
  }

  revalidatePath("/ledger");
  revalidatePath("/applications");
  return { success: true };
}

/** Both the stored and the new fiscal year must be current. */
async function isCurrentFiscalYearPair(
  supabase: SupabaseServerClient,
  storedFiscalYearId: number,
  newFiscalYearId: number,
): Promise<boolean | null> {
  const stored = await isCurrentFiscalYear(supabase, storedFiscalYearId);
  if (stored !== true || newFiscalYearId === storedFiscalYearId) return stored;
  return isCurrentFiscalYear(supabase, newFiscalYearId);
}

export async function deleteTransaction(id: string) {
  // Validate id
  const validation = deleteTransactionSchema.safeParse({ id });
  if (!validation.success) {
    return { error: "入力データが不正です" };
  }

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (isTier7(authResult.access)) return { error: "申請の削除権限がありません" };
  const auth = authResult.context;
  const access = authResult.access;

  const { data: transaction, error: txFetchError } = await auth.supabase
    .from("transactions")
    .select(
      "transaction_kind, created_by, approval_status, amount, description, accounting_group_id",
    )
    .eq("id", id)
    .single();

  if (txFetchError || !transaction) {
    console.error("[deleteTransaction] Fetch error:", txFetchError);
    if (txFetchError?.code !== POSTGREST_NO_ROWS_CODE) {
      captureError(txFetchError ?? new Error("Transaction row missing"), "deleteTransaction Fetch error");
    }
    return { error: "対象のデータが見つかりません" };
  }

  const linkRefusal = await refuseSubsidyLinkedTransaction(auth.supabase, id, "deleteTransaction");
  if (linkRefusal) return linkRefusal;

  const clubWrite = await checkExistingClubWrite(
    auth.supabase,
    access,
    transaction.accounting_group_id,
  );
  if (!clubWrite.ok) return { error: clubWrite.error };

  if (!canDeleteTransaction(access, transaction, auth.profileId)) {
    return { error: "削除する権限がありません。" };
  }

  const { data: deletedRows, error: deleteError } = await auth.supabase
    .from("transactions")
    .delete()
    .eq("id", id)
    .select("id");

  if (deleteError) {
    reportError(deleteError, "deleteTransaction Delete error");
    return { error: "削除に失敗しました。しばらくしてから再試行してください。" };
  }
  // RLS (or a concurrent change) can filter the DELETE to 0 rows.
  if (!deletedRows || deletedRows.length !== 1) {
    return { error: STALE_TRANSACTION_ERROR };
  }

  revalidatePath("/ledger");
  revalidatePath("/applications");
  return { success: true };
}
