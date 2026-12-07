"use server";

import { readAllSubsidies, readProfilesList } from "@/lib/subsidies-data";
import {
  updateSubsidyStatusSchema,
  updateSubsidyItemSchema,
  deleteSubsidyItemSchema,
  validateInput,
} from "@/lib/validations";
import { revalidatePath } from "next/cache";
import { resolveAuthWithRoles } from "@/lib/auth/context";
import {
  canManageSubsidies,
  canSoftDeleteSubsidyItems,
  isTier7,
} from "@/lib/roles/permissions";
import {
  RECEIPT_PATH_ERROR_MESSAGE,
  checkReceiptPathUpdates,
} from "@/lib/receipt-upload";
import { removeReplacedReceipt } from "@/lib/receipt-storage";
import {
  decodeSubsidyStatusResult,
  getSubsidyStatusErrorKey,
  mapSubsidyStatusError,
} from "@/lib/subsidy-status";

export async function fetchAllSubsidies(year?: number) {
  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error, data: [] };
  const auth = authResult.context;
  const access = authResult.access;

  return readAllSubsidies(auth, access, year);
}

export async function fetchProfilesList() {
  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error, data: [] };
  if (isTier7(authResult.access) || !canManageSubsidies(authResult.access)) {
    return { error: "権限がありません", data: [] };
  }
  return readProfilesList(authResult.context);
}

const SUBSIDY_NOT_UPDATED_ERROR = "対象の申請を更新できませんでした。再読み込みしてください";
const SUBSIDY_REVALIDATE_PATHS = [
  "/subsidies",
  "/subsidies/manage",
  "/",
  "/ledger",
  "/budget",
] as const;

export async function updateSubsidyStatus(input: {
  id: string;
  expectedFrom: string;
  expectedVersion: number;
  to: string;
  reason?: string;
  approvedAmount?: number;
  dryRun: boolean;
}) {
  const inputValidation = validateInput(updateSubsidyStatusSchema, input);
  if (!inputValidation.success) {
    return { error: "入力データが不正です" };
  }
  const statusInput = inputValidation.data;

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  const auth = authResult.context;
  const access = authResult.access;

  if (!canManageSubsidies(access)) {
    return { error: "権限がありません" };
  }

  const { data, error } = await auth.supabase.rpc("set_subsidy_status", {
    p_id: statusInput.id,
    p_expected_from: statusInput.expectedFrom,
    p_expected_version: statusInput.expectedVersion,
    p_to: statusInput.to,
    p_reason: statusInput.reason || undefined,
    p_approved_amount: statusInput.approvedAmount,
    p_dry_run: statusInput.dryRun,
  });

  if (error) {
    const errorKey = getSubsidyStatusErrorKey(error);
    console.error("updateSubsidyStatus RPC error:", {
      code: error.code,
      key: errorKey,
    });
    return { error: mapSubsidyStatusError(errorKey), errorKey };
  }

  const statusResult = decodeSubsidyStatusResult(data);
  if (!statusResult) {
    console.error("updateSubsidyStatus RPC returned malformed data");
    return { error: "ステータスの更新に失敗しました", errorKey: "unknown" as const };
  }

  if (!statusInput.dryRun && statusResult.applied) {
    for (const path of SUBSIDY_REVALIDATE_PATHS) revalidatePath(path);
  }
  return { success: true, result: statusResult };
}

export async function updateSubsidyItem(
  id: string,
  updates: {
    category?: string;
    term?: number;
    expense_type?: string;
    accounting_group_id?: string;
    name?: string;
    applicant_id?: string;
    requested_amount?: number;
    approved_amount?: number;
    actual_amount?: number;
    created_at?: string;
    receipt_date?: string | null;
    receipt_url?: string | null;
    remarks?: string;
    usage_period?: string | null;
    justification?: string | null;
    evidence_url?: string | null;
  },
) {
  const inputValidation = validateInput(updateSubsidyItemSchema, {
    id,
    updates,
  });
  if (!inputValidation.success) {
    return { error: "入力データが不正です" };
  }
  // Only schema-validated fields are written; unknown keys (status,
  // fiscal_year_id, deleted_at, ...) are stripped by the schema.
  const validatedUpdates = inputValidation.data.updates;

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  const auth = authResult.context;
  const access = authResult.access;

  if (!canManageSubsidies(access)) {
    return { error: "権限がありません" };
  }

  // Current file paths, read from the DB for the ownership rule and cleanup.
  const { data: item, error: fetchError } = await auth.supabase
    .from("subsidy_items")
    .select("receipt_url, evidence_url")
    .eq("id", id)
    .is("deleted_at", null)
    .single();

  if (fetchError || !item) {
    return { error: "支援金申請情報の取得に失敗しました" };
  }

  // A replaced receipt / evidence path must be an object the editor uploaded
  // (admins and accounting staff upload into their own storage prefix).
  const receiptCheck = checkReceiptPathUpdates(validatedUpdates, item, auth.userId);
  if (!receiptCheck.ok) {
    return { error: RECEIPT_PATH_ERROR_MESSAGE };
  }
  const updatesToWrite = { ...validatedUpdates, ...receiptCheck.normalized };

  // Uses createClient() with RLS - authorization is enforced by RLS policies
  const { data: updatedRows, error } = await auth.supabase
    .from("subsidy_items")
    .update(updatesToWrite)
    .eq("id", id)
    .is("deleted_at", null)
    .select("id,version");

  if (error) {
    console.error("updateSubsidyItem error:", JSON.stringify(error, null, 2));
    return { error: "申請情報の更新に失敗しました" };
  }
  if (!updatedRows || updatedRows.length !== 1) {
    return { error: SUBSIDY_NOT_UPDATED_ERROR };
  }

  // Remove replaced files only after the update succeeded. The helper only
  // deletes objects in the editor's own prefix, so an applicant's file that an
  // admin replaced is intentionally left as an orphan.
  for (const column of receiptCheck.changed) {
    await removeReplacedReceipt({
      oldPath: item[column],
      newPath: receiptCheck.normalized[column],
      actorUserId: auth.userId,
    });
  }

  revalidatePath("/subsidies");
  revalidatePath("/subsidies/manage");
  revalidatePath("/");
  revalidatePath("/ledger");
  revalidatePath("/budget");
  return { success: true, version: updatedRows[0].version };
}

export async function deleteSubsidyItem(id: string) {
  const inputValidation = validateInput(deleteSubsidyItemSchema, { id });
  if (!inputValidation.success) {
    return { error: "入力データが不正です" };
  }

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  const auth = authResult.context;
  const access = authResult.access;

  // Admins and accounting can soft-delete through the narrow RPC.
  if (!canSoftDeleteSubsidyItems(access)) {
    return { error: "権限がありません" };
  }

  // The RPC only sets deleted_at after checking admin/accounting by name.
  // It returns the affected ID without granting SELECT on deleted items.
  const { data: deletedId, error } = await auth.supabase.rpc(
    "soft_delete_subsidy_item",
    { p_id: id },
  );

  if (error) {
    console.error("deleteSubsidyItem error:", JSON.stringify(error, null, 2));
    return { error: "申請の削除に失敗しました" };
  }
  if (deletedId !== id) {
    return { error: SUBSIDY_NOT_UPDATED_ERROR };
  }

  revalidatePath("/subsidies");
  revalidatePath("/subsidies/manage");
  revalidatePath("/");
  return { success: true };
}
