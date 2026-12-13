import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { TransactionStatusGuide } from "@/components/transaction/transaction-status-guide";
import {
  TRANSACTION_STATUS_DISPLAY,
  TRANSFER_STATUS_DISPLAY,
} from "@/lib/status-display";

describe("TransactionStatusGuide", () => {
  const html = renderToStaticMarkup(createElement(TransactionStatusGuide));
  const htmlWithTransfer = renderToStaticMarkup(
    createElement(TransactionStatusGuide, { showTransfer: true }),
  );

  it("is collapsible and renders every status label and description", () => {
    expect(html).toContain('data-testid="transaction-status-guide"');
    expect(html).toContain("<details");
    expect(html).toContain("<summary");
    expect(html).toContain("ステータスの見方");

    for (const display of Object.values(TRANSACTION_STATUS_DISPLAY)) {
      expect(html).toContain(display.label);
      expect(html).toContain(display.description);
    }
  });

  it("lists statuses in definition order", () => {
    const descriptions = Object.values(TRANSACTION_STATUS_DISPLAY).map(
      (d) => d.description,
    );
    const positions = descriptions.map((description) => html.indexOf(description));

    expect(positions.every((position) => position >= 0)).toBe(true);
    expect([...positions].sort((a, b) => a - b)).toEqual(positions);
  });

  it("omits the transfer row by default", () => {
    expect(html).not.toContain(TRANSFER_STATUS_DISPLAY.description);
    expect(html.match(/<li/g)).toHaveLength(
      Object.keys(TRANSACTION_STATUS_DISPLAY).length,
    );
  });

  it("appends the transfer row last when showTransfer is set", () => {
    const transferPosition = htmlWithTransfer.indexOf(
      TRANSFER_STATUS_DISPLAY.description,
    );
    const lastStatusPosition = htmlWithTransfer.indexOf(
      Object.values(TRANSACTION_STATUS_DISPLAY).at(-1)?.description ?? "",
    );

    expect(htmlWithTransfer).toContain(`>${TRANSFER_STATUS_DISPLAY.label}<`);
    expect(transferPosition).toBeGreaterThan(lastStatusPosition);
    expect(htmlWithTransfer.match(/<li/g)).toHaveLength(
      Object.keys(TRANSACTION_STATUS_DISPLAY).length + 1,
    );
  });
});
