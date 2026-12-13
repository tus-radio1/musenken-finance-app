import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { SubsidyRowBadge } from "@/components/ledger/subsidy-row-badge";
import type { LedgerTransaction } from "@/lib/ledger";

type BadgeRow = Pick<LedgerTransaction, "is_subsidy" | "subsidy_status" | "subsidy_link">;

const render = (row: BadgeRow) => renderToStaticMarkup(createElement(SubsidyRowBadge, { row }));

describe("SubsidyRowBadge", () => {
  it("shows 支援金 for legacy virtual rows", () => {
    expect(render({ is_subsidy: true })).toContain(">支援金<");
  });

  it("shows the 未執行 label for the legacy 未執行 virtual row", () => {
    const html = render({ is_subsidy: true, subsidy_status: "unexecuted" });

    expect(html).toContain("支援金対象外（未執行）");
    expect(html).not.toContain(">支援金<");
  });

  it("shows the 未執行 label for a purchase whose items are all 未執行", () => {
    const html = render({
      subsidy_link: {
        role: "purchase",
        items: [
          { id: "a", name: "A", status: "unexecuted" },
          { id: "b", name: "B", status: "unexecuted" },
        ],
      },
    });

    expect(html).toContain("支援金対象外（未執行）");
  });

  it.each([
    ["rejected", "支援金対象外（却下）"],
    ["application_rejected", "支援金対象外（申請拒否）"],
  ])("shows %s as an excluded purchase (issue #215)", (status, label) => {
    const html = render({ subsidy_link: { role: "purchase", items: [{ id: "a", name: "A", status }, { id: "b", name: "B", status }] } });

    expect(html).toContain(label);
    expect(html).toContain("bg-muted");
    expect(html).not.toContain("bg-info");
    expect(html).not.toContain("支援金: A");
  });

  it("uses the plain excluded label when the excluded items differ in status", () => {
    const html = render({
      subsidy_link: { role: "purchase", items: [{ id: "a", name: "A", status: "rejected" }, { id: "b", name: "B", status: "unexecuted" }] },
    });

    expect(html).toContain(">支援金対象外<");
  });

  it("keeps the normal badge when one linked item can still pay out", () => {
    const html = render({
      subsidy_link: { role: "purchase", items: [{ id: "a", name: "A", status: "rejected" }, { id: "b", name: "B", status: "accounting_received" }] },
    });

    expect(html).toContain("支援金: A ほか1件");
    expect(html).not.toContain("支援金対象外");
  });

  it("does not exclude a grant link or a rejected item without a readable status", () => {
    expect(render({ subsidy_link: { role: "grant", items: [{ id: "a", name: "A", status: "rejected" }] } })).toContain("支援金入金: A");
    expect(render({ subsidy_link: { role: "purchase", items: [{ id: "a", name: null, status: null }] } })).not.toContain("支援金対象外");
  });

  it("appends the status to a pre-approval item in the details list", () => {
    const html = renderToStaticMarkup(createElement(SubsidyRowBadge, {
      row: {
        amount: -5000,
        subsidy_link: { role: "purchase", items: [
          { id: "a", name: "測定器", status: "accounting_received", allocated_amount: 3000 },
          { id: "b", name: "ケーブル", status: "approved", allocated_amount: 1000 },
        ] },
      },
    }));

    expect(html).toContain("測定器（受付済）: ¥3,000");
    expect(html).toContain("ケーブル: ¥1,000");
  });

  it("names the first item and counts the others for a two-item purchase", () => {
    const html = render({
      subsidy_link: {
        role: "purchase",
        items: [
          { id: "a", name: "A", status: "approved" },
          { id: "b", name: "B", status: "unexecuted" },
        ],
      },
    });

    expect(html).toContain("支援金: A ほか1件");
  });

  it("shows 支援金入金 for a grant", () => {
    const html = render({
      subsidy_link: { role: "grant", items: [{ id: "a", name: "A", status: "approved" }] },
    });

    expect(html).toContain("支援金入金: A");
  });

  it("does not expose a name hidden by RLS", () => {
    const html = render({
      subsidy_link: { role: "purchase", items: [{ id: "a", name: null, status: null }] },
    });

    expect(html).toContain("支援金: 閲覧できない項目");
  });

  it("renders nothing for an ordinary row", () => {
    expect(render({})).toBe("");
    expect(render({ subsidy_link: null })).toBe("");
    expect(render({ subsidy_link: { role: "purchase", items: [] } })).toBe("");
  });
});
