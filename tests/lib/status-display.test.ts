import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import {
  SUBSIDY_ACTIVE_STATUSES,
  SUBSIDY_STATUS_DISPLAY,
  SUBSIDY_TERMINAL_STATUSES,
  TRANSACTION_STATUS_DISPLAY,
  TRANSFER_STATUS_DISPLAY,
  getStatusDisplay,
  getTransactionStatusDisplay,
  getStatusOptions,
  isActiveSubsidyStatus,
  isTerminalSubsidyStatus,
} from "@/lib/status-display";
import { Constants } from "@/lib/database.types";
import { updateSubsidyStatusSchema } from "@/lib/validations";

const EXPECTED_TRANSACTION_STATUSES = [
  "pending",
  "accepted",
  "approved",
  "rejected",
  "receipt_received",
  "refunded",
  "received",
];

// Flow order from docs/manual/business-flows/flows.md.
const SUBSIDY_STATUSES_IN_FLOW_ORDER = [
  "pending",
  "accounting_received",
  "rejected",
  "application_in_progress",
  "application_rejected",
  "approved",
  "receipt_received",
  "receipt_submitted",
  "unexecuted",
  "paid",
];

const EXPECTED_SUBSIDY_STATUSES = SUBSIDY_STATUSES_IN_FLOW_ORDER;

const SEMANTIC_VARIANTS = new Set([
  "success",
  "warning",
  "info",
  "neutral",
  "danger",
]);

function countSourceMatches(directory: string, phrase: string): number {
  return readdirSync(directory, { withFileTypes: true }).reduce(
    (count, entry) => {
      const path = join(directory, entry.name);
      if (entry.isDirectory()) return count + countSourceMatches(path, phrase);
      if (!/\.(ts|tsx|css)$/.test(entry.name)) return count;
      return count + (readFileSync(path, "utf8").match(new RegExp(phrase, "g"))?.length ?? 0);
    },
    0,
  );
}

describe("status display registry", () => {
  it("keeps subsidy display, validation, and generated database enums in sync", () => {
    const databaseStatuses = [...Constants.public.Enums.subsidy_status].sort();
    const displayStatuses = Object.keys(SUBSIDY_STATUS_DISPLAY).sort();
    const validationStatuses = [...updateSubsidyStatusSchema.shape.to.options].sort();

    expect(displayStatuses).toEqual(databaseStatuses);
    expect(validationStatuses).toEqual(databaseStatuses);
    expect([...updateSubsidyStatusSchema.shape.expectedFrom.options].sort()).toEqual(databaseStatuses);
  });

  it("maps every transaction and subsidy status to a label and semantic variant", () => {
    expect(Object.keys(TRANSACTION_STATUS_DISPLAY).sort()).toEqual(
      EXPECTED_TRANSACTION_STATUSES.sort(),
    );
    expect(Object.keys(SUBSIDY_STATUS_DISPLAY).sort()).toEqual(
      [...EXPECTED_SUBSIDY_STATUSES].sort(),
    );

    for (const display of [
      ...Object.values(TRANSACTION_STATUS_DISPLAY),
      ...Object.values(SUBSIDY_STATUS_DISPLAY),
    ]) {
      expect(display.label.length).toBeGreaterThan(0);
      expect(SEMANTIC_VARIANTS.has(display.variant)).toBe(true);
    }
  });

  it("lists subsidy statuses in flow order for dropdown options", () => {
    expect(Object.keys(SUBSIDY_STATUS_DISPLAY)).toEqual(
      SUBSIDY_STATUSES_IN_FLOW_ORDER,
    );
    expect(getStatusOptions("subsidy").map(({ value }) => value)).toEqual(
      SUBSIDY_STATUSES_IN_FLOW_ORDER,
    );
  });

  it("describes each subsidy status per the spec and says where terminal ones end", () => {
    for (const display of Object.values(SUBSIDY_STATUS_DISPLAY)) {
      expect(display.description.length).toBeGreaterThan(0);
    }
    expect(SUBSIDY_STATUS_DISPLAY.rejected.description).toContain("会計");
    expect(SUBSIDY_STATUS_DISPLAY.application_rejected.description).toContain(
      "支援課",
    );
    expect(SUBSIDY_STATUS_DISPLAY.application_in_progress.description).toContain(
      "支援課へ申請",
    );
    expect(SUBSIDY_STATUS_DISPLAY.unexecuted.description).toContain("出納帳");

    for (const status of ["rejected", "application_rejected", "unexecuted"]) {
      expect(
        SUBSIDY_STATUS_DISPLAY[status as keyof typeof SUBSIDY_STATUS_DISPLAY]
          .description,
      ).toContain("申請はここで終わります");
    }
    expect(SUBSIDY_STATUS_DISPLAY.paid.description).toContain("すべて完了");
  });

  it("puts every subsidy status in exactly one of the active and terminal buckets", () => {
    expect([...SUBSIDY_TERMINAL_STATUSES].sort()).toEqual(
      ["application_rejected", "paid", "rejected", "unexecuted"],
    );
    expect(SUBSIDY_ACTIVE_STATUSES).toHaveLength(6);

    for (const status of SUBSIDY_STATUSES_IN_FLOW_ORDER) {
      const buckets = [
        isActiveSubsidyStatus(status),
        isTerminalSubsidyStatus(status),
      ].filter(Boolean);
      expect(buckets, status).toHaveLength(1);
    }
    expect(isActiveSubsidyStatus("unknown")).toBe(false);
    expect(isTerminalSubsidyStatus("unknown")).toBe(false);
  });

  it("keeps subsidy approval distinct from transaction approval", () => {
    expect(getStatusDisplay("subsidy", "approved").label).toBe("審査通過");
    expect(getStatusDisplay("transaction", "approved").label).toBe("承認済");
  });

  it("keeps approval labels in this registry only", () => {
    const sourceRoots = ["components", "app", "lib"];
    const count = (phrase: string) =>
      sourceRoots.reduce(
        (total, root) => total + countSourceMatches(join(process.cwd(), root), phrase),
        0,
      );

    // 「審査通過前」 is prose in an error message, not the status label.
    expect(count("審査通過(?!前)")).toBe(1);
    expect(count("承認済")).toBe(1);
  });
});

describe("transfer status display (Issue #71)", () => {
  it("shows 処理済 for an approved transfer", () => {
    expect(TRANSFER_STATUS_DISPLAY.label).toBe("処理済");
    expect(getTransactionStatusDisplay("approved", "transfer")).toBe(TRANSFER_STATUS_DISPLAY);
  });

  it("keeps 受付中 for a legacy pending transfer leg", () => {
    expect(getTransactionStatusDisplay("pending", "transfer").label).toBe("受付中");
  });

  it("keeps the ordinary labels for other rows and never reuses the refunded label", () => {
    expect(getTransactionStatusDisplay("approved", "expense").label).toBe("承認済");
    expect(getTransactionStatusDisplay("approved").label).toBe("承認済");
    expect(getTransactionStatusDisplay("refunded", null).label).toBe("精算済");
    expect(TRANSFER_STATUS_DISPLAY.label).not.toBe(TRANSACTION_STATUS_DISPLAY.refunded.label);
  });
});
