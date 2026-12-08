import { beforeEach, describe, expect, it, vi } from "vitest";
import { revalidatePath } from "next/cache";
import { resolveAuthWithRoles } from "@/lib/auth/context";
import { buildRoleAccess } from "@/lib/roles/parse";
import { canCorrectLinkedPurchase } from "@/lib/roles/permissions";
import { isSubsidyPurchaseEnabled } from "@/lib/system-config";
import { readEligibleManagerPurchaseItems } from "@/lib/subsidy-purchase-data";
import { correctLinkedPurchaseAllocation } from "@/app/(authenticated)/subsidies/purchase-actions";
import { fetchCorrectionCandidates } from "@/app/(authenticated)/subsidies/correction-actions";
import {
  correctLinkedPurchaseAllocationSchema,
  correctionResultSchema,
  purchaseAllocationsSchema,
} from "@/lib/subsidy-purchase";
import { createSupabaseMock } from "../helpers/supabase-mock";

vi.mock("server-only", () => ({}));
vi.mock("next/cache", () => ({ revalidatePath: vi.fn() }));
vi.mock("@/lib/auth/context", () => ({ resolveAuthWithRoles: vi.fn() }));
vi.mock("@/lib/receipt-storage", () => ({ removeReplacedReceipt: vi.fn() }));
vi.mock("@/lib/system-config", () => ({ isSubsidyPurchaseEnabled: vi.fn() }));
vi.mock("@/lib/subsidy-purchase-data", () => ({ readEligibleManagerPurchaseItems: vi.fn() }));

const tx = "11111111-1111-4111-8111-111111111111";
const item = "22222222-2222-4222-8222-222222222222";
const other = "33333333-3333-4333-8333-333333333333";
const group = "44444444-4444-4444-8444-444444444444";
const actor = "55555555-5555-4555-8555-555555555555";
const expected = [{ id: item, status: "approved" as const, version: 2 }];
const input = { transaction_id: tx, expected_tx_version: 3, allocations: [], expected_items: expected, reason: "誤って紐付けたため", dry_run: true };

function result(overrides: Record<string, unknown> = {}) {
  return {
    schema_version: 1, operation: "correct_linked_purchase_allocation", transaction_id: tx, transaction_version: 4,
    approval_status: "refunded", items: [{ id: item, status: "approved", version: 3 }], noop: false, replayed: false,
    old_receipt_url: `${actor}/r.pdf`, new_receipt_url: `${actor}/r.pdf`, dry_run: true, applied: false, self_involved: true,
    preview: {
      allocations_before: [{ subsidy_item_id: item, allocated_amount: 12000, actual_quantity: null, actual_unit_price: null, purchase_note: null }],
      allocations_after: [], unallocated_before: 3000, unallocated_after: 15000,
      items: [{ id: item, status: "approved", confirmed_total_before: 12000, confirmed_total_after: 0, warnings: ["item_without_confirmed_purchase"] }],
    },
    ...overrides,
  };
}

let rpcResponse: { data?: unknown; error?: unknown } = {};
const db = createSupabaseMock((call) => {
  if (call.op === "rpc") return rpcResponse;
  if (call.table === "transactions") return { data: { accounting_group_id: group } };
  return {};
});

function signIn(roles: { admin?: boolean; tier7?: boolean; accounting?: boolean }) {
  vi.mocked(resolveAuthWithRoles).mockResolvedValue({
    ok: true,
    context: { supabase: db.client, userId: actor, profileId: actor },
    access: { ...buildRoleAccess([]), isAdmin: roles.admin ?? false, isTier7: roles.tier7 ?? false, hasAccountingRole: roles.accounting ?? false },
  } as unknown as Awaited<ReturnType<typeof resolveAuthWithRoles>>);
}

beforeEach(() => {
  vi.clearAllMocks();
  db.calls.length = 0;
  rpcResponse = { data: result() };
  signIn({ admin: true });
});

describe("correction input and result schemas", () => {
  it("accepts an empty set only for the correction", () => {
    expect(correctLinkedPurchaseAllocationSchema.safeParse(input).success).toBe(true);
    expect(purchaseAllocationsSchema.safeParse([]).success).toBe(false);
  });

  it("refuses a blank reason, duplicates and allocations outside the expected union", () => {
    expect(correctLinkedPurchaseAllocationSchema.safeParse({ ...input, reason: "  " }).success).toBe(false);
    const row = { subsidy_item_id: item, allocated_amount: 1000 };
    expect(correctLinkedPurchaseAllocationSchema.safeParse({ ...input, allocations: [row, row] }).success).toBe(false);
    expect(correctLinkedPurchaseAllocationSchema.safeParse({ ...input, allocations: [{ ...row, subsidy_item_id: other }] }).success).toBe(false);
    expect(correctLinkedPurchaseAllocationSchema.safeParse({ ...input, allocations: [row] }).success).toBe(true);
  });

  it("decodes the RPC result and fails closed on unknown fields or warnings", () => {
    expect(correctionResultSchema.safeParse(result()).success).toBe(true);
    expect(correctionResultSchema.safeParse({ ...result(), extra: true }).success).toBe(false);
    const preview = result().preview;
    expect(correctionResultSchema.safeParse(result({ preview: { ...preview, items: [{ ...preview.items[0], warnings: ["unknown"] }] } })).success).toBe(false);
  });
});

describe("correctLinkedPurchaseAllocation", () => {
  it("refuses 会計 without admin and Tier 7 before calling the RPC", async () => {
    signIn({ accounting: true });
    expect(await correctLinkedPurchaseAllocation(input)).toMatchObject({ errorKey: "subsidy_purchase_permission_denied" });
    signIn({ admin: true, tier7: true });
    expect(await correctLinkedPurchaseAllocation(input)).toMatchObject({ errorKey: "subsidy_purchase_permission_denied" });
    expect(db.calls).toHaveLength(0);
  });

  it("previews with the exact RPC arguments and does not revalidate", async () => {
    const response = await correctLinkedPurchaseAllocation(input);
    expect(response).toMatchObject({ success: true, data: { self_involved: true, dry_run: true } });
    expect(db.calls[0]).toMatchObject({ table: "correct_linked_purchase_allocation", op: "rpc", payload: {
      p_transaction_id: tx, p_expected_tx_version: 3, p_allocations: [], p_expected_items: expected,
      p_reason: "誤って紐付けたため", p_dry_run: true,
    } });
    expect(revalidatePath).not.toHaveBeenCalled();
  });

  it("revalidates the affected pages only after an applied, non-noop correction", async () => {
    rpcResponse = { data: result({ dry_run: false, applied: true }) };
    expect(await correctLinkedPurchaseAllocation({ ...input, dry_run: false })).toMatchObject({ success: true });
    expect(vi.mocked(revalidatePath).mock.calls.map((call) => call[0])).toEqual(["/applications", "/ledger", "/budget", "/subsidies", "/subsidies/manage", "/"]);
    vi.clearAllMocks();
    rpcResponse = { data: result({ dry_run: false, applied: false, noop: true }) };
    expect(await correctLinkedPurchaseAllocation({ ...input, dry_run: false })).toMatchObject({ success: true });
    expect(revalidatePath).not.toHaveBeenCalled();
  });

  it("maps stable errors and treats a malformed committed result as uncertain", async () => {
    rpcResponse = { error: { code: "55000", message: "subsidy_purchase_conflict" } };
    expect(await correctLinkedPurchaseAllocation(input)).toMatchObject({ errorKey: "subsidy_purchase_conflict" });
    rpcResponse = { error: { code: "42501", message: "subsidy_purchase_locked" } };
    expect(await correctLinkedPurchaseAllocation(input)).toMatchObject({ error: "提出済みまたは受領済みの購入内容は変更できません" });
    rpcResponse = { data: result({ transaction_id: other }) };
    expect(await correctLinkedPurchaseAllocation({ ...input, dry_run: false })).toMatchObject({ errorKey: "unknown", uncertain: true });
    expect(revalidatePath).not.toHaveBeenCalled();
  });

  it("rejects invalid input before the RPC", async () => {
    expect(await correctLinkedPurchaseAllocation({ ...input, reason: "" })).toMatchObject({ errorKey: "subsidy_invalid_input" });
    expect(db.calls).toHaveLength(0);
  });
});

describe("fetchCorrectionCandidates", () => {
  const eligible = (id: string, accountingGroup: string) => ({
    id, status: "approved" as const, version: 1, name: id, accounting_group_id: accountingGroup, requested_amount: 1000, approved_amount: 1000,
  });

  it("hides additions when the flag is off, without reading items", async () => {
    vi.mocked(isSubsidyPurchaseEnabled).mockResolvedValue(false);
    expect(await fetchCorrectionCandidates(tx)).toEqual({ addEnabled: false, items: [] });
    expect(readEligibleManagerPurchaseItems).not.toHaveBeenCalled();
  });

  it("offers only eligible items of the purchase's group when the flag is on", async () => {
    vi.mocked(isSubsidyPurchaseEnabled).mockResolvedValue(true);
    vi.mocked(readEligibleManagerPurchaseItems).mockResolvedValue([eligible(item, group), eligible(other, actor)]);
    expect(await fetchCorrectionCandidates(tx)).toEqual({ addEnabled: true, items: [eligible(item, group)] });
  });

  it("refuses non-admins and malformed ids", async () => {
    signIn({ accounting: true });
    expect(await fetchCorrectionCandidates(tx)).toHaveProperty("error");
    signIn({ admin: true });
    expect(await fetchCorrectionCandidates("not-a-uuid")).toHaveProperty("error");
    expect(isSubsidyPurchaseEnabled).not.toHaveBeenCalled();
  });
});

describe("canCorrectLinkedPurchase", () => {
  const refunded = { created_by: actor, approval_status: "refunded", transaction_kind: "expense", subsidy_link: { role: "purchase" } };
  const access = (overrides: Record<string, boolean>) => ({ ...buildRoleAccess([]), ...overrides });

  it("offers the correction to admins on refunded linked purchases, their own included (Q2 = B)", () => {
    expect(canCorrectLinkedPurchase(access({ isAdmin: true }), refunded)).toBe(true);
  });

  it("refuses 会計, Tier 7 admins, other states, grants and transfers", () => {
    expect(canCorrectLinkedPurchase(access({ hasAccountingRole: true }), refunded)).toBe(false);
    expect(canCorrectLinkedPurchase(access({ isAdmin: true, isTier7: true }), refunded)).toBe(false);
    expect(canCorrectLinkedPurchase(access({ isAdmin: true }), { ...refunded, approval_status: "approved" })).toBe(false);
    expect(canCorrectLinkedPurchase(access({ isAdmin: true }), { ...refunded, subsidy_link: { role: "grant" } })).toBe(false);
    expect(canCorrectLinkedPurchase(access({ isAdmin: true }), { ...refunded, transaction_kind: "transfer" })).toBe(false);
    expect(canCorrectLinkedPurchase(access({ isAdmin: true }), { ...refunded, subsidy_link: null })).toBe(false);
  });
});
