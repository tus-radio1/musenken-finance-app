import { describe, expect, it } from "vitest";
import type { SubsidyStatusResult } from "@/lib/subsidy-status";
import {
  acceptsPartialAcknowledgement,
  canExecuteStatusChange,
  makeStatusChangeRequest,
  sameStatusChangeRequest,
  showsPartialCheckbox,
  type StatusChangeTarget,
} from "@/lib/subsidy-status-request";

// Status dialog rules (spec 9.3, review T1): the partial checkbox invalidates
// the preview, filing needs its own confirmation per preview, and execution
// needs a preview for exactly the current inputs.

const linkedTarget = (status: StatusChangeTarget["status"]): StatusChangeTarget => ({
  item: { id: "item", status: "approved", version: 5, ledger_mode: "linked" },
  status,
});
const legacyTarget: StatusChangeTarget = {
  item: { id: "item", status: "receipt_received", version: 5, ledger_mode: "legacy_virtual" },
  status: "receipt_submitted",
};

function result(patch: Partial<SubsidyStatusResult> = {}): SubsidyStatusResult {
  return {
    schema_version: 1, id: "item", ledger_mode: "linked", from: "approved", to: "receipt_received",
    version: 5, class: "allow", can_execute: true, dry_run: true, idempotent: false, reason_required: false,
    effective_approved_amount: 10000,
    effects: {
      transactions: "unchanged", amount_fields: "preserved", receipt_fields: "preserved",
      filing_locked_before: false, filing_locked_after: false, legacy_ledger_may_change: false, filing_snapshot: "none",
    },
    warnings: [], blockers: [],
    ...patch,
  } as SubsidyStatusResult;
}

describe("status change request", () => {
  it("sends the partial acknowledgement only for linked receipt-stage targets", () => {
    expect(acceptsPartialAcknowledgement(linkedTarget("receipt_received"))).toBe(true);
    expect(acceptsPartialAcknowledgement(linkedTarget("receipt_submitted"))).toBe(true);
    expect(acceptsPartialAcknowledgement(linkedTarget("unexecuted"))).toBe(false);
    expect(acceptsPartialAcknowledgement(legacyTarget)).toBe(false);
    expect(makeStatusChangeRequest(linkedTarget("receipt_received"), "", "", true)).toMatchObject({ partialPurchaseConfirmed: true });
    expect(makeStatusChangeRequest(legacyTarget, "", "", true)).not.toHaveProperty("partialPurchaseConfirmed");
    expect(makeStatusChangeRequest(linkedTarget("unexecuted"), "", "", true)).not.toHaveProperty("partialPurchaseConfirmed");
  });

  it("trims the reason and keeps only a valid approved amount", () => {
    const request = makeStatusChangeRequest(linkedTarget("approved"), "  理由  ", "1200");
    expect(request).toEqual({ id: "item", expectedFrom: "approved", expectedVersion: 5, to: "approved", reason: "理由", approvedAmount: 1200 });
    expect(makeStatusChangeRequest(linkedTarget("approved"), "   ", "-1")).toEqual({
      id: "item", expectedFrom: "approved", expectedVersion: 5, to: "approved",
    });
    expect(makeStatusChangeRequest(linkedTarget("approved"), "", "0")).toMatchObject({ approvedAmount: 0 });
  });

  it("treats a toggled acknowledgement as a different request", () => {
    const target = linkedTarget("receipt_received");
    const without = makeStatusChangeRequest(target, "", "", false);
    const withAck = makeStatusChangeRequest(target, "", "", true);
    expect(sameStatusChangeRequest(without, makeStatusChangeRequest(target, "", "", false))).toBe(true);
    expect(sameStatusChangeRequest(without, withAck)).toBe(false);
  });

  it("shows the partial checkbox once requested and only where the RPC accepts it", () => {
    const target = linkedTarget("receipt_received");
    expect(showsPartialCheckbox(target, false, null)).toBe(false);
    expect(showsPartialCheckbox(target, false, result({
      linked: { purchase_link_count: 1, confirmed_count: 1, confirmed_total: 9000, pending_count: 0, invalid_count: 0,
        rejected_count: 0, requested_amount: 12000, approved_amount: 10000, partial_purchase: true,
        partial_acknowledgement_required: true, grant_link_count: 0, filing_count: 0, next_filing_no: 1 },
    }))).toBe(true);
    expect(showsPartialCheckbox(target, false, result({
      blockers: [{ code: "subsidy_purchase_partial_confirmation_required", field: "partial_purchase_confirmed" }],
    }))).toBe(true);
    // Once prompted it stays visible even after the preview was invalidated.
    expect(showsPartialCheckbox(target, true, null)).toBe(true);
    expect(showsPartialCheckbox(legacyTarget, true, null)).toBe(false);
  });
});

describe("status change execution gate", () => {
  const target = linkedTarget("receipt_received");
  const base = {
    preview: result(),
    previewRequest: makeStatusChangeRequest(target, "", "", true),
    currentRequest: makeStatusChangeRequest(target, "", "", true),
    reason: "", approvedAmount: "", filingConfirmed: false, pending: false,
  };

  it("allows execution for a fresh executable preview of the current inputs", () => {
    expect(canExecuteStatusChange(base)).toBe(true);
  });

  it("is invalidated by toggling the partial checkbox after the preview", () => {
    expect(canExecuteStatusChange({ ...base, currentRequest: makeStatusChangeRequest(target, "", "", false) })).toBe(false);
  });

  it("refuses without a preview, while pending, or for a blocked preview", () => {
    expect(canExecuteStatusChange({ ...base, preview: null })).toBe(false);
    expect(canExecuteStatusChange({ ...base, previewRequest: null })).toBe(false);
    expect(canExecuteStatusChange({ ...base, pending: true })).toBe(false);
    expect(canExecuteStatusChange({ ...base, preview: result({ can_execute: false }) })).toBe(false);
  });

  it("needs the filing confirmation whenever the preview creates a snapshot", () => {
    const filing = result({ effects: { ...result().effects, filing_snapshot: "created" } });
    expect(canExecuteStatusChange({ ...base, preview: filing })).toBe(false);
    expect(canExecuteStatusChange({ ...base, preview: filing, filingConfirmed: true })).toBe(true);
  });

  it("needs a reason and an approved amount when the preview asks for them", () => {
    const reasonTarget = linkedTarget("approved");
    const reasonRequest = makeStatusChangeRequest(reasonTarget, "理由", "");
    expect(canExecuteStatusChange({
      ...base, preview: result({ reason_required: true }), previewRequest: reasonRequest, currentRequest: reasonRequest, reason: "理由",
    })).toBe(true);
    const blankRequest = makeStatusChangeRequest(reasonTarget, " ", "");
    expect(canExecuteStatusChange({
      ...base, preview: result({ reason_required: true }), previewRequest: blankRequest, currentRequest: blankRequest, reason: " ",
    })).toBe(false);
    expect(canExecuteStatusChange({
      ...base, preview: result({ blockers: [{ code: "subsidy_approved_amount_required", field: "approved_amount" }] }),
    })).toBe(false);
    expect(canExecuteStatusChange({ ...base, approvedAmount: "1.5" })).toBe(false);
  });
});
