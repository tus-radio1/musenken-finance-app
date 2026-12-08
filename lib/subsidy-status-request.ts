import type { SubsidyStatus, SubsidyStatusResult } from "@/lib/subsidy-status";

/**
 * Request building and preview rules of the manager status dialog (PR2/PR6).
 * Kept free of React so the dialog's invalidation and execution gates can be
 * unit-tested; the dialog owns only the state.
 */

export type StatusChangeTarget = {
  item: { id: string; status: SubsidyStatus; version: number; ledger_mode: string };
  status: SubsidyStatus;
};

export type StatusChangeRequest = {
  id: string;
  expectedFrom: SubsidyStatus;
  expectedVersion: number;
  to: SubsidyStatus;
  reason?: string;
  approvedAmount?: number;
  partialPurchaseConfirmed?: boolean;
};

const MAX_YEN = 2_147_483_647;

/** The RPC accepts the acknowledgement only for linked receipt-stage targets. */
export function acceptsPartialAcknowledgement(target: StatusChangeTarget): boolean {
  return target.item.ledger_mode === "linked"
    && (target.status === "receipt_received" || target.status === "receipt_submitted");
}

export function parseApprovedAmount(value: string): { amount: number | undefined; valid: boolean } {
  const amount = value.trim() === "" ? undefined : Number(value);
  const valid = amount === undefined || (Number.isInteger(amount) && amount >= 0 && amount <= MAX_YEN);
  return { amount, valid };
}

export function makeStatusChangeRequest(
  target: StatusChangeTarget,
  reason: string,
  approvedAmount: string,
  partialConfirmed = false,
): StatusChangeRequest {
  const { amount, valid } = parseApprovedAmount(approvedAmount);
  const normalizedReason = reason.trim();
  return {
    id: target.item.id,
    expectedFrom: target.item.status,
    expectedVersion: target.item.version,
    to: target.status,
    ...(normalizedReason ? { reason: normalizedReason } : {}),
    ...(amount !== undefined && valid ? { approvedAmount: amount } : {}),
    ...(partialConfirmed && acceptsPartialAcknowledgement(target) ? { partialPurchaseConfirmed: true } : {}),
  };
}

export function sameStatusChangeRequest(left: StatusChangeRequest, right: StatusChangeRequest): boolean {
  return left.id === right.id
    && left.expectedFrom === right.expectedFrom
    && left.expectedVersion === right.expectedVersion
    && left.to === right.to
    && left.reason === right.reason
    && left.approvedAmount === right.approvedAmount
    && left.partialPurchaseConfirmed === right.partialPurchaseConfirmed;
}

/** The partial checkbox appears once the server asked for it and stays until the dialog closes. */
export function showsPartialCheckbox(
  target: StatusChangeTarget,
  prompted: boolean,
  preview: SubsidyStatusResult | null,
): boolean {
  if (!acceptsPartialAcknowledgement(target)) return false;
  return prompted
    || preview?.linked?.partial_acknowledgement_required === true
    || preview?.blockers.some((blocker) => blocker.field === "partial_purchase_confirmed") === true;
}

export type StatusExecuteGate = {
  preview: SubsidyStatusResult | null;
  /** The request the shown preview was made for. */
  previewRequest: StatusChangeRequest | null;
  /** The request the current inputs describe. */
  currentRequest: StatusChangeRequest;
  reason: string;
  approvedAmount: string;
  filingConfirmed: boolean;
  pending: boolean;
};

/** Execution needs a fresh, executable preview for exactly the current inputs. */
export function canExecuteStatusChange(gate: StatusExecuteGate): boolean {
  const { preview, previewRequest, currentRequest } = gate;
  if (!preview?.can_execute || !previewRequest || gate.pending) return false;
  if (!sameStatusChangeRequest(previewRequest, currentRequest)) return false;
  const { amount, valid } = parseApprovedAmount(gate.approvedAmount);
  if (!valid) return false;
  if (preview.reason_required && gate.reason.trim().length === 0) return false;
  if (preview.blockers.some((blocker) => blocker.field === "approved_amount") && amount === undefined) return false;
  // Filing is irreversible (spec R5): it needs the explicit confirmation.
  if (preview.effects.filing_snapshot === "created" && !gate.filingConfirmed) return false;
  return true;
}
