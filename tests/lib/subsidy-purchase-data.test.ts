import { expect, it, vi } from "vitest";
import { readApplicantExpenseSubsidyItems, readEligibleManagerPurchaseItems, readEligiblePurchaseItems } from "@/lib/subsidy-purchase-data";
import { createSupabaseMock, hasFilter } from "../helpers/supabase-mock";

vi.mock("server-only", () => ({}));

const actor = "11111111-1111-4111-8111-111111111111";
const item = { id: "22222222-2222-4222-8222-222222222222", name: "測定器", status: "approved", version: 2,
  accounting_group_id: "33333333-3333-4333-8333-333333333333", requested_amount: 10000, approved_amount: 9000 };

function auth() {
  const db = createSupabaseMock(() => ({ data: [item] }));
  return { db, auth: { supabase: db.client, profileId: actor } as never };
}

it("limits applicant purchase options to the actor and the current fiscal year", async () => {
  const { db, auth: context } = auth();
  await readEligiblePurchaseItems(context);
  expect(db.calls[0].filters).toContainEqual({ method: "eq", args: ["fiscal_years.is_current", true] });
  expect(hasFilter(db.calls[0], "eq", "applicant_id")).toBe(true);
  expect(db.calls[0].filters).toContainEqual({ method: "eq", args: ["applicant_id", actor] });
});

const LINKABLE_STATUSES = ["pending", "accounting_received", "application_in_progress", "approved"];

it("lists applicant purchase options for the pre-approval statuses as well as approved (#215)", async () => {
  const { db, auth: context } = auth();
  await readEligiblePurchaseItems(context);
  const query = db.calls[0];
  expect(query.filters).toContainEqual({ method: "in", args: ["status", LINKABLE_STATUSES] });
  expect(hasFilter(query, "eq", "status")).toBe(false);
  expect(query.filters).toContainEqual({ method: "eq", args: ["ledger_mode", "linked"] });
  expect(query.filters).toContainEqual({ method: "eq", args: ["filing_locked", false] });
  expect(query.filters).toContainEqual({ method: "is", args: ["deleted_at", null] });
});

it("allows manager-context options across applicants while retaining eligibility filters", async () => {
  const { db, auth: context } = auth();
  await readEligibleManagerPurchaseItems(context);
  const query = db.calls[0];
  expect(hasFilter(query, "eq", "applicant_id")).toBe(false);
  // 会計/admin may still handle past-year items, so no fiscal-year filter here.
  expect(hasFilter(query, "eq", "fiscal_years.is_current")).toBe(false);
  expect(query.filters).toContainEqual({ method: "eq", args: ["ledger_mode", "linked"] });
  expect(query.filters).toContainEqual({ method: "in", args: ["status", LINKABLE_STATUSES] });
  expect(hasFilter(query, "eq", "status")).toBe(false);
  expect(query.filters).toContainEqual({ method: "eq", args: ["filing_locked", false] });
  expect(query.filters).toContainEqual({ method: "is", args: ["deleted_at", null] });
});

it("strips the fiscal-year embed from eligible items", async () => {
  const db = createSupabaseMock(() => ({ data: [{ ...item, fiscal_years: { is_current: true } }] }));
  const [row] = await readEligiblePurchaseItems({ supabase: db.client, profileId: actor } as never);
  expect(row).toEqual(item);
});

it("reads only the actor's own, non-deleted, current-year, in-progress items for the checklist", async () => {
  const rows = [
    { ...item, ledger_mode: "linked", filing_locked: false, fiscal_years: { is_current: true } },
    { ...item, id: "orphan", accounting_group_id: null, ledger_mode: "linked", filing_locked: false, fiscal_years: { is_current: true } },
  ];
  const db = createSupabaseMock(() => ({ data: rows }));
  const result = await readApplicantExpenseSubsidyItems({ supabase: db.client, profileId: actor } as never);
  const filters = db.calls[0].filters;
  expect(filters).toContainEqual({ method: "eq", args: ["applicant_id", actor] });
  expect(filters).toContainEqual({ method: "is", args: ["deleted_at", null] });
  expect(filters).toContainEqual({ method: "eq", args: ["fiscal_years.is_current", true] });
  expect(filters).toContainEqual({ method: "in", args: ["status", ["pending", "accounting_received", "application_in_progress", "approved", "receipt_received", "receipt_submitted"]] });
  expect(hasFilter(db.calls[0], "eq", "status")).toBe(false);
  expect(result).toEqual([{ ...item, ledger_mode: "linked", filing_locked: false }]);
});

it("fails with a Japanese message when the checklist read errors", async () => {
  const db = createSupabaseMock(() => ({ data: null, error: { message: "boom" } }));
  await expect(readApplicantExpenseSubsidyItems({ supabase: db.client, profileId: actor } as never)).rejects.toThrow("支援金品目の取得に失敗しました");
});
