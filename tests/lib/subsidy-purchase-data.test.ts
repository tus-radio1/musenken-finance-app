import { expect, it, vi } from "vitest";
import { readEligibleManagerPurchaseItems, readEligiblePurchaseItems } from "@/lib/subsidy-purchase-data";
import { createSupabaseMock, hasFilter } from "../helpers/supabase-mock";

vi.mock("server-only", () => ({}));

const actor = "11111111-1111-4111-8111-111111111111";
const item = { id: "22222222-2222-4222-8222-222222222222", name: "測定器", status: "approved", version: 2,
  accounting_group_id: "33333333-3333-4333-8333-333333333333", requested_amount: 10000, approved_amount: 9000 };

function auth() {
  const db = createSupabaseMock(() => ({ data: [item] }));
  return { db, auth: { supabase: db.client, profileId: actor } as never };
}

it("limits applicant purchase options to the actor", async () => {
  const { db, auth: context } = auth();
  await readEligiblePurchaseItems(context);
  expect(hasFilter(db.calls[0], "eq", "applicant_id")).toBe(true);
  expect(db.calls[0].filters).toContainEqual({ method: "eq", args: ["applicant_id", actor] });
});

it("allows manager-context options across applicants while retaining eligibility filters", async () => {
  const { db, auth: context } = auth();
  await readEligibleManagerPurchaseItems(context);
  const query = db.calls[0];
  expect(hasFilter(query, "eq", "applicant_id")).toBe(false);
  expect(query.filters).toContainEqual({ method: "eq", args: ["ledger_mode", "linked"] });
  expect(query.filters).toContainEqual({ method: "eq", args: ["status", "approved"] });
  expect(query.filters).toContainEqual({ method: "eq", args: ["filing_locked", false] });
  expect(query.filters).toContainEqual({ method: "is", args: ["deleted_at", null] });
});
