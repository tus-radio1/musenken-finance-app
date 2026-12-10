import { describe, expect, it } from "vitest";
import {
  DEFAULT_QUEUE_SORT,
  getQueueRowMode,
  ledgerHref,
  nextQueueSort,
  overflowLedgerHref,
  sortQueueRows,
  type QueueRow,
} from "@/lib/approval-queue";
import { buildRoleAccess } from "@/lib/roles/parse";

const ME = "11111111-1111-4111-8111-111111111111";
const OTHER = "22222222-2222-4222-8222-222222222222";
const CURRENT_FY = 2026;

const admin = buildRoleAccess([{ name: "Local Admin", type: "admin", accountingGroupId: null }]);
const accounting = buildRoleAccess([{ name: "会計", type: "accounting", accountingGroupId: null }]);
const member = buildRoleAccess([{ name: "general", type: "general", accountingGroupId: null }]);
const tier7Admin = buildRoleAccess([
  { name: "Local Admin", type: "admin", accountingGroupId: null },
  { name: "仮部員", type: "general", accountingGroupId: null },
]);

const base = {
  createdBy: OTHER,
  groupType: "team",
  isSubsidyLinked: false,
  fiscalYear: CURRENT_FY,
};
const context = { actorId: ME, currentFiscalYear: CURRENT_FY };

describe("getQueueRowMode", () => {
  it("allows an inline decision for admin and 会計 on a current-year row", () => {
    expect(getQueueRowMode(admin, base, context)).toBe("inline");
    expect(getQueueRowMode(accounting, base, context)).toBe("inline");
  });

  it("allows an inline decision on a club group row", () => {
    expect(getQueueRowMode(accounting, { ...base, groupType: "club" }, context)).toBe("inline");
  });

  it("sends subsidy-linked rows to the ledger instead of inline actions", () => {
    expect(getQueueRowMode(admin, { ...base, isSubsidyLinked: true }, context)).toBe("ledger");
  });

  it("lets only admin decide a past-year row", () => {
    const past = { ...base, fiscalYear: CURRENT_FY - 1 };
    expect(getQueueRowMode(admin, past, context)).toBe("inline");
    expect(getQueueRowMode(accounting, past, context)).toBe("none");
  });

  it("never allows deciding the viewer's own row", () => {
    expect(getQueueRowMode(admin, { ...base, createdBy: ME }, context)).toBe("none");
  });

  it("denies a non-approver role", () => {
    expect(getQueueRowMode(member, base, context)).toBe("none");
  });

  it("denies a Tier 7 role even when combined with admin", () => {
    expect(tier7Admin.isTier7).toBe(true);
    expect(getQueueRowMode(tier7Admin, base, context)).toBe("none");
  });
});

const row = (overrides: Partial<QueueRow>): QueueRow => ({
  id: "a",
  date: "2026-05-01",
  createdAt: "2026-05-02T00:00:00Z",
  amount: -1000,
  description: "row",
  groupId: "g1",
  groupName: "Alpha",
  fiscalYear: CURRENT_FY,
  creatorId: OTHER,
  creatorName: "Sato",
  financialAccountId: null,
  mode: "inline",
  ...overrides,
});

const ids = (rows: QueueRow[]) => rows.map((r) => r.id);

describe("sortQueueRows", () => {
  const rows = [
    row({ id: "a", groupName: "Beta", creatorName: "Tanaka", amount: -3000, createdAt: "2026-05-03T00:00:00Z" }),
    row({ id: "b", groupName: "Alpha", creatorName: "Suzuki", amount: -500, createdAt: "2026-05-01T00:00:00Z" }),
    row({ id: "c", groupName: "Gamma", creatorName: "Abe", amount: 2000, createdAt: "2026-05-02T00:00:00Z" }),
  ];

  it("defaults to the oldest submission first", () => {
    const { key, dir } = DEFAULT_QUEUE_SORT;
    expect(ids(sortQueueRows(rows, key, dir))).toEqual(["b", "c", "a"]);
  });

  it("sorts by submission date descending", () => {
    expect(ids(sortQueueRows(rows, "createdAt", "desc"))).toEqual(["a", "c", "b"]);
  });

  it("sorts by group name in both directions", () => {
    expect(ids(sortQueueRows(rows, "group", "asc"))).toEqual(["b", "a", "c"]);
    expect(ids(sortQueueRows(rows, "group", "desc"))).toEqual(["c", "a", "b"]);
  });

  it("sorts by applicant name in both directions", () => {
    expect(ids(sortQueueRows(rows, "applicant", "asc"))).toEqual(["c", "b", "a"]);
    expect(ids(sortQueueRows(rows, "applicant", "desc"))).toEqual(["a", "b", "c"]);
  });

  it("sorts by absolute amount so income and expense compare by size", () => {
    expect(ids(sortQueueRows(rows, "amount", "asc"))).toEqual(["b", "c", "a"]);
    expect(ids(sortQueueRows(rows, "amount", "desc"))).toEqual(["a", "c", "b"]);
  });

  it("breaks ties by oldest submission, then id, in either direction", () => {
    const tied = [
      row({ id: "z", groupName: "Same", createdAt: "2026-05-02T00:00:00Z" }),
      row({ id: "y", groupName: "Same", createdAt: "2026-05-01T00:00:00Z" }),
      row({ id: "x", groupName: "Same", createdAt: "2026-05-01T00:00:00Z" }),
    ];
    expect(ids(sortQueueRows(tied, "group", "asc"))).toEqual(["x", "y", "z"]);
    expect(ids(sortQueueRows(tied, "group", "desc"))).toEqual(["x", "y", "z"]);
  });

  it("does not mutate the input and handles an empty list", () => {
    const input = [...rows];
    sortQueueRows(input, "amount", "desc");
    expect(ids(input)).toEqual(ids(rows));
    expect(sortQueueRows([], "group", "asc")).toEqual([]);
  });
});

describe("nextQueueSort", () => {
  it("flips the direction when the same column is clicked again", () => {
    expect(nextQueueSort({ key: "group", dir: "asc" }, "group")).toEqual({ key: "group", dir: "desc" });
    expect(nextQueueSort({ key: "group", dir: "desc" }, "group")).toEqual({ key: "group", dir: "asc" });
  });

  it("starts ascending on a new column", () => {
    expect(nextQueueSort({ key: "group", dir: "desc" }, "amount")).toEqual({ key: "amount", dir: "asc" });
  });
});

describe("ledgerHref", () => {
  it("links to the group and the fiscal year", () => {
    expect(ledgerHref({ groupId: "g1", fiscalYear: 2025 })).toBe("/ledger?group=g1&year=2025");
  });

  it("accepts a queue row", () => {
    expect(ledgerHref(row({ groupId: "g9", fiscalYear: 2024 }))).toBe("/ledger?group=g9&year=2024");
  });

  it("skips parts that are unknown", () => {
    expect(ledgerHref({ groupId: "g1" })).toBe("/ledger?group=g1");
    expect(ledgerHref({ fiscalYear: 2026 })).toBe("/ledger?year=2026");
    expect(ledgerHref({ groupId: null, fiscalYear: null })).toBe("/ledger");
  });

  it("encodes the group id", () => {
    expect(ledgerHref({ groupId: "a&b=c" })).toBe("/ledger?group=a%26b%3Dc");
  });
});

describe("overflowLedgerHref", () => {
  it("includes the group and the year when every row shares them", () => {
    const rows = [row({ id: "a" }), row({ id: "b" })];
    expect(overflowLedgerHref(rows)).toBe(`/ledger?group=g1&year=${CURRENT_FY}`);
  });

  it("skips the group when the rows span several groups", () => {
    const rows = [row({ id: "a" }), row({ id: "b", groupId: "g2" })];
    expect(overflowLedgerHref(rows)).toBe(`/ledger?year=${CURRENT_FY}`);
  });

  it("skips the year when the rows span several years", () => {
    const rows = [row({ id: "a" }), row({ id: "b", fiscalYear: CURRENT_FY - 1 })];
    expect(overflowLedgerHref(rows)).toBe("/ledger?group=g1");
  });

  it("falls back to the bare ledger without rows", () => {
    expect(overflowLedgerHref([])).toBe("/ledger");
  });
});
