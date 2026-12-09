import { describe, expect, it } from "vitest";
import {
  GRANT_COMPLETE_EXISTING_MESSAGE,
  GRANT_CREATE_NUMBER_TAKEN_MESSAGE,
  GRANT_CREATE_UNCERTAIN_MESSAGE,
  GRANT_NO_EXPECTED_MESSAGE,
  GRANT_VOID_ACKNOWLEDGEMENT,
  anyGrantCompletion,
  canCompleteWithExistingGrants,
  canExecuteGrantPreview,
  canSendGrantCreate,
  changeGrantGroup,
  classifyGrantFailure,
  confirmSubsidyGrantSchema,
  confirmationTargetFromFetch,
  createSubsidyGrantSchema,
  decodeGrantResult,
  emptyGrantDraft,
  evaluateGrantDraft,
  grantBlockerMessage,
  grantCandidatesForGroup,
  grantCreateFailureOutcome,
  grantConfirmDefiniteFailureMessage,
  grantCreateKey,
  grantDataIsStale,
  grantEntryLabel,
  grantErrorKey,
  grantErrorMessage,
  grantExpectedItems,
  grantPreviewKey,
  grantWalletChoices,
  grantWalletLabel,
  grantWarningMessage,
  initialGrantCompletions,
  itemGrantBadges,
  parseGrantYen,
  previewNeedsOverpaymentAcknowledgement,
  replacementGrantDraft,
  resultVersionsAreUsable,
  shouldDiscardGrantEvidence,
  setGrantCompletion,
  toggleGrantRow,
  uniqueGrantWarnings,
  voidSubsidyGrantSchema,
  type GrantCandidate,
  type GrantHistoryEntry,
  type GrantResult,
  type ItemGrantSummary,
} from "@/lib/subsidy-grant";

const TX = "11111111-1111-4111-8111-111111111111";
const ITEM_A = "22222222-2222-4222-8222-222222222222";
const ITEM_B = "33333333-3333-4333-8333-333333333333";
const ITEM_C = "44444444-4444-4444-8444-444444444444";
const GROUP = "55555555-5555-4555-8555-555555555555";
const OTHER_GROUP = "66666666-6666-4666-8666-666666666666";
const WALLET = "77777777-7777-4777-8777-777777777777";
const OPERATION = "88888888-8888-4888-8888-888888888888";

function result(overrides: Partial<GrantResult> = {}): GrantResult {
  return {
    schema_version: 1, operation: "confirm_subsidy_grant", transaction_id: TX, transaction_version: 2,
    approval_status: "received", dry_run: true, applied: false, noop: false, replayed: false, operation_id: null,
    items: [{ id: ITEM_A, status: "receipt_submitted", version: 8, received_total: 12000, pending_grant_total: 0, correction_in_progress: true, club_burden: 0 }],
    warnings: [], blockers: [], can_execute: true, reason_required: false, old_receipt_url: null, new_receipt_url: null,
    ...overrides,
  };
}

const candidates: GrantCandidate[] = [
  { id: ITEM_A, name: "測定器", status: "receipt_submitted", version: 7, accounting_group_id: GROUP, applicant_name: "A", requested_amount: 15000, approved_amount: 10000, fiscal_year_id: 2026 },
  { id: ITEM_B, name: "工具", status: "receipt_submitted", version: 3, accounting_group_id: GROUP, applicant_name: "B", requested_amount: 8000, approved_amount: 6000, fiscal_year_id: 2026 },
  { id: ITEM_C, name: "別班", status: "receipt_submitted", version: 1, accounting_group_id: OTHER_GROUP, applicant_name: "C", requested_amount: 5000, approved_amount: 5000, fiscal_year_id: 2026 },
];

function entry(overrides: Partial<GrantHistoryEntry> = {}): GrantHistoryEntry {
  return {
    transactionId: TX, version: 1, date: "2026-12-08", amount: 12000, description: "支援課入金", remarks: null,
    approvalStatus: "pending", state: "pending", rejectedReason: null, accountingGroupId: GROUP,
    walletId: WALLET, walletName: "口座", walletActive: true, createdByName: "会計", approvedByName: null, approvedAt: null,
    receiptUrl: null,
    allocations: [
      { itemId: ITEM_A, name: "測定器", status: "receipt_submitted", version: 7, allocatedAmount: 8000 },
      { itemId: ITEM_B, name: "工具", status: "receipt_submitted", version: 3, allocatedAmount: 4000 },
    ],
    ...overrides,
  };
}

function summary(overrides: Partial<ItemGrantSummary> = {}): ItemGrantSummary {
  return {
    available: true, receivedTotal: 0, pendingTotal: 0, confirmedCount: 0, pendingCount: 0,
    historicalLinkCount: 0, correctionInProgress: false, history: [], ...overrides,
  };
}

describe("grant result decoder", () => {
  it("accepts a dry-run that matches the request", () => {
    expect(decodeGrantResult(result(), { operation: "confirm_subsidy_grant", transactionId: TX, dryRun: true })).not.toBeNull();
  });

  it("rejects unknown schema versions, unknown warnings, extra keys and unsafe amounts", () => {
    const expected = { operation: "confirm_subsidy_grant" as const, transactionId: TX, dryRun: true };
    expect(decodeGrantResult({ ...result(), schema_version: 2 }, expected)).toBeNull();
    expect(decodeGrantResult({ ...result(), warnings: ["grant_expected_amount"] }, expected)).toBeNull();
    expect(decodeGrantResult({ ...result(), expected_grant: 10000 }, expected)).toBeNull();
    expect(decodeGrantResult({ ...result(), items: [{ ...result().items[0], received_total: 2 ** 53 }] }, expected)).toBeNull();
    expect(decodeGrantResult({ ...result(), items: [{ ...result().items[0], received_total: 1.5 }] }, expected)).toBeNull();
    expect(decodeGrantResult(null, expected)).toBeNull();
  });

  it("rejects results of another operation, transaction or mode, and inconsistent applied shapes", () => {
    expect(decodeGrantResult(result(), { operation: "cancel_subsidy_grant", transactionId: TX, dryRun: true })).toBeNull();
    expect(decodeGrantResult(result(), { operation: "confirm_subsidy_grant", transactionId: ITEM_A, dryRun: true })).toBeNull();
    expect(decodeGrantResult(result(), { operation: "confirm_subsidy_grant", transactionId: TX, dryRun: false })).toBeNull();
    expect(decodeGrantResult(result({ dry_run: false, applied: true, operation_id: null }), { operation: "confirm_subsidy_grant", transactionId: TX, dryRun: false })).toBeNull();
    expect(decodeGrantResult(result({ dry_run: false, applied: true, operation_id: OPERATION }), { operation: "confirm_subsidy_grant", transactionId: TX, dryRun: false })).not.toBeNull();
  });

  it("requires null transaction fields for complete-existing", () => {
    const complete = result({ operation: "complete_subsidy_grant_items", transaction_id: null, transaction_version: null, approval_status: null });
    expect(decodeGrantResult(complete, { operation: "complete_subsidy_grant_items", transactionId: null, dryRun: true })).not.toBeNull();
    expect(decodeGrantResult({ ...complete, transaction_version: 3 }, { operation: "complete_subsidy_grant_items", transactionId: null, dryRun: true })).toBeNull();
  });

  it("never treats replayed or dry-run versions as mutation expectations", () => {
    expect(resultVersionsAreUsable(result())).toBe(false);
    expect(resultVersionsAreUsable(result({ dry_run: false, applied: true, operation_id: OPERATION, replayed: true }))).toBe(false);
    expect(resultVersionsAreUsable(result({ dry_run: false, applied: true, operation_id: OPERATION }))).toBe(true);
  });
});

describe("7b N3 stale overpayment acknowledgement", () => {
  it("requests a fresh confirmation only for invalid_input after overpayment was acknowledged", () => {
    expect(grantConfirmDefiniteFailureMessage("subsidy_invalid_input", { overpayment_confirmed: true }))
      .toBe("確認内容が変わりました。確認し直してください");
    expect(grantConfirmDefiniteFailureMessage("subsidy_invalid_input", { overpayment_confirmed: false })).toBeUndefined();
    expect(grantConfirmDefiniteFailureMessage("subsidy_grant_conflict", { overpayment_confirmed: true })).toBeUndefined();
  });
});

describe("7b N5 grant evidence cleanup", () => {
  it.each([
    ["an uploaded path after definite failure", { pathExists: true, registered: false, uncertain: false }, true],
    ["a missing path", { pathExists: false, registered: false, uncertain: false }, false],
    ["a registered receipt", { pathExists: true, registered: true, uncertain: false }, false],
    ["an uncertain create outcome", { pathExists: true, registered: false, uncertain: true }, false],
  ] as const)("returns the cleanup decision for %s", (_case, input, expected) => {
    expect(shouldDiscardGrantEvidence(input)).toBe(expected);
  });
});

describe("request schemas", () => {
  const createInput = {
    transaction_id: TX,
    grant: { date: "2026-12-08", amount: 12000, accounting_group_id: GROUP, financial_account_id: WALLET, description: "支援課入金", receipt_url: null, remarks: null, reason: null },
    allocations: [{ subsidy_item_id: ITEM_A, allocated_amount: 8000 }, { subsidy_item_id: ITEM_B, allocated_amount: 4000 }],
    expected_items: [{ id: ITEM_A, status: "receipt_submitted" as const, version: 7 }, { id: ITEM_B, status: "receipt_submitted" as const, version: 3 }],
  };

  it("accepts an exact allocation and refuses a mismatch, decimals, zero, overflow and duplicates", () => {
    expect(createSubsidyGrantSchema.safeParse(createInput).success).toBe(true);
    expect(createSubsidyGrantSchema.safeParse({ ...createInput, grant: { ...createInput.grant, amount: 12001 } }).success).toBe(false);
    const allocation = (amount: number) => ({ ...createInput, allocations: [{ subsidy_item_id: ITEM_A, allocated_amount: amount }], expected_items: [createInput.expected_items[0]], grant: { ...createInput.grant, amount } });
    expect(createSubsidyGrantSchema.safeParse(allocation(0)).success).toBe(false);
    expect(createSubsidyGrantSchema.safeParse(allocation(1.5)).success).toBe(false);
    expect(createSubsidyGrantSchema.safeParse(allocation(2_147_483_648)).success).toBe(false);
    expect(createSubsidyGrantSchema.safeParse(allocation(2_147_483_647)).success).toBe(true);
    expect(createSubsidyGrantSchema.safeParse({ ...createInput, allocations: [createInput.allocations[0], createInput.allocations[0]] }).success).toBe(false);
  });

  it("requires a wallet and refuses purchase-only fields, remote URLs and a mismatched expected set", () => {
    expect(createSubsidyGrantSchema.safeParse({ ...createInput, grant: { ...createInput.grant, financial_account_id: null } }).success).toBe(false);
    expect(createSubsidyGrantSchema.safeParse({ ...createInput, allocations: [{ ...createInput.allocations[0], actual_quantity: 1 }, createInput.allocations[1]] }).success).toBe(false);
    expect(createSubsidyGrantSchema.safeParse({ ...createInput, grant: { ...createInput.grant, receipt_url: "https://example.com/r.pdf" } }).success).toBe(false);
    expect(createSubsidyGrantSchema.safeParse({ ...createInput, expected_items: [createInput.expected_items[0]] }).success).toBe(false);
  });

  it("requires an explicit boolean per completion and the void acknowledgement as a boolean", () => {
    const confirm = { transaction_id: TX, expected_tx_version: 1, item_completions: [{ subsidy_item_id: ITEM_A, complete: false }], expected_items: [{ id: ITEM_A, status: "receipt_submitted" as const, version: 7 }], reason: null, overpayment_confirmed: false, dry_run: true };
    expect(confirmSubsidyGrantSchema.safeParse(confirm).success).toBe(true);
    expect(confirmSubsidyGrantSchema.safeParse({ ...confirm, item_completions: [{ subsidy_item_id: ITEM_A, complete: null }] }).success).toBe(false);
    expect(confirmSubsidyGrantSchema.safeParse({ ...confirm, item_completions: [{ subsidy_item_id: ITEM_B, complete: true }] }).success).toBe(false);
    const voidInput = { transaction_id: TX, expected_tx_version: 2, expected_items: confirm.expected_items, reason: "重複登録", recording_error_confirmed: true, dry_run: true };
    expect(voidSubsidyGrantSchema.safeParse(voidInput).success).toBe(true);
    expect(voidSubsidyGrantSchema.safeParse({ ...voidInput, reason: "  " }).success).toBe(false);
  });
});

describe("errors and messages", () => {
  it("maps only keys whose SQLSTATE matches the contract", () => {
    expect(grantErrorKey({ code: "55000", message: "subsidy_grant_conflict" })).toBe("subsidy_grant_conflict");
    expect(grantErrorKey({ code: "22023", message: "subsidy_grant_conflict" })).toBe("unknown");
    expect(grantErrorKey({ code: "42501", message: "subsidy_pending_grant_requires_cancel" })).toBe("subsidy_pending_grant_requires_cancel");
    expect(grantErrorKey({ code: "40P01", message: "deadlock" })).toBe("concurrency");
    expect(grantErrorKey({ code: "23514", message: "x" })).toBe("invariant");
    expect(grantErrorKey(null)).toBe("unknown");
    expect(grantErrorMessage("subsidy_grant_allocation_mismatch")).toBe("入金額と品目ごとの内訳合計を一致させてください");
    expect(grantErrorMessage("subsidy_linked_feature_disabled")).toBe("支援課入金の新規登録は現在利用できません");
    expect(grantBlockerMessage("subsidy_grant_pending_completion_blocked")).toBe("この品目には未確認の入金があります");
    expect(grantBlockerMessage("something_new")).toContain("条件を満たしていません");
  });

  it("states the fixed Japanese texts of the spec", () => {
    expect(GRANT_NO_EXPECTED_MESSAGE).toBe("受領見込みは自動計算しません。支援課から確定した金額を入金として登録してください");
    expect(GRANT_COMPLETE_EXISTING_MESSAGE).toBe("記録済みの入金で受領を完了します。新しい入金は登録しません。");
    expect(GRANT_VOID_ACKNOWLEDGEMENT).toBe("これは実際の返金ではなく、入金記録の誤りの訂正です。出納帳・予算・財布の受領額からこの記録が除かれます。");
    expect(grantWarningMessage("grant_zero_additional_payment")).toBe(GRANT_COMPLETE_EXISTING_MESSAGE);
    expect(uniqueGrantWarnings(["grant_over_approved_amount", "grant_over_approved_amount", "grant_past_year_change"])).toEqual(["grant_over_approved_amount", "grant_past_year_change"]);
  });

  it("refreshes on conflict without retrying, blocks on uncertainty, shows the rest", () => {
    expect(classifyGrantFailure({ errorKey: "subsidy_grant_conflict" })).toBe("refresh");
    expect(classifyGrantFailure({ errorKey: "concurrency" })).toBe("refresh");
    expect(classifyGrantFailure({ errorKey: "unknown", uncertain: true })).toBe("uncertain");
    expect(classifyGrantFailure({ errorKey: "subsidy_reason_required" })).toBe("show");
  });
});

describe("registration draft (Q4 = C)", () => {
  it("never prefills an amount: a selected row starts empty and the draft has no expected-grant field", () => {
    const draft = toggleGrantRow({ ...emptyGrantDraft(WALLET, "2026-12-08"), groupId: GROUP }, candidates, ITEM_A);
    expect(draft.rows).toEqual([{ itemId: ITEM_A, amount: "" }]);
    expect(draft.amount).toBe("");
    expect(Object.keys(draft)).not.toContain("expected");
    expect(JSON.stringify(draft)).not.toContain("10000");
  });

  it("selects only same-group items, allows different applicants and clears allocations on a group change", () => {
    expect(grantCandidatesForGroup(candidates, GROUP).map((item) => item.id)).toEqual([ITEM_A, ITEM_B]);
    let draft = { ...emptyGrantDraft(WALLET, "2026-12-08"), groupId: GROUP };
    draft = toggleGrantRow(toggleGrantRow(draft, candidates, ITEM_A), candidates, ITEM_B);
    expect(toggleGrantRow(draft, candidates, ITEM_C)).toBe(draft);
    expect(draft.rows).toHaveLength(2);
    expect(changeGrantGroup(draft, OTHER_GROUP).rows).toEqual([]);
    expect(changeGrantGroup(draft, GROUP)).toBe(draft);
    expect(toggleGrantRow(draft, candidates, ITEM_A).rows.map((row) => row.itemId)).toEqual([ITEM_B]);
  });

  it("builds the exact RPC input with expected item states, or reports every problem", () => {
    const draft = { ...emptyGrantDraft(WALLET, "2026-12-08"), groupId: GROUP, amount: "12000",
      rows: [{ itemId: ITEM_A, amount: "8000" }, { itemId: ITEM_B, amount: "4000" }] };
    const ok = evaluateGrantDraft(draft, candidates, null);
    expect(ok.ok).toBe(true);
    if (ok.ok) {
      expect(ok.input.expected_items).toEqual([{ id: ITEM_A, status: "receipt_submitted", version: 7 }, { id: ITEM_B, status: "receipt_submitted", version: 3 }]);
      expect(ok.input.grant).toMatchObject({ amount: 12000, financial_account_id: WALLET, description: "支援課入金", receipt_url: null });
      expect(createSubsidyGrantSchema.safeParse({ transaction_id: TX, ...ok.input }).success).toBe(true);
    }
    const mismatch = evaluateGrantDraft({ ...draft, amount: "12500" }, candidates, null);
    expect(mismatch).toMatchObject({ ok: false, problems: ["allocation_mismatch"], total: 12000 });
    const broken = evaluateGrantDraft({ ...draft, walletId: "", rows: [{ itemId: ITEM_A, amount: "0" }] }, candidates, null);
    expect(broken.ok).toBe(false);
    if (!broken.ok) expect(broken.problems).toEqual(expect.arrayContaining(["allocation_invalid", "wallet_required"]));
    const stale = evaluateGrantDraft(draft, candidates.slice(1), null);
    expect(stale.ok ? [] : stale.problems).toContain("candidate_missing");
  });

  it("bounds yen input to positive integers within the transaction limit", () => {
    expect(parseGrantYen("1")).toBe(1);
    expect(parseGrantYen("2147483647")).toBe(2147483647);
    for (const value of ["0", "-1", "1.5", "1e3", "", " ", "2147483648", "１０"]) expect(parseGrantYen(value)).toBeNull();
  });

  it("preselects exactly one active bank account and orders banks first", () => {
    const bank = { id: WALLET, name: "銀行口座", type: "bank", is_active: true };
    const cash = { id: GROUP, name: "現金", type: "cash", is_active: true };
    const inactive = { id: TX, name: "旧口座", type: "bank", is_active: false };
    expect(grantWalletChoices([cash, bank, inactive])).toEqual({ options: [bank, cash], defaultId: WALLET });
    expect(grantWalletChoices([bank, { ...bank, id: ITEM_A }]).defaultId).toBe("");
    expect(grantWalletChoices([cash]).defaultId).toBe("");
  });
});

describe("create idempotency", () => {
  const input = {
    grant: { date: "2026-12-08", amount: 12000, accounting_group_id: GROUP, financial_account_id: WALLET, description: "支援課入金", receipt_url: null, remarks: null, reason: null },
    allocations: [{ subsidy_item_id: ITEM_B, allocated_amount: 4000 }, { subsidy_item_id: ITEM_A, allocated_amount: 8000 }],
    expected_items: [{ id: ITEM_A, status: "receipt_submitted" as const, version: 7 }, { id: ITEM_B, status: "receipt_submitted" as const, version: 3 }],
  };

  it("keys the business payload like the DB replay record, ignoring expected versions and order", () => {
    const refreshed = { ...input, expected_items: input.expected_items.map((item) => ({ ...item, version: item.version + 1 })), allocations: [...input.allocations].reverse() };
    expect(grantCreateKey(refreshed)).toBe(grantCreateKey(input));
    expect(grantCreateKey({ ...input, grant: { ...input.grant, amount: 12001 } })).not.toBe(grantCreateKey(input));
  });

  it("reuses the UUID only for the same payload after an uncertain outcome", () => {
    const key = grantCreateKey(input);
    expect(canSendGrantCreate({ transactionId: TX, uncertainKey: null }, key)).toBe(true);
    expect(canSendGrantCreate({ transactionId: TX, uncertainKey: key }, key)).toBe(true);
    expect(canSendGrantCreate({ transactionId: TX, uncertainKey: key }, grantCreateKey({ ...input, grant: { ...input.grant, remarks: "変更" } }))).toBe(false);
  });

  it("copies a cancelled grant into a replacement draft without carrying its identity", () => {
    const draft = replacementGrantDraft(entry({ state: "cancelled", remarks: "誤り" }), WALLET);
    expect(draft).toMatchObject({ groupId: GROUP, amount: "12000", walletId: WALLET, remarks: "誤り", reason: "" });
    expect(draft.rows).toEqual([{ itemId: ITEM_A, amount: "8000" }, { itemId: ITEM_B, amount: "4000" }]);
    expect(JSON.stringify(draft)).not.toContain(TX);
    expect(replacementGrantDraft(entry({ walletActive: false, walletId: GROUP }), WALLET).walletId).toBe(WALLET);
  });
});

describe("confirmation preview discipline", () => {
  const base = { transaction_id: TX, expected_tx_version: 1, item_completions: initialGrantCompletions(entry()),
    expected_items: grantExpectedItems(entry()), reason: null as string | null, overpayment_confirmed: false };

  it("starts every per-item completion unchecked; nothing completes implicitly", () => {
    expect(initialGrantCompletions(entry())).toEqual([{ subsidy_item_id: ITEM_A, complete: false }, { subsidy_item_id: ITEM_B, complete: false }]);
    expect(anyGrantCompletion(base.item_completions)).toBe(false);
    expect(setGrantCompletion(base.item_completions, ITEM_B, true)).toEqual([{ subsidy_item_id: ITEM_A, complete: false }, { subsidy_item_id: ITEM_B, complete: true }]);
  });

  it("invalidates the preview for every mutable input", () => {
    const key = grantPreviewKey(base);
    expect(grantPreviewKey({ ...base, dry_run: true })).toBe(key);
    const variants = [
      { ...base, item_completions: setGrantCompletion(base.item_completions, ITEM_A, true) },
      { ...base, reason: "不足" },
      { ...base, overpayment_confirmed: true },
      { ...base, expected_tx_version: 2 },
      { ...base, expected_items: base.expected_items?.map((item) => ({ ...item, version: item.version + 1 })) },
    ];
    for (const variant of variants) expect(grantPreviewKey(variant)).not.toBe(key);
    expect(grantPreviewKey({ ...base, reason: "  不足 " })).toBe(grantPreviewKey({ ...base, reason: "不足" }));
  });

  it("executes only a fresh executable preview of the same inputs, with reason and acknowledgement", () => {
    const preview = result();
    const gate = { preview, previewKey: "k", currentKey: "k", pending: false, uncertain: false, reason: "" };
    expect(canExecuteGrantPreview(gate)).toBe(true);
    expect(canExecuteGrantPreview({ ...gate, currentKey: "other" })).toBe(false);
    expect(canExecuteGrantPreview({ ...gate, pending: true })).toBe(false);
    expect(canExecuteGrantPreview({ ...gate, uncertain: true })).toBe(false);
    expect(canExecuteGrantPreview({ ...gate, preview: result({ can_execute: false, blockers: [{ code: "subsidy_reason_required", field: "reason", subsidy_item_id: ITEM_A }] }) })).toBe(false);
    expect(canExecuteGrantPreview({ ...gate, preview: result({ reason_required: true }) })).toBe(false);
    expect(canExecuteGrantPreview({ ...gate, preview: result({ reason_required: true }), reason: "不足分は支援課の判断" })).toBe(true);
    expect(canExecuteGrantPreview({ ...gate, acknowledgementRequired: true, acknowledged: false })).toBe(false);
    expect(canExecuteGrantPreview({ ...gate, acknowledgementRequired: true, acknowledged: true })).toBe(true);
    expect(canExecuteGrantPreview({ ...gate, preview: null })).toBe(false);
  });

  it("asks for the overpayment acknowledgement only after the DB reported one", () => {
    expect(previewNeedsOverpaymentAcknowledgement(null)).toBe(false);
    expect(previewNeedsOverpaymentAcknowledgement(result())).toBe(false);
    expect(previewNeedsOverpaymentAcknowledgement(result({ warnings: ["grant_over_purchase_total"] }))).toBe(true);
    expect(previewNeedsOverpaymentAcknowledgement(result({ blockers: [{ code: "subsidy_grant_overpayment_confirmation_required", field: "overpayment_confirmed", subsidy_item_id: ITEM_A }] }))).toBe(true);
  });

  it("allows the creator to confirm: no client-side self-confirmation rule exists", () => {
    const own = entry({ createdByName: "会計" });
    expect(grantExpectedItems(own)).not.toBeNull();
  });

  it("disables actions when an allocated item is unreadable", () => {
    expect(grantExpectedItems(entry({ allocations: [{ itemId: ITEM_A, name: null, status: null, version: null, allocatedAmount: 12000 }] }))).toBeNull();
  });
});

describe("display state (spec 8.2)", () => {
  it("separates pending from received and never badges rejected history", () => {
    expect(itemGrantBadges(summary({ pendingCount: 1, pendingTotal: 5000 }), "receipt_submitted")).toEqual(["入金確認待ち"]);
    expect(itemGrantBadges(summary({ receivedTotal: 5000, confirmedCount: 1 }), "receipt_submitted")).toEqual(["修正中"]);
    expect(itemGrantBadges(summary({ receivedTotal: 5000, confirmedCount: 1 }), "paid")).toEqual([]);
    expect(itemGrantBadges(summary({ historicalLinkCount: 2 }), "receipt_submitted")).toEqual([]);
    expect(itemGrantBadges(summary({ available: false, pendingCount: 1 }), "receipt_submitted")).toEqual([]);
    expect(itemGrantBadges(null, "receipt_submitted")).toEqual([]);
  });

  it("labels history states, including the audited recording-error correction", () => {
    expect(grantEntryLabel("pending")).toBe("入金確認待ち");
    expect(grantEntryLabel("cancelled")).toBe("入金取消");
    expect(grantEntryLabel("voided")).toBe("確認取消");
  });

  it("offers complete-existing only with positive received money, no pending sibling and a filed item", () => {
    const item = { status: "receipt_submitted", filing_locked: true };
    const received = summary({ receivedTotal: 6000, confirmedCount: 1 });
    expect(canCompleteWithExistingGrants(received, item)).toBe(true);
    expect(canCompleteWithExistingGrants({ ...received, pendingCount: 1 }, item)).toBe(false);
    expect(canCompleteWithExistingGrants(summary(), item)).toBe(false);
    expect(canCompleteWithExistingGrants({ ...received, available: false }, item)).toBe(false);
    expect(canCompleteWithExistingGrants(received, { ...item, status: "paid" })).toBe(false);
    expect(canCompleteWithExistingGrants(received, { ...item, filing_locked: false })).toBe(false);
  });
});

describe("refresh after replay or change", () => {
  it("keeps actions disabled until a refreshed copy of the data arrives", () => {
    const before = { a: 1 };
    expect(grantDataIsStale(null, before)).toBe(false);
    expect(grantDataIsStale({ value: before }, before)).toBe(true);
    expect(grantDataIsStale({ value: before }, { a: 1 })).toBe(false);
    expect(grantDataIsStale({ value: null }, null)).toBe(true);
  });

  it("offers confirmation after a create only from a successful fresh read of a pending grant", () => {
    expect(confirmationTargetFromFetch({ error: "取得できません" })).toEqual({ error: "取得できません" });
    // A replay of a grant that was confirmed or cancelled meanwhile stays disabled.
    expect(confirmationTargetFromFetch({ entry: entry({ state: "received" }) })).toHaveProperty("error");
    expect(confirmationTargetFromFetch({ entry: entry({ state: "cancelled" }) })).toHaveProperty("error");
    expect(confirmationTargetFromFetch({ entry: entry() })).toEqual({ entry: entry() });
  });
});

describe("create failure handling (spec 8.3, 12)", () => {
  const fresh = { transactionId: TX, uncertainKey: null };
  const key = "payload-key";

  it("freezes a thrown send under the same UUID so a resend replays it", () => {
    const outcome = grantCreateFailureOutcome(fresh, key, { thrown: true });
    expect(outcome).toEqual({ attempt: { transactionId: TX, uncertainKey: key }, message: GRANT_CREATE_UNCERTAIN_MESSAGE, refresh: false });
    expect(canSendGrantCreate(outcome.attempt, key)).toBe(true);
    expect(canSendGrantCreate(outcome.attempt, "edited-payload")).toBe(false);
  });

  it("freezes an idempotency conflict instead of issuing a new UUID", () => {
    const outcome = grantCreateFailureOutcome(fresh, key, { thrown: false, error: "x", errorKey: "subsidy_grant_idempotency_conflict" });
    expect(outcome.attempt).toEqual({ transactionId: TX, uncertainKey: key });
    expect(outcome.message).toBe(GRANT_CREATE_NUMBER_TAKEN_MESSAGE);
    expect(outcome.refresh).toBe(false);
  });

  it("freezes an uncertain returned failure and keeps the UUID", () => {
    const outcome = grantCreateFailureOutcome(fresh, key, { thrown: false, error: "x", errorKey: "unknown", uncertain: true });
    expect(outcome.attempt).toEqual({ transactionId: TX, uncertainKey: key });
  });

  it("keeps a definite failure editable under the same UUID and refreshes only on a version conflict", () => {
    expect(grantCreateFailureOutcome(fresh, key, { thrown: false, error: "入金額と品目ごとの内訳合計を一致させてください", errorKey: "subsidy_grant_allocation_mismatch" }))
      .toEqual({ attempt: fresh, message: "入金額と品目ごとの内訳合計を一致させてください", refresh: false });
    const conflict = grantCreateFailureOutcome(fresh, key, { thrown: false, error: "更新", errorKey: "subsidy_grant_conflict" });
    expect(conflict).toMatchObject({ attempt: fresh, refresh: true });
  });
});

describe("wallet labels", () => {
  it("marks bank wallets without repeating 口座", () => {
    expect(grantWalletLabel({ name: "銀行口座", type: "bank" })).toBe("銀行口座");
    expect(grantWalletLabel({ name: "ゆうちょ", type: "bank" })).toBe("ゆうちょ（口座）");
    expect(grantWalletLabel({ name: "金庫", type: "cash" })).toBe("金庫");
  });
});
