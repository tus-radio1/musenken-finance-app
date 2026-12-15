"use server";

import { z } from "zod";
import { revalidatePath } from "next/cache";
import { resolveAuthWithRoles } from "@/lib/auth/context";
import { canManageSubsidies, isAdmin, isTier7 } from "@/lib/roles/permissions";
import type { AuthContext } from "@/lib/auth/types";
import type { Database, Json } from "@/lib/database.types";
import { readGrantTransaction } from "@/lib/subsidy-grant-data";
import {
  cancelSubsidyGrantSchema,
  completeSubsidyGrantItemsSchema,
  confirmSubsidyGrantSchema,
  createSubsidyGrantSchema,
  decodeGrantResult,
  grantErrorKey,
  grantErrorMessage,
  voidSubsidyGrantSchema,
  type CancelSubsidyGrantInput,
  type CompleteSubsidyGrantItemsInput,
  type ConfirmSubsidyGrantInput,
  type CreateSubsidyGrantInput,
  type GrantActionResult,
  type GrantHistoryEntry,
  type GrantOperation,
  type VoidSubsidyGrantInput,
} from "@/lib/subsidy-grant";
import { reportError } from "@/lib/report-error";
import { receiptAttachmentErrorMessage } from "@/lib/receipt-attachment-errors";

/**
 * Caller-authenticated server actions for the PR7 grant RPCs (spec 8.1).
 * Every mutation runs as the signed-in user through RLS-bound RPCs; there is
 * no service-role write. The DB re-checks every permission and state.
 */

const AFFECTED_PATHS = ["/subsidies", "/subsidies/manage", "/applications", "/ledger", "/budget", "/"] as const;

type Args<T extends GrantOperation> = Database["public"]["Functions"][T]["Args"];

type Authorization = { ok: true; context: AuthContext } | { ok: false; failure: { error: string; errorKey?: "subsidy_grant_permission_denied" } };

async function authorize(adminOnly: boolean): Promise<Authorization> {
  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { ok: false, failure: { error: authResult.error } };
  const { access } = authResult;
  if (isTier7(access) || !canManageSubsidies(access) || (adminOnly && !isAdmin(access))) {
    return { ok: false, failure: { error: grantErrorMessage("subsidy_grant_permission_denied"), errorKey: "subsidy_grant_permission_denied" } };
  }
  return { ok: true, context: authResult.context };
}

function blankToNull(value: string | null): string | null {
  const trimmed = value?.trim() ?? "";
  return trimmed ? trimmed : null;
}

async function callGrantRpc<T extends GrantOperation>(
  operation: T,
  args: Args<T>,
  expected: { transactionId: string | null; dryRun: boolean },
  supabase: AuthContext["supabase"],
): Promise<GrantActionResult> {
  try {
    const { data, error } = await supabase.rpc(operation, args as never);
    if (error) {
      // Receipt guard errors share SQLSTATEs with other grant errors (23514 reads as an invariant failure): map them first.
      const receiptMessage = receiptAttachmentErrorMessage(error);
      if (receiptMessage) return { error: receiptMessage };
      const key = grantErrorKey(error);
      if (key === "unknown" || key === "invariant") reportError(new Error(`${key} (${(error as { code?: string }).code ?? "no code"})`), `grant RPC ${operation}`);
      // An unexpected failure of a real write may still have committed.
      return { error: grantErrorMessage(key), errorKey: key, uncertain: key === "unknown" && !expected.dryRun };
    }
    const result = decodeGrantResult(data, { operation, ...expected });
    if (!result) {
      reportError(new Error("Invalid result"), `grant RPC ${operation}`);
      return { error: grantErrorMessage("unknown"), errorKey: "unknown", uncertain: !expected.dryRun };
    }
    // Dry-runs never revalidate; a replayed create still refreshes the pages.
    if (!result.dry_run && result.applied) {
      for (const path of AFFECTED_PATHS) revalidatePath(path);
    }
    return { success: true, data: result };
  } catch (error) {
    reportError(error, `grant RPC ${operation} Request failed`);
    return { error: grantErrorMessage("unknown"), errorKey: "unknown", uncertain: !expected.dryRun };
  }
}

function invalidInput(): GrantActionResult {
  return { error: grantErrorMessage("subsidy_invalid_input"), errorKey: "subsidy_invalid_input" };
}

/** Register a pending grant. No dry-run exists; the client UUID makes retries idempotent. */
export async function createSubsidyGrant(input: CreateSubsidyGrantInput): Promise<GrantActionResult> {
  const auth = await authorize(false);
  if (!auth.ok) return auth.failure;
  const parsed = createSubsidyGrantSchema.safeParse(input);
  if (!parsed.success) return invalidInput();
  const value = parsed.data;
  return callGrantRpc("create_subsidy_grant", {
    p_transaction_id: value.transaction_id,
    p_grant: value.grant as Json,
    p_allocations: value.allocations as Json,
    p_expected_items: value.expected_items as Json,
  }, { transactionId: value.transaction_id, dryRun: false }, auth.context.supabase);
}

export async function confirmSubsidyGrant(input: ConfirmSubsidyGrantInput): Promise<GrantActionResult> {
  const auth = await authorize(false);
  if (!auth.ok) return auth.failure;
  const parsed = confirmSubsidyGrantSchema.safeParse(input);
  if (!parsed.success) return invalidInput();
  const value = parsed.data;
  const reason = blankToNull(value.reason);
  return callGrantRpc("confirm_subsidy_grant", {
    p_transaction_id: value.transaction_id,
    p_expected_tx_version: value.expected_tx_version,
    p_item_completions: value.item_completions as Json,
    p_expected_items: value.expected_items as Json,
    ...(reason ? { p_reason: reason } : {}),
    p_overpayment_confirmed: value.overpayment_confirmed,
    p_dry_run: value.dry_run,
  }, { transactionId: value.transaction_id, dryRun: value.dry_run }, auth.context.supabase);
}

export async function cancelSubsidyGrant(input: CancelSubsidyGrantInput): Promise<GrantActionResult> {
  const auth = await authorize(false);
  if (!auth.ok) return auth.failure;
  const parsed = cancelSubsidyGrantSchema.safeParse(input);
  if (!parsed.success) return invalidInput();
  const value = parsed.data;
  return callGrantRpc("cancel_subsidy_grant", {
    p_transaction_id: value.transaction_id,
    p_expected_tx_version: value.expected_tx_version,
    p_expected_items: value.expected_items as Json,
    p_reason: value.reason,
    p_dry_run: value.dry_run,
  }, { transactionId: value.transaction_id, dryRun: value.dry_run }, auth.context.supabase);
}

export async function completeSubsidyGrantItems(input: CompleteSubsidyGrantItemsInput): Promise<GrantActionResult> {
  const auth = await authorize(false);
  if (!auth.ok) return auth.failure;
  const parsed = completeSubsidyGrantItemsSchema.safeParse(input);
  if (!parsed.success) return invalidInput();
  const value = parsed.data;
  return callGrantRpc("complete_subsidy_grant_items", {
    p_expected_items: value.expected_items as Json,
    p_reason: value.reason,
    p_dry_run: value.dry_run,
  }, { transactionId: null, dryRun: value.dry_run }, auth.context.supabase);
}

/** Admin-only recording-error correction of a confirmed grant (Q1 = A). */
export async function voidSubsidyGrant(input: VoidSubsidyGrantInput): Promise<GrantActionResult> {
  const auth = await authorize(true);
  if (!auth.ok) return auth.failure;
  const parsed = voidSubsidyGrantSchema.safeParse(input);
  if (!parsed.success) return invalidInput();
  const value = parsed.data;
  return callGrantRpc("void_subsidy_grant", {
    p_transaction_id: value.transaction_id,
    p_expected_tx_version: value.expected_tx_version,
    p_expected_items: value.expected_items as Json,
    p_reason: value.reason,
    p_recording_error_confirmed: value.recording_error_confirmed,
    p_dry_run: value.dry_run,
  }, { transactionId: value.transaction_id, dryRun: value.dry_run }, auth.context.supabase);
}

export type GrantTransactionFetch = { entry: GrantHistoryEntry } | { error: string };

/**
 * Authoritative current state of one grant, read through RLS. Used after a
 * create (including a replay) before any confirmation is offered.
 */
export async function fetchGrantTransaction(transactionId: string): Promise<GrantTransactionFetch> {
  const auth = await authorize(false);
  if (!auth.ok) return { error: auth.failure.error };
  if (!z.string().uuid().safeParse(transactionId).success) return { error: grantErrorMessage("subsidy_invalid_input") };
  try {
    const entry = await readGrantTransaction(auth.context, transactionId);
    return entry ? { entry } : { error: grantErrorMessage("subsidy_grant_not_found") };
  } catch (error) {
    reportError(error, "grant read Fetch failed");
    return { error: "入金の最新の状態を取得できませんでした。再読み込みしてください" };
  }
}
