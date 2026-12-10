import { describe, expect, it } from "vitest";
import { buildFilterSearch, parseFilterParams } from "@/lib/filter-params";
import {
  effectiveLedgerFilters,
  filterLedgerRows,
  hasActiveLedgerFilter,
  ledgerFilterParamsSchema,
  ledgerSortState,
  nextLedgerSortPatch,
  resolveLedgerGroupId,
  sortLedgerRows,
  usableInitialData,
  type LedgerFilterParams,
  type LedgerPageData,
} from "@/lib/ledger-filters";
import type { LedgerTransaction } from "@/lib/ledger";

function parse(query: string): LedgerFilterParams {
  return parseFilterParams(ledgerFilterParamsSchema, new URLSearchParams(query));
}

function row(overrides: Partial<LedgerTransaction>): LedgerTransaction {
  return {
    id: "t",
    date: "2026-05-01",
    created_by: "u",
    created_by_name: "山田",
    description: "合宿費",
    amount: -1000,
    approval_status: "pending",
    approved_by_name: null,
    financial_account_id: "w1",
    transaction_kind: "expense",
    ...overrides,
  };
}

const ROWS: LedgerTransaction[] = [
  row({ id: "a", date: "2026-05-01", description: "合宿費", amount: -3000, created_by_name: "山田", approval_status: "pending" }),
  row({ id: "b", date: "2026-04-10", description: "部費", amount: 5000, created_by_name: "佐藤", approval_status: "approved", approved_by_name: "会計", transaction_kind: "income", financial_account_id: "w2" }),
  row({ id: "c", date: "2026-06-02", description: "資金移動", amount: -200, created_by_name: "佐藤", approval_status: "approved", transaction_kind: "transfer", financial_account_id: "w2" }),
];

describe("ledgerFilterParamsSchema", () => {
  it("defaults to no filter, no sort and no group", () => {
    expect(parse("")).toEqual({
      q: "",
      status: "all",
      wallet: "all",
      kind: "all",
      group: "",
      sort: undefined,
      dir: "asc",
    });
  });

  it("reads valid values", () => {
    const filters = parse("q=合宿&status=approved&wallet=w2&kind=income&group=g1&sort=amount&dir=desc");
    expect(filters).toMatchObject({
      q: "合宿",
      status: "approved",
      wallet: "w2",
      kind: "income",
      group: "g1",
      sort: "amount",
      dir: "desc",
    });
  });

  it("falls back to the defaults for unknown status, kind, sort and dir", () => {
    const filters = parse("status=bogus&kind=bogus&sort=bogus&dir=sideways");
    expect(filters).toMatchObject({ status: "all", kind: "all", sort: undefined, dir: "asc" });
  });

  it("drops an explicit all choice from the URL", () => {
    const search = buildFilterSearch(
      ledgerFilterParamsSchema,
      new URLSearchParams("status=approved&year=2025"),
      { status: "all" },
    );
    expect(search).toBe("year=2025");
  });

  it("keeps the group and the year when a filter changes", () => {
    const search = buildFilterSearch(
      ledgerFilterParamsSchema,
      new URLSearchParams("group=g1&year=2025&page=3"),
      { q: "合宿" },
    );
    expect(new URLSearchParams(search).get("group")).toBe("g1");
    expect(new URLSearchParams(search).get("year")).toBe("2025");
    expect(new URLSearchParams(search).get("q")).toBe("合宿");
    expect(new URLSearchParams(search).has("page")).toBe(false);
  });
});

describe("effectiveLedgerFilters", () => {
  const filters = parse("wallet=w2&kind=income&status=approved");

  it("ignores wallet and kind outside the club group", () => {
    const effective = effectiveLedgerFilters(filters, { clubWide: false, walletIds: ["w1", "w2"] });
    expect(effective).toMatchObject({ wallet: "all", kind: "all", status: "approved" });
  });

  it("keeps wallet and kind on the club group", () => {
    const effective = effectiveLedgerFilters(filters, { clubWide: true, walletIds: ["w1", "w2"] });
    expect(effective).toMatchObject({ wallet: "w2", kind: "income" });
  });

  it("resets a wallet that is not in the list", () => {
    const effective = effectiveLedgerFilters(filters, { clubWide: true, walletIds: ["w1"] });
    expect(effective.wallet).toBe("all");
  });
});

describe("hasActiveLedgerFilter", () => {
  it("is false for the defaults and for a blank search", () => {
    expect(hasActiveLedgerFilter(parse(""))).toBe(false);
    expect(hasActiveLedgerFilter(parse("q=%20%20"))).toBe(false);
  });

  it("is false when only the sort or the group is set", () => {
    expect(hasActiveLedgerFilter(parse("sort=amount&dir=desc&group=g1"))).toBe(false);
  });

  it("is true for each filter", () => {
    for (const query of ["q=a", "status=pending", "wallet=w1", "kind=income"]) {
      expect(hasActiveLedgerFilter(parse(query))).toBe(true);
    }
  });
});

describe("filterLedgerRows", () => {
  const ids = (filters: string) => filterLedgerRows(ROWS, parse(filters)).map((r) => r.id);

  it("returns every row without conditions", () => {
    expect(ids("")).toEqual(["a", "b", "c"]);
  });

  it("searches description, applicant, date, amount and approver", () => {
    expect(ids("q=合宿")).toEqual(["a"]);
    expect(ids("q=佐藤")).toEqual(["b", "c"]);
    expect(ids("q=2026-04")).toEqual(["b"]);
    expect(ids("q=5000")).toEqual(["b"]);
    expect(ids("q=会計")).toEqual(["b"]);
  });

  it("filters by status, wallet and kind", () => {
    expect(ids("status=approved")).toEqual(["b", "c"]);
    expect(ids("wallet=w1")).toEqual(["a"]);
    expect(ids("kind=transfer")).toEqual(["c"]);
    expect(ids("status=approved&kind=income")).toEqual(["b"]);
  });

  it("returns nothing when no row matches", () => {
    expect(ids("q=存在しない")).toEqual([]);
  });
});

describe("sortLedgerRows", () => {
  const order = (query: string) =>
    sortLedgerRows(ROWS, ledgerSortState(parse(query))).map((r) => r.id);

  it("keeps the fetched order without a sort", () => {
    expect(order("")).toEqual(["a", "b", "c"]);
  });

  it("sorts by date and by amount in both directions", () => {
    expect(order("sort=date&dir=asc")).toEqual(["b", "a", "c"]);
    expect(order("sort=date&dir=desc")).toEqual(["c", "a", "b"]);
    expect(order("sort=amount&dir=asc")).toEqual(["a", "c", "b"]);
    expect(order("sort=amount&dir=desc")).toEqual(["b", "c", "a"]);
  });

  it("does not mutate the input", () => {
    const copy = [...ROWS];
    sortLedgerRows(ROWS, { key: "amount", direction: "asc" });
    expect(ROWS).toEqual(copy);
  });
});

describe("nextLedgerSortPatch", () => {
  it("cycles ascending, descending, then off", () => {
    const first = nextLedgerSortPatch(parse(""), "amount");
    expect(first).toEqual({ sort: "amount", dir: "asc" });
    const second = nextLedgerSortPatch(parse("sort=amount&dir=asc"), "amount");
    expect(second).toEqual({ sort: "amount", dir: "desc" });
    const third = nextLedgerSortPatch(parse("sort=amount&dir=desc"), "amount");
    expect(third).toEqual({ sort: undefined, dir: "asc" });
  });

  it("starts a new column ascending", () => {
    expect(nextLedgerSortPatch(parse("sort=amount&dir=desc"), "date")).toEqual({
      sort: "date",
      dir: "asc",
    });
  });
});

describe("resolveLedgerGroupId", () => {
  const teams = [{ id: "g1" }, { id: "g2" }, { id: "g3" }];

  it("uses the requested group when it is visible", () => {
    expect(resolveLedgerGroupId(teams, "g2")).toBe("g2");
  });

  it("falls back to the first group when nothing is requested", () => {
    expect(resolveLedgerGroupId(teams, undefined)).toBe("g1");
    expect(resolveLedgerGroupId(teams, "")).toBe("g1");
  });

  it("falls back for an unknown, invisible or malformed id", () => {
    expect(resolveLedgerGroupId(teams, "g9")).toBe("g1");
    expect(resolveLedgerGroupId(teams, "not-a-uuid'; drop table")).toBe("g1");
    expect(resolveLedgerGroupId(teams, " g2")).toBe("g1");
    expect(resolveLedgerGroupId(teams, "G2")).toBe("g1");
  });

  it("uses the first value when the parameter is repeated", () => {
    expect(resolveLedgerGroupId(teams, ["g3", "g2"])).toBe("g3");
    expect(resolveLedgerGroupId(teams, ["g9", "g2"])).toBe("g1");
    expect(resolveLedgerGroupId(teams, [])).toBe("g1");
  });

  it("returns undefined when the viewer sees no group", () => {
    expect(resolveLedgerGroupId([], "g1")).toBeUndefined();
  });
});

describe("usableInitialData", () => {
  const data: LedgerPageData = {
    data: [],
    budgetAmount: 0,
    carryoverAmount: 0,
    groupId: "g1",
    fyYear: 2026,
  };

  it("is used when the group and the year both match", () => {
    expect(usableInitialData(data, "g1", 2026)).toBe(data);
  });

  it("is not used for another group", () => {
    expect(usableInitialData(data, "g2", 2026)).toBeNull();
  });

  it("is not used for another year", () => {
    expect(usableInitialData(data, "g1", 2025)).toBeNull();
    expect(usableInitialData(data, "g1", undefined)).toBeNull();
  });

  it("matches when there is no fiscal year on both sides", () => {
    const noYear = { ...data, fyYear: undefined };
    expect(usableInitialData(noYear, "g1", undefined)).toBe(noYear);
  });

  it("is not used without data or without a selected group", () => {
    expect(usableInitialData(null, "g1", 2026)).toBeNull();
    expect(usableInitialData(undefined, "g1", 2026)).toBeNull();
    expect(usableInitialData(data, undefined, 2026)).toBeNull();
  });
});
