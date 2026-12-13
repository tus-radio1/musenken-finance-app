import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { SubsidyStatusGuide } from "@/components/subsidy/subsidy-status-guide";
import { SUBSIDY_STATUS_DISPLAY } from "@/lib/status-display";

describe("SubsidyStatusGuide", () => {
  const html = renderToStaticMarkup(createElement(SubsidyStatusGuide));

  it("is collapsible and renders every status label and description", () => {
    expect(html).toContain("<details");
    expect(html).toContain("<summary");

    for (const display of Object.values(SUBSIDY_STATUS_DISPLAY)) {
      expect(html).toContain(display.label);
      expect(html).toContain(display.description);
    }
  });

  it("lists statuses in flow order", () => {
    const labels = Object.values(SUBSIDY_STATUS_DISPLAY).map((d) => d.description);
    const positions = labels.map((description) => html.indexOf(description));

    expect(positions.every((position) => position >= 0)).toBe(true);
    expect([...positions].sort((a, b) => a - b)).toEqual(positions);
  });

  it("renders no standalone ended marker and no parenthesised ending note", () => {
    expect(html).not.toContain(">終了<");

    for (const display of Object.values(SUBSIDY_STATUS_DISPLAY)) {
      expect(display.description).not.toContain("（終了）");
      expect(display.description).not.toContain("（正常終了）");
    }
  });
});
