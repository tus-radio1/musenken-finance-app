import { beforeEach, describe, expect, it, vi } from "vitest";
import { createSupabaseMock, type QueryCall, type QueryResult } from "../helpers/supabase-mock";

const OWNER = "11111111-1111-4111-8111-111111111111";
const PATH = `${OWNER}/receipt.pdf`;

let filings: { id: string; receipt_paths: string[] }[];
let transactions: { id: string; receipt_url: string | null }[];
let filingError: unknown;
let claimed: boolean;
const removed: string[][] = [];

function resolveQuery(call: QueryCall): QueryResult {
  if (call.op === "rpc" && call.table === "claim_receipt_cleanup") return { data: claimed };
  if (call.table === "transactions") return { data: transactions };
  if (call.table === "subsidy_item_filings") return filingError ? { error: filingError } : { data: filings };
  return { data: [] };
}

let db: ReturnType<typeof createSupabaseMock>;
vi.mock("@/utils/supabase/server", () => ({
  createAdminClient: vi.fn(() => ({
    ...db.client,
    storage: { from: () => ({ remove: async (paths: string[]) => { removed.push(paths); return { error: null }; } }) },
  })),
}));

const { removeUnreferencedReceipt } = await import("@/lib/receipt-storage");

beforeEach(() => {
  db = createSupabaseMock(resolveQuery);
  filings = [];
  transactions = [];
  filingError = null;
  claimed = true;
  removed.length = 0;
  vi.spyOn(console, "error").mockImplementation(() => {});
});

describe("receipt cleanup with filing snapshots (PR6 retention)", () => {
  it("still deletes an unreferenced caller-owned receipt with zero filings", async () => {
    expect(await removeUnreferencedReceipt(PATH, OWNER)).toBe(true);
    expect(removed).toEqual([[PATH]]);
    expect(db.calls.some((call) => call.table === "subsidy_item_filings")).toBe(true);
  });

  it("still deletes it when filings exist that reference other paths", async () => {
    filings = [{ id: "f1", receipt_paths: [`${OWNER}/other.pdf`] }];
    expect(await removeUnreferencedReceipt(PATH, OWNER)).toBe(true);
  });

  it("keeps a receipt referenced by a filing snapshot", async () => {
    filings = [{ id: "f1", receipt_paths: [`${OWNER}/other.pdf`, PATH] }];
    expect(await removeUnreferencedReceipt(PATH, OWNER)).toBe(false);
    expect(removed).toHaveLength(0);
    expect(db.calls.some((call) => call.table === "claim_receipt_cleanup")).toBe(false);
  });

  it("keeps a mismatched receipt referenced by a transaction", async () => {
    transactions = [{ id: "t1", receipt_url: PATH }];
    expect(await removeUnreferencedReceipt(PATH, OWNER)).toBe(false);
    expect(removed).toHaveLength(0);
    expect(db.calls.some((call) => call.table === "claim_receipt_cleanup")).toBe(false);
  });

  it("fails closed when the filing read errors", async () => {
    filingError = { code: "42501", message: "permission denied" };
    expect(await removeUnreferencedReceipt(PATH, OWNER)).toBe(false);
    expect(removed).toHaveLength(0);
  });
});
