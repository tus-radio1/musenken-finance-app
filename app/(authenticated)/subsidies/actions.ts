"use server";

/**
 * 支援金申請の Server Actions。
 *
 * 権限モデル:
 *   - createSubsidyItem: ログイン済みユーザー（status は常に "pending" で開始）
 *   - updateMySubsidyItem: 申請者本人のみ。pending → 全フィールド編集可、
 *     approved → receipt_url のみ変更可（領収書提出用）
 *   - deleteMySubsidyItem: 申請者本人は pending のみ削除可（RLS:
 *     subsidy_items_delete_own_pending）。管理者は全ステータスを論理削除可
 */

import { revalidatePath } from "next/cache";
import { z } from "zod";
import type { Json, TablesUpdate } from "@/lib/database.types";
import { subsidyFormSchema } from "@/lib/schema";
import { resolveAuthWithRoles } from "@/lib/auth/context";
import { isAdmin, isTier7 } from "@/lib/roles/permissions";
import { formatDateForDatabase } from "@/lib/date";
import {
  RECEIPT_PATH_ERROR_MESSAGE,
  checkReceiptPathUpdates,
  isReceiptPathOwnedBy,
} from "@/lib/receipt-upload";
import { removeReplacedReceipt } from "@/lib/receipt-storage";
import { receiptAttachmentErrorMessage } from "@/lib/receipt-attachment-errors";
import { discardReceiptUpload } from "@/app/actions";
import { getStatusDisplay } from "@/lib/status-display";
import {
  updateMySubsidyItemSchema,
  deleteSubsidyItemSchema,
  validateInput,
} from "@/lib/validations";
import { getSubsidyItemGuardMessage, getSubsidyStatusErrorKey } from "@/lib/subsidy-status";
import {
  APPLICANT_ITEM_GROUP_LOCKED_MESSAGE,
  ITEM_DELETE_BLOCKED_BY_LINKS_MESSAGE,
  isItemLinksForeignKeyViolation,
} from "@/lib/subsidy-item-links";
import { captureError, reportError } from "@/lib/report-error";

const SUBSIDY_STALE_ERROR =
  "申請の状態が変更されたため削除できませんでした。再読み込みしてください";

const createSubsidyItemServerSchema = subsidyFormSchema.extend({
  evidence_url: z
    .string({
      error: (issue) =>
        issue.input === undefined
          ? "根拠書類をアップロードしてください"
          : undefined,
    })
    .trim()
    .min(1, "根拠書類をアップロードしてください"),
});

export async function createSubsidyItem(values: z.infer<typeof subsidyFormSchema>) {
  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (isTier7(authResult.access)) return { error: "申請の作成権限がありません" };
  let saved = false;
  try {
    const result = await persistSubsidyItem(values);
    saved = "success" in result;
    return result;
  } finally {
    if (!saved && values && typeof values.evidence_url === "string" && values.evidence_url) {
      await discardReceiptUpload(values.evidence_url);
    }
  }
}

async function persistSubsidyItem(
  values: z.infer<typeof subsidyFormSchema>,
) {
  const inputValidation = validateInput(createSubsidyItemServerSchema, values);
  if (!inputValidation.success) {
    return { error: inputValidation.error };
  }

  const validatedValues = inputValidation.data;

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (isTier7(authResult.access)) return { error: "申請の作成権限がありません" };
  const auth = authResult.context;

  // The evidence file must be an object uploaded through the receipt upload flow.
  if (!isReceiptPathOwnedBy(validatedValues.evidence_url, auth.userId)) {
    return { error: RECEIPT_PATH_ERROR_MESSAGE };
  }

  // 現在の会計年度を取得
  const { data: fy } = await auth.supabase
    .from("fiscal_years")
    .select("year")
    .eq("is_current", true)
    .single();

  if (!fy) return { error: "現在の会計年度が設定されていません" };

  const { error } = await auth.supabase.from("subsidy_items").insert({
    category: validatedValues.category,
    term: validatedValues.term,
    expense_type: validatedValues.expense_type,
    income_type: validatedValues.income_type,
    date: formatDateForDatabase(validatedValues.date),
    accounting_group_id: validatedValues.accounting_group_id,
    applicant_id: auth.profileId,
    fiscal_year_id: fy.year,
    name: validatedValues.name,
    requested_amount: validatedValues.requested_amount,
    justification: validatedValues.justification,
    usage_period: validatedValues.usage_period || null,
    remarks: validatedValues.remarks || null,
    evidence_url: validatedValues.evidence_url,
    status: "pending",
  });

  if (error) {
    const receiptMessage = receiptAttachmentErrorMessage(error);
    if (receiptMessage) return { error: receiptMessage };
    reportError(error, "Subsidy insert error");
    return { error: "支援金申請の登録に失敗しました" };
  }

  revalidatePath("/subsidies");
  revalidatePath("/");
  return { success: true };
}

export async function updateMySubsidyItem(
  id: string,
  values: {
    category?: string;
    term?: number;
    expense_type?: string;
    income_type?: string;
    date?: Date;
    accounting_group_id?: string;
    name?: string;
    requested_amount?: number;
    justification?: string;
    usage_period?: string;
    remarks?: string | null;
    receipt_url?: string | null;
    evidence_url?: string | null;
  },
) {
  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (isTier7(authResult.access)) return { error: "申請の変更権限がありません" };
  const inputValidation = validateInput(updateMySubsidyItemSchema, {
    id,
    values,
  });
  if (!inputValidation.success) {
    return { error: "入力データが不正です" };
  }
  // Only schema-validated fields are used below; unknown keys (status,
  // approved_amount, applicant_id, ...) are stripped by the schema.
  const validatedValues = inputValidation.data.values;

  const auth = authResult.context;

  // Ensure the user actually owns this subsidy item and it is currently 'pending'
  const { data: item, error: fetchError } = await auth.supabase
    .from("subsidy_items")
    .select("status, applicant_id, receipt_url, evidence_url, ledger_mode, accounting_group_id")
    .eq("id", id)
    .is("deleted_at", null)
    .single();

  if (fetchError || !item) {
    return { error: "支援金申請情報の取得に失敗しました" };
  }

  if (item.applicant_id !== auth.profileId) {
    return { error: "他人の申請は編集できません" };
  }

  if (item.status !== "pending" && item.status !== "approved") {
    return {
      error: `受付中または${getStatusDisplay("subsidy", "approved").label}の申請のみ編集できます`,
    };
  }

  if (item.ledger_mode === "linked" && Object.hasOwn(values, "receipt_url")) {
    return { error: "領収書は品目ではなく経費申請に登録してください" };
  }

  // Purchases linked to the item pin its group (issue #215); the RPC refuses it
  // too, this only gives the answer before any write. 申請額 stays editable.
  if (
    item.ledger_mode === "linked" &&
    validatedValues.accounting_group_id !== undefined &&
    validatedValues.accounting_group_id !== item.accounting_group_id
  ) {
    const { data: links, error: linksError } = await auth.supabase
      .from("subsidy_item_links").select("id").eq("subsidy_item_id", id).limit(1);
    if (linksError) return { error: "申請情報の更新に失敗しました" };
    if ((links?.length ?? 0) > 0) return { error: APPLICANT_ITEM_GROUP_LOCKED_MESSAGE };
  }

  let updateData: TablesUpdate<"subsidy_items">;
  if (item.status === "approved") {
    // approved: applicants may update only the receipt and remarks.
    updateData = {};
    if (validatedValues.receipt_url !== undefined) {
      updateData.receipt_url = validatedValues.receipt_url;
    }
    if (validatedValues.remarks !== undefined) {
      updateData.remarks = validatedValues.remarks;
    }
  } else {
    // pending: general fields + evidence_url (receipt_url is not allowed)
    // receipt_url は pending 時に更新不可のため分割代入で除外
    // eslint-disable-next-line @typescript-eslint/no-unused-vars
    const { receipt_url: _receipt_url, date, ...rest } = validatedValues;
    updateData = { ...rest };
    if (date) {
      updateData.date = formatDateForDatabase(date);
    }
  }

  // A replaced receipt / evidence path must be an object the caller uploaded.
  const receiptCheck = checkReceiptPathUpdates(updateData, item, auth.userId);
  if (!receiptCheck.ok) {
    return { error: RECEIPT_PATH_ERROR_MESSAGE };
  }
  updateData = { ...updateData, ...receiptCheck.normalized };

  const { data: mutationResult, error: updateError } = await auth.supabase.rpc(
    "update_own_subsidy_item",
    {
      p_id: id,
      p_expected_status: item.status,
      p_patch: updateData as Json,
    },
  );
  if (updateError) {
    console.error("updateMySubsidyItem RPC error:", updateError);
    if (updateError.code === "P0002") {
      return { error: "申請の状態が変更されたため更新できませんでした。再読み込みしてください" };
    }
    if (getSubsidyStatusErrorKey(updateError) === "subsidy_item_linked_content_locked") {
      return { error: APPLICANT_ITEM_GROUP_LOCKED_MESSAGE };
    }
    const guardMessage = getSubsidyItemGuardMessage(updateError);
    if (guardMessage) return { error: guardMessage };
    const receiptMessage = receiptAttachmentErrorMessage(updateError);
    if (receiptMessage) return { error: receiptMessage };
    if (updateError.code === "42501") {
      return {
        error: updateError.message.includes("owner")
          ? "他人の申請は編集できません"
          : RECEIPT_PATH_ERROR_MESSAGE,
      };
    }
    captureError(updateError, "updateMySubsidyItem RPC error");
    return { error: "申請情報の更新に失敗しました" };
  }
  if (!mutationResult || typeof mutationResult !== "object" || Array.isArray(mutationResult)) {
    reportError(new Error("RPC returned an invalid result"), "updateMySubsidyItem");
    return { error: "申請の状態が変更されたため更新できませんでした。再読み込みしてください" };
  }

  const paths = mutationResult as {
    id: string;
    old_receipt_url: string | null;
    old_evidence_url: string | null;
    new_receipt_url: string | null;
    new_evidence_url: string | null;
  };

  // Remove replaced files only after the record points to the new ones.
  // Both old and new paths come from the locked-row RPC result, never input.
  if (paths.id !== id) {
    reportError(new Error("RPC returned a mismatched id"), "updateMySubsidyItem");
    return { error: "申請情報の更新に失敗しました" };
  }
  const cleanupPaths = [
    {
      oldPath: paths.old_receipt_url,
      newPath: paths.new_receipt_url,
    },
    {
      oldPath: paths.old_evidence_url,
      newPath: paths.new_evidence_url,
    },
  ];
  for (const { oldPath, newPath } of cleanupPaths) {
    if (oldPath === newPath) continue;
    await removeReplacedReceipt({
      oldPath,
      newPath,
      actorUserId: auth.userId,
    });
  }

  revalidatePath("/subsidies");
  return { success: true };
}

export async function deleteMySubsidyItem(id: string) {
  const inputValidation = validateInput(deleteSubsidyItemSchema, { id });
  if (!inputValidation.success) {
    return { error: "入力データが不正です" };
  }

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (isTier7(authResult.access)) return { error: "申請の削除権限がありません" };
  const auth = authResult.context;
  const access = authResult.access;

  // Fetch the item to verify ownership and status
  const { data: item, error: fetchError } = await auth.supabase
    .from("subsidy_items")
    .select("status, applicant_id")
    .eq("id", id)
    .is("deleted_at", null)
    .single();

  if (fetchError || !item) {
    return { error: "支援金申請情報の取得に失敗しました" };
  }

  const actorIsAdmin = isAdmin(access);

  // Only the owner or a global admin can delete
  if (item.applicant_id !== auth.profileId && !actorIsAdmin) {
    return { error: "他人の申請は削除できません" };
  }

  // Only pending items can be deleted (unless global admin)
  if (item.status !== "pending" && !actorIsAdmin) {
    return { error: "受付中以外の申請は削除できません" };
  }

  // A purchase linked to the item blocks the hard delete (FK RESTRICT). Say so
  // before deleting; fail closed when the links cannot be read.
  if (!actorIsAdmin) {
    const { data: links, error: linksError } = await auth.supabase
      .from("subsidy_item_links").select("id").eq("subsidy_item_id", id).limit(1);
    if (linksError) return { error: "申請の削除に失敗しました" };
    if ((links?.length ?? 0) > 0) return { error: ITEM_DELETE_BLOCKED_BY_LINKS_MESSAGE };
  }

  // Delete behavior:
  // - Admins perform a soft delete by setting deleted_at (not restricted by RLS).
  // - Non-admin users hard-delete their own pending item
  //   (policy subsidy_items_delete_own_pending).
  // Either way exactly one row must be affected; RLS or a concurrent status
  // change leaves 0 rows, which is reported as an error.
  const { data: affectedRows, error: dbError } = actorIsAdmin
    ? await auth.supabase
        .from("subsidy_items")
        .update({ deleted_at: new Date().toISOString() })
        .eq("id", id)
        .is("deleted_at", null)
        .select("id")
    : await auth.supabase
        .from("subsidy_items")
        .delete()
        .eq("id", id)
        .eq("applicant_id", auth.profileId)
        .eq("status", "pending")
        .is("deleted_at", null)
        .select("id");

  if (dbError) {
    console.error(
      "deleteMySubsidyItem error:",
      JSON.stringify(dbError, null, 2),
    );
    // A link created after the pre-check still hits the FK.
    if (isItemLinksForeignKeyViolation(dbError)) return { error: ITEM_DELETE_BLOCKED_BY_LINKS_MESSAGE };
    const guardMessage = getSubsidyItemGuardMessage(dbError);
    if (!guardMessage) captureError(dbError, "deleteMySubsidyItem error");
    return { error: guardMessage ?? "申請の削除に失敗しました" };
  }
  if (!affectedRows || affectedRows.length !== 1) {
    return { error: SUBSIDY_STALE_ERROR };
  }

  revalidatePath("/subsidies");
  revalidatePath("/");
  return { success: true };
}
