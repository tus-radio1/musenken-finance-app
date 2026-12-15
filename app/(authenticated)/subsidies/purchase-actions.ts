"use server";

import { z } from "zod";
import { revalidatePath } from "next/cache";
import { resolveAuthWithRoles } from "@/lib/auth/context";
import { isAdmin, isTier7 } from "@/lib/roles/permissions";
import { removeReplacedReceipt } from "@/lib/receipt-storage";
import type { Json, Database } from "@/lib/database.types";
import {
  recordSubsidyPurchaseSchema, linkExistingSubsidyPurchaseSchema, updateLinkedPurchaseSchema,
  deleteLinkedPurchaseSchema, unlinkSubsidyPurchaseSchema, decideLinkedPurchaseSchema, purchaseResultSchema,
  UNLINK_ERROR_MESSAGES,
  purchaseErrorKey, purchaseErrorMessage, type PurchaseActionResult, type PURCHASE_OPERATIONS,
  correctLinkedPurchaseAllocationSchema, correctionResultSchema, type CorrectionActionResult,
  type CorrectLinkedPurchaseAllocationInput,
} from "@/lib/subsidy-purchase";
import { reportError } from "@/lib/report-error";
import { receiptAttachmentErrorMessage } from "@/lib/receipt-attachment-errors";

type Operation = typeof PURCHASE_OPERATIONS[number];
async function executePurchase<T extends { transaction_id: string }>(schema: z.ZodType<T>, input: T, operation: Operation): Promise<PurchaseActionResult> {
  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (isTier7(authResult.access)) return { error: purchaseErrorMessage("subsidy_purchase_permission_denied") };
  const parsed = schema.safeParse(input);
  if (!parsed.success) return { error: purchaseErrorMessage("subsidy_invalid_input"), errorKey: "subsidy_invalid_input" };
  const auth = authResult.context;
  // Schema keys map one-to-one onto the exact SQL signature, never arbitrary patches.
  const args = Object.fromEntries(Object.entries(parsed.data).map(([key, value]) => [`p_${key}`, value])) as Record<string, Json>;
  try {
    const { data, error } = await auth.supabase.rpc(operation, args as Database["public"]["Functions"][Operation]["Args"]);
    if (error) {
      // Receipt guard errors share SQLSTATEs with other purchase errors (23514 reads as an invariant failure): map them first.
      const receiptMessage = receiptAttachmentErrorMessage(error);
      if (receiptMessage) return { error: receiptMessage };
      const key = purchaseErrorKey(error);
      if (key === "unknown") reportError(error, `purchase RPC ${operation}`);
      // Keep uploads on failure: even a transport failure may follow a commit.
      return { error: purchaseErrorMessage(key), errorKey: key, uncertain: key === "unknown" };
    }
    const result = purchaseResultSchema.safeParse(data);
    if (!result.success || result.data.transaction_id !== input.transaction_id || result.data.operation !== operation) {
      reportError(result.success ? new Error("identity mismatch") : result.error, `purchase RPC ${operation} Invalid result`);
      return { error: purchaseErrorMessage("unknown"), errorKey: "unknown", uncertain: true };
    }
    if (!result.data.noop && !result.data.replayed) {
      if (operation === "update_linked_purchase" && result.data.old_receipt_url !== result.data.new_receipt_url) {
        await removeReplacedReceipt({ oldPath: result.data.old_receipt_url, newPath: result.data.new_receipt_url, actorUserId: auth.userId });
      }
      for (const path of ["/applications", "/ledger", "/budget", "/subsidies", "/subsidies/manage", "/"]) revalidatePath(path);
    }
    return { success: true, data: result.data };
  } catch (error) {
    reportError(error, `purchase RPC ${operation} Request failed`);
    return { error: purchaseErrorMessage("unknown"), errorKey: "unknown", uncertain: true };
  }
}
export async function recordSubsidyPurchase(input: z.infer<typeof recordSubsidyPurchaseSchema>): Promise<PurchaseActionResult> {
  return executePurchase(recordSubsidyPurchaseSchema, input, "record_subsidy_purchase");
}
export async function linkExistingSubsidyPurchase(input: z.infer<typeof linkExistingSubsidyPurchaseSchema>): Promise<PurchaseActionResult> {
  return executePurchase(linkExistingSubsidyPurchaseSchema, input, "link_existing_subsidy_purchase");
}
export async function updateLinkedPurchase(input: z.infer<typeof updateLinkedPurchaseSchema>): Promise<PurchaseActionResult> {
  return executePurchase(updateLinkedPurchaseSchema, input, "update_linked_purchase");
}
export async function deleteLinkedPurchase(input: z.infer<typeof deleteLinkedPurchaseSchema>): Promise<PurchaseActionResult> {
  return executePurchase(deleteLinkedPurchaseSchema, input, "delete_linked_purchase");
}
/** Removes every purchase link so the 経費申請 stays as an ordinary (部費負担) expense (issue #215 B2). */
export async function unlinkSubsidyPurchase(input: z.infer<typeof unlinkSubsidyPurchaseSchema>): Promise<PurchaseActionResult> {
  const result = await executePurchase(unlinkSubsidyPurchaseSchema, input, "unlink_subsidy_purchase");
  if (!("error" in result) || !result.errorKey) return result;
  const message = Object.hasOwn(UNLINK_ERROR_MESSAGES, result.errorKey) ? UNLINK_ERROR_MESSAGES[result.errorKey as keyof typeof UNLINK_ERROR_MESSAGES] : undefined;
  return message ? { ...result, error: message } : result;
}
export async function decideLinkedPurchase(input: z.infer<typeof decideLinkedPurchaseSchema>): Promise<PurchaseActionResult> {
  return executePurchase(decideLinkedPurchaseSchema, input, "decide_linked_purchase");
}

const AFFECTED_PATHS = ["/applications", "/ledger", "/budget", "/subsidies", "/subsidies/manage", "/"] as const;

/** Admin-only correction of a refunded linked purchase (PR6 section 5). */
export async function correctLinkedPurchaseAllocation(input: CorrectLinkedPurchaseAllocationInput): Promise<CorrectionActionResult> {
  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };
  if (!isAdmin(authResult.access)) {
    return { error: purchaseErrorMessage("subsidy_purchase_permission_denied"), errorKey: "subsidy_purchase_permission_denied" };
  }
  const parsed = correctLinkedPurchaseAllocationSchema.safeParse(input);
  if (!parsed.success) return { error: purchaseErrorMessage("subsidy_invalid_input"), errorKey: "subsidy_invalid_input" };
  const value = parsed.data;
  try {
    const { data, error } = await authResult.context.supabase.rpc("correct_linked_purchase_allocation", {
      p_transaction_id: value.transaction_id, p_expected_tx_version: value.expected_tx_version,
      p_allocations: value.allocations as Json, p_expected_items: value.expected_items as Json,
      p_reason: value.reason, p_dry_run: value.dry_run,
    });
    if (error) {
      const key = purchaseErrorKey(error);
      if (key === "unknown") reportError(error, "purchase RPC correct_linked_purchase_allocation");
      return { error: purchaseErrorMessage(key), errorKey: key, uncertain: key === "unknown" && !value.dry_run };
    }
    const result = correctionResultSchema.safeParse(data);
    if (!result.success || result.data.transaction_id !== value.transaction_id || result.data.dry_run !== value.dry_run) {
      reportError(result.success ? new Error("identity mismatch") : result.error, "purchase RPC correct_linked_purchase_allocation Invalid result");
      return { error: purchaseErrorMessage("unknown"), errorKey: "unknown", uncertain: !value.dry_run };
    }
    if (result.data.applied && !result.data.noop) {
      for (const path of AFFECTED_PATHS) revalidatePath(path);
    }
    return { success: true, data: result.data };
  } catch (error) {
    reportError(error, "purchase RPC correct_linked_purchase_allocation Request failed");
    return { error: purchaseErrorMessage("unknown"), errorKey: "unknown", uncertain: !value.dry_run };
  }
}
