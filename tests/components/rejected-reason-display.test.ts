import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { RejectedReasonDisplay } from "@/components/rejected-reason-display";

const render = (status: string | null, reason: string | null | undefined) =>
  renderToStaticMarkup(createElement(RejectedReasonDisplay, { status, reason }));

describe("RejectedReasonDisplay", () => {
  it("shows the labelled reason for a rejected row", () => {
    const html = render("rejected", "領収書なし");

    expect(html).toContain("却下理由");
    expect(html).toContain("領収書なし");
  });

  it("wraps long text and keeps line breaks", () => {
    const html = render("rejected", "1行目\n2行目");

    expect(html).toContain("whitespace-pre-wrap");
    expect(html).toContain("break-words");
    expect(html).toContain("1行目\n2行目");
  });

  it("renders markup in the reason as escaped text", () => {
    const html = render("rejected", "<script>alert(1)</script>");

    expect(html).not.toContain("<script>");
    expect(html).toContain("&lt;script&gt;");
  });

  it.each([null, undefined, "", "  \n"])("renders nothing for the reason %j", (reason) => {
    expect(render("rejected", reason)).toBe("");
  });

  it.each(["pending", "approved", null])("renders nothing for the status %s", (status) => {
    expect(render(status, "領収書なし")).toBe("");
  });
});
