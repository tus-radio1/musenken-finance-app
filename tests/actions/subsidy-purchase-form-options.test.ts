import { beforeEach, describe, expect, it, vi } from "vitest";
import { resolveAuthWithRoles } from "@/lib/auth/context";
import { isSubsidyPurchaseEnabled } from "@/lib/system-config";
import {
  readApplicantExpenseSubsidyItems,
  readEligibleManagerPurchaseItems,
  readEligiblePurchaseItems,
} from "@/lib/subsidy-purchase-data";
import { fetchSubsidyPurchaseFormOptions } from "@/app/(authenticated)/subsidies/purchase-search-actions";

vi.mock("server-only", () => ({}));
vi.mock("@/lib/auth/context", () => ({ resolveAuthWithRoles: vi.fn() }));
vi.mock("@/lib/system-config", () => ({ isSubsidyPurchaseEnabled: vi.fn() }));
vi.mock("@/lib/report-error", () => ({ reportError: vi.fn() }));
vi.mock("@/lib/subsidy-purchase-data", () => ({
  readApplicantExpenseSubsidyItems: vi.fn(),
  readEligibleManagerPurchaseItems: vi.fn(),
  readEligiblePurchaseItems: vi.fn(),
  readPurchaseLinks: vi.fn(),
}));

const eligible = [{ id: "e" }] as never;
const checklist = [{ id: "c" }] as never;
const context = { supabase: {}, profileId: "p" };
const authAs = (access: Record<string, unknown>) => vi.mocked(resolveAuthWithRoles).mockResolvedValue({ ok: true, context, access } as never);

beforeEach(() => {
  vi.clearAllMocks();
  vi.mocked(isSubsidyPurchaseEnabled).mockResolvedValue(true);
  vi.mocked(readEligiblePurchaseItems).mockResolvedValue(eligible);
  vi.mocked(readApplicantExpenseSubsidyItems).mockResolvedValue(checklist);
  vi.mocked(readEligibleManagerPurchaseItems).mockResolvedValue(eligible);
});

describe("fetchSubsidyPurchaseFormOptions", () => {
  it("returns the eligible items and the applicant checklist for a member", async () => {
    authAs({ isTier7: false });
    expect(await fetchSubsidyPurchaseFormOptions()).toEqual({ enabled: true, items: eligible, expenseItems: checklist });
  });

  it("skips the checklist read for forms that never show it", async () => {
    authAs({ isTier7: false });
    expect(await fetchSubsidyPurchaseFormOptions(false, false)).toEqual({ enabled: true, items: eligible, expenseItems: [] });
    expect(readApplicantExpenseSubsidyItems).not.toHaveBeenCalled();
  });

  it("returns no checklist in the manager context", async () => {
    authAs({ isTier7: false, isAdmin: true, isAccounting: true });
    const result = await fetchSubsidyPurchaseFormOptions(true);
    if (!("enabled" in result)) return expect.unreachable("expected options");
    expect(result.expenseItems).toEqual([]);
    expect(readApplicantExpenseSubsidyItems).not.toHaveBeenCalled();
  });

  it("returns nothing while the flag is off or for Tier 7 and reads no items", async () => {
    authAs({ isTier7: false });
    vi.mocked(isSubsidyPurchaseEnabled).mockResolvedValue(false);
    expect(await fetchSubsidyPurchaseFormOptions()).toEqual({ enabled: false, items: [], expenseItems: [] });
    authAs({ isTier7: true });
    expect(await fetchSubsidyPurchaseFormOptions()).toEqual({ enabled: false, items: [], expenseItems: [] });
    expect(readApplicantExpenseSubsidyItems).not.toHaveBeenCalled();
  });

  it("returns a generic Japanese error when a read fails", async () => {
    authAs({ isTier7: false });
    vi.mocked(readApplicantExpenseSubsidyItems).mockRejectedValue(new Error("db detail"));
    expect(await fetchSubsidyPurchaseFormOptions()).toEqual({ error: "支援金品目の取得に失敗しました" });
  });
});
