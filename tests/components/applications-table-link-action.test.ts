import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";
import { ApplicationsTable } from "@/components/applications-table";
import { buildRoleAccess } from "@/lib/roles/parse";

vi.mock("@/components/filters/use-filter-params", () => ({
  useFilterParams: () => ({
    values: { q: "", income: "all", group: "all", status: "all", page: 0, sort: undefined, dir: undefined },
    isPending: false, setParams: vi.fn(), clearParams: vi.fn(),
  }),
}));
// The row actions are exercised on their own; here only the props the table hands over matter.
vi.mock("@/components/transaction-row-actions", () => ({
  TransactionRowActions: (props: { transaction: { id: string }; linkSubsidy?: { items: unknown[] }; canUnlink?: boolean }) =>
    createElement("span", {
      "data-row": props.transaction.id, "data-link": props.linkSubsidy ? `yes:${props.linkSubsidy.items.length}` : "no",
      "data-unlink": props.canUnlink ? "yes" : "no",
    }),
}));

const group = "33333333-3333-4333-8333-333333333333";
const item = {
  id: "11111111-1111-4111-8111-111111111111", name: "測定器", status: "accounting_received" as const, version: 3,
  accounting_group_id: group, requested_amount: 10000, approved_amount: null, ledger_mode: "linked", filing_locked: false,
};
const row = (id: string, patch: Record<string, unknown> = {}) => ({
  id, version: 1, date: "2026-12-10", amount: -5000, description: id, approval_status: "pending", transaction_kind: "expense",
  accounting_group_id: group, financial_account_id: "w", accounting_group_name: "班A", receipt_url: "me/r.pdf", receipt_public_url: "u",
  remarks: null, created_by: "me", isCurrentFiscalYear: true, ...patch,
});
const member = buildRoleAccess([]);

const render = (rows: ReturnType<typeof row>[], props: Record<string, unknown> = {}) => renderToStaticMarkup(createElement(ApplicationsTable, {
  transactions: rows, totalCount: rows.length, accountingGroups: [{ id: group, name: "班A" }], access: member, actorId: "me",
  subsidyPurchaseEnabled: true, applicantSubsidyItems: [item], ...props,
}));

describe("ApplicationsTable 支援金品目に紐付け", () => {
  it("hands the link action only to the actor's own pending, unlinked, current-year expense", () => {
    const html = render([
      row("own"),
      row("approved", { approval_status: "approved" }),
      row("linked", { subsidy_link: { role: "purchase", items: [] } }),
      row("legacy", { subsidy_item_id: "old" }),
      row("past", { isCurrentFiscalYear: false }),
      row("income", { amount: 5000 }),
      row("readonly", { isReadOnly: true }),
    ]);
    expect(html).toContain('data-row="own" data-link="yes:1"');
    for (const id of ["approved", "linked", "legacy", "past", "income", "readonly"]) {
      expect(html).not.toContain(`data-row="${id}" data-link="yes`);
    }
  });

  it("offers nothing while the purchase feature is off", () => {
    expect(render([row("own")], { subsidyPurchaseEnabled: false })).not.toContain("data-link=\"yes");
  });
});

describe("ApplicationsTable 支援金の紐付けを外す (issue #215 B2)", () => {
  const purchase = { role: "purchase", items: [{ id: item.id, name: "測定器", status: "accounting_received", version: 3, allocated_amount: 3000 }] };
  const accounting = buildRoleAccess([{ name: "会計", type: "accounting", accountingGroupId: null }]);
  const unlinkRows = (html: string) => [...html.matchAll(/data-row="([^"]+)" data-link="[^"]*" data-unlink="yes"/g)].map((m) => m[1]);

  it("hands the unlink action to the creator of a pending linked expense in the desktop table", () => {
    const html = render([
      row("own", { subsidy_link: purchase }),
      row("approved", { approval_status: "approved", subsidy_link: purchase }),
      row("refunded", { approval_status: "refunded", subsidy_link: purchase }),
      row("others", { created_by: "someone", subsidy_link: purchase }),
      row("plain"),
      row("readonly", { isReadOnly: true, subsidy_link: purchase }),
    ]);
    // The mobile card hands over the same canUnlink(tx); its actions only render once a card is opened.
    expect(unlinkRows(html)).toEqual(["own"]);
  });

  it("also offers it to 会計 for another member's pending or approved linked expense, never for a refunded one", () => {
    const html = render([
      row("pending", { created_by: "someone", subsidy_link: purchase }),
      row("approved", { created_by: "someone", approval_status: "approved", subsidy_link: purchase }),
      row("refunded", { created_by: "someone", approval_status: "refunded", subsidy_link: purchase }),
      row("rejected", { created_by: "someone", approval_status: "rejected", subsidy_link: purchase }),
    ], { access: accounting });
    expect(unlinkRows(html)).toEqual(["pending", "approved"]);
  });

  it("does not depend on the purchase feature flag (removal keeps working with it off)", () => {
    expect(unlinkRows(render([row("own", { subsidy_link: purchase })], { subsidyPurchaseEnabled: false }))).toEqual(["own"]);
  });
});
