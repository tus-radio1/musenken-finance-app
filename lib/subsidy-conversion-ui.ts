import type { ConversionInput, ConversionResult } from "@/lib/subsidy-conversion";

export type ConversionPreview = { data: ConversionResult; input: ConversionInput };
export type ConversionPreviewState = { preview: ConversionPreview | null; acknowledged: boolean };
export type ConversionPreviewAction =
  | { type: "invalidate"; reason: "allocation" | "reason" | "search" | "submit" }
  | { type: "previewed"; preview: ConversionPreview }
  | { type: "acknowledge"; value: boolean };

export const initialConversionPreviewState: ConversionPreviewState = { preview: null, acknowledged: false };

export function conversionPreviewReducer(
  state: ConversionPreviewState,
  action: ConversionPreviewAction,
): ConversionPreviewState {
  switch (action.type) {
    case "invalidate":
      return initialConversionPreviewState;
    case "previewed":
      return { preview: action.preview, acknowledged: false };
    case "acknowledge":
      return { ...state, acknowledged: action.value };
  }
}

export function canExecuteConversion(input: {
  flag: boolean;
  acknowledged: boolean;
  canExecute: boolean;
  reason: string;
  busy: boolean;
  searching: boolean;
  needsReload: boolean;
}): boolean {
  return input.flag && input.acknowledged && input.canExecute && input.reason.trim().length > 0
    && !input.busy && !input.searching && !input.needsReload;
}

export function conversionAttachmentRequirement(status: string, actualAmount: number | null, hasItemReceipt: boolean) {
  const visible = status === "approved" || status === "unexecuted";
  return {
    visible,
    required: status === "unexecuted" || (status === "approved" && ((actualAmount ?? 0) > 0 || hasItemReceipt)),
  };
}

export function startConversionFlight(guard: { current: boolean }): boolean {
  if (guard.current) return false;
  guard.current = true;
  return true;
}

export function conversionFailureNeedsReload(executing: boolean, error: string): boolean {
  return executing || error === "申請または経費申請が更新されています。再読み込みして確認し直してください";
}

export function visibleConversionBlockers<T extends { code: string }>(blockers: readonly T[], flag: boolean): T[] {
  return flag ? [...blockers] : blockers.filter((blocker) => blocker.code !== "subsidy_linked_feature_disabled");
}

export function conversionBlockerText(input: {
  message: string;
  transactionId: string | null;
  candidates: readonly { transaction_id: string; date: string; description: string | null }[];
}): string {
  const candidate = input.transactionId
    ? input.candidates.find((row) => row.transaction_id === input.transactionId)
    : undefined;
  if (!candidate) return input.message;
  return `${candidate.date} ${candidate.description ?? "概要なし"}: ${input.message}`;
}
