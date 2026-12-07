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
