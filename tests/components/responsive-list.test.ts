import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { LIST_VIEW_CLASS, ResponsiveList } from "@/components/layout/responsive-list";

function wrapperClass(html: string, slot: string): string {
  const match = html.match(new RegExp(`data-slot="${slot}" class="([^"]*)"`));
  if (!match) throw new Error(`no ${slot} wrapper in ${html}`);
  return match[1];
}

describe("ResponsiveList", () => {
  it("shows cards below xl and the table from xl up", () => {
    const html = renderToStaticMarkup(
      createElement(ResponsiveList, {
        cards: createElement("p", null, "カード"),
        table: createElement("table", null),
      }),
    );

    expect(wrapperClass(html, "responsive-list-cards").split(" ")).toEqual(
      expect.arrayContaining(["xl:hidden", "space-y-3"]),
    );
    expect(wrapperClass(html, "responsive-list-table").split(" ")).toEqual(
      expect.arrayContaining(["hidden", "xl:block"]),
    );
    expect(html).toContain("<p>カード</p>");
    expect(html).toContain("<table></table>");
  });

  it("adds caller classes without dropping the breakpoint classes", () => {
    const html = renderToStaticMarkup(
      createElement(ResponsiveList, {
        cards: null,
        table: null,
        cardsClassName: "pt-2",
        tableClassName: "rounded-md border",
      }),
    );

    expect(wrapperClass(html, "responsive-list-cards")).toContain("pt-2");
    expect(wrapperClass(html, "responsive-list-cards")).toContain(LIST_VIEW_CLASS.cards);
    expect(wrapperClass(html, "responsive-list-table")).toContain("rounded-md border");
    expect(wrapperClass(html, "responsive-list-table")).toContain(LIST_VIEW_CLASS.table);
  });

  it("renders both wrappers even when the list is empty", () => {
    const html = renderToStaticMarkup(createElement(ResponsiveList, { cards: [], table: null }));

    expect(html).toContain('data-slot="responsive-list-cards"');
    expect(html).toContain('data-slot="responsive-list-table"');
  });
});
