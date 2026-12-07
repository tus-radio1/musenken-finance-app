import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { SubsidyStatusGuide } from "@/components/subsidy/subsidy-status-guide";
import {
  SUBSIDY_STATUS_DISPLAY,
  SUBSIDY_TERMINAL_STATUSES,
} from "@/lib/status-display";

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

  it("marks only terminal statuses as ended", () => {
    const endedMarkers = html.match(/>終了</g) ?? [];

    expect(endedMarkers).toHaveLength(SUBSIDY_TERMINAL_STATUSES.length);
  });
});
