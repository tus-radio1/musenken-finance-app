import { describe, expect, it } from "vitest";
import {
  REJECTED_REASON_MAX_LENGTH,
  REJECTED_REASON_REQUIRED_ERROR,
  REJECTED_REASON_TOO_LONG_ERROR,
  isRejectionTransition,
  parseRejectedReason,
} from "@/lib/rejected-reason";
import { formSchema } from "@/lib/schema";

describe("parseRejectedReason", () => {
  it("returns the trimmed reason", () => {
    expect(parseRejectedReason("  領収書なし\n")).toEqual({ ok: true, reason: "領収書なし" });
  });

  it("keeps line breaks inside the reason", () => {
    expect(parseRejectedReason("1行目\n2行目")).toEqual({ ok: true, reason: "1行目\n2行目" });
  });

  it.each([undefined, null, "", "   ", "\n\t 　"])(
    "requires a reason for %j",
    (input) => {
      expect(parseRejectedReason(input)).toEqual({
        ok: false,
        error: REJECTED_REASON_REQUIRED_ERROR,
      });
    },
  );

  it("accepts exactly the maximum length", () => {
    const reason = "あ".repeat(REJECTED_REASON_MAX_LENGTH);
    expect(parseRejectedReason(reason)).toEqual({ ok: true, reason });
  });

  it("rejects one character over the maximum length", () => {
    expect(parseRejectedReason("あ".repeat(REJECTED_REASON_MAX_LENGTH + 1))).toEqual({
      ok: false,
      error: REJECTED_REASON_TOO_LONG_ERROR,
    });
  });

  it("measures the length after trimming", () => {
    const padded = ` ${"あ".repeat(REJECTED_REASON_MAX_LENGTH)} `;
    expect(parseRejectedReason(padded).ok).toBe(true);
  });

  it("uses a maximum length of 500", () => {
    expect(REJECTED_REASON_MAX_LENGTH).toBe(500);
  });
});

describe("isRejectionTransition", () => {
  it.each([
    ["pending", "rejected", true],
    ["approved", "rejected", true],
    [null, "rejected", true],
    [undefined, "rejected", true],
    ["rejected", "rejected", false],
    ["rejected", "pending", false],
    ["pending", "approved", false],
    ["pending", undefined, false],
  ] as const)("%j -> %j is %j", (previous, next, expected) => {
    expect(isRejectionTransition(previous, next)).toBe(expected);
  });
});

describe("formSchema rejected_reason", () => {
  const base = {
    date: new Date("2026-05-01T00:00:00+09:00"),
    amount: 1000,
    type: "expense" as const,
    accounting_group_id: "group",
    description: "備品",
  };

  const reasonIssueMessages = (input: Record<string, unknown>) => {
    const result = formSchema.safeParse({ ...base, ...input });
    if (result.success) return null;
    return result.error.issues
      .filter((issue) => issue.path[0] === "rejected_reason")
      .map((issue) => issue.message);
  };

  // Whether a reason is required depends on the status transition, which the
  // schema cannot see; it is enforced by the form submit and updateTransaction.
  it.each([undefined, null, "", "   "])(
    "accepts rejected with the empty reason %j (legacy rows have none)",
    (rejected_reason) => {
      const result = formSchema.safeParse({
        ...base,
        approval_status: "rejected",
        rejected_reason,
      });
      expect(result.success).toBe(true);
    },
  );

  it("accepts a reason of exactly the maximum length", () => {
    const reason = "あ".repeat(REJECTED_REASON_MAX_LENGTH);
    const result = formSchema.safeParse({
      ...base,
      approval_status: "rejected",
      rejected_reason: reason,
    });
    expect(result.success).toBe(true);
  });

  it("rejects a reason over the maximum length", () => {
    expect(
      reasonIssueMessages({
        approval_status: "rejected",
        rejected_reason: "あ".repeat(REJECTED_REASON_MAX_LENGTH + 1),
      }),
    ).toEqual([REJECTED_REASON_TOO_LONG_ERROR]);
  });

  it.each(["pending", "approved", undefined] as const)(
    "does not check the reason when the status is %s",
    (approval_status) => {
      expect(formSchema.safeParse({ ...base, approval_status }).success).toBe(true);
      const overLong = formSchema.safeParse({
        ...base,
        approval_status,
        rejected_reason: "あ".repeat(REJECTED_REASON_MAX_LENGTH + 1),
      });
      expect(overLong.success).toBe(true);
    },
  );
});
