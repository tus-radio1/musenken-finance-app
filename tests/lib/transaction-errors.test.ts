import { describe, expect, it } from "vitest";
import {
  NOT_PENDING_ERROR,
  STALE_TRANSACTION_ERROR,
  isStaleDecisionError,
} from "@/lib/transaction-errors";

describe("isStaleDecisionError", () => {
  it.each([STALE_TRANSACTION_ERROR, NOT_PENDING_ERROR])("is true for %s", (message) => {
    expect(isStaleDecisionError(message)).toBe(true);
  });

  it.each([
    "承認権限がありません",
    "自分の申請を承認することはできません",
    "処理に失敗しました",
    "",
  ])("is false for %j", (message) => {
    expect(isStaleDecisionError(message)).toBe(false);
  });

  it("is false for a missing message", () => {
    expect(isStaleDecisionError(undefined)).toBe(false);
  });
});
