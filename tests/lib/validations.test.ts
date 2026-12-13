import { describe, it, expect } from "vitest";
import {
  uuidSchema,
  studentNumberSchema,
  updateTransactionStatusSchema,
  deleteTransactionSchema,
  updateTransactionReferencesSchema,
  updateUserPasswordSchema,
  upsertBudgetSchema,
  addMemberSchema,
  createAccountingGroupSchema,
  createTransferSchema,
  updateTransferSchema,
  updateMySubsidyItemSchema,
  INVALID_INPUT_MESSAGE,
  validateInput,
} from "@/lib/validations";

// ---------------------------------------------------------------------------
// uuidSchema
// ---------------------------------------------------------------------------

describe("uuidSchema", () => {
  it("accepts a valid UUID v4", () => {
    const result = uuidSchema.safeParse("550e8400-e29b-41d4-a716-446655440000");
    expect(result.success).toBe(true);
  });

  it("rejects an empty string", () => {
    const result = uuidSchema.safeParse("");
    expect(result.success).toBe(false);
  });

  it("rejects a non-UUID string", () => {
    const result = uuidSchema.safeParse("not-a-uuid");
    expect(result.success).toBe(false);
  });
});

// ---------------------------------------------------------------------------
// updateTransactionReferencesSchema
// ---------------------------------------------------------------------------

describe("updateTransactionReferencesSchema", () => {
  const validUUID = "550e8400-e29b-41d4-a716-446655440000";

  it("accepts valid transaction reference UUIDs", () => {
    const result = updateTransactionReferencesSchema.safeParse({
      id: validUUID,
      accountingGroupId: validUUID,
      financialAccountId: validUUID,
    });

    expect(result.success).toBe(true);
  });

  it("accepts an empty financial account ID for compatibility preservation", () => {
    const result = updateTransactionReferencesSchema.safeParse({
      id: validUUID,
      accountingGroupId: validUUID,
      financialAccountId: "",
    });

    expect(result.success).toBe(true);
  });

  it("allows omitted wallet ID but rejects null and malformed IDs", () => {
    expect(updateTransactionReferencesSchema.safeParse({ id: validUUID, accountingGroupId: validUUID }).success).toBe(true);
    expect(updateTransactionReferencesSchema.safeParse({ id: validUUID, accountingGroupId: validUUID, financialAccountId: null }).success).toBe(false);
    expect(updateTransactionReferencesSchema.safeParse({ id: validUUID, accountingGroupId: validUUID, financialAccountId: "not-uuid" }).success).toBe(false);
  });
});

// ---------------------------------------------------------------------------
// studentNumberSchema
// ---------------------------------------------------------------------------

describe("studentNumberSchema", () => {
  it("accepts a 7-digit string", () => {
    const result = studentNumberSchema.safeParse("1234567");
    expect(result.success).toBe(true);
  });

  it("rejects a 6-digit string", () => {
    const result = studentNumberSchema.safeParse("123456");
    expect(result.success).toBe(false);
  });

  it("rejects an 8-digit string", () => {
    const result = studentNumberSchema.safeParse("12345678");
    expect(result.success).toBe(false);
  });

  it("rejects non-numeric characters", () => {
    const result = studentNumberSchema.safeParse("123456a");
    expect(result.success).toBe(false);
  });

  it("rejects an empty string", () => {
    const result = studentNumberSchema.safeParse("");
    expect(result.success).toBe(false);
  });
});

// ---------------------------------------------------------------------------
// updateTransactionStatusSchema
// ---------------------------------------------------------------------------

describe("updateTransactionStatusSchema", () => {
  const validUUID = "550e8400-e29b-41d4-a716-446655440000";

  it("accepts valid approved status", () => {
    const result = updateTransactionStatusSchema.safeParse({
      transactionId: validUUID,
      status: "approved",
    });
    expect(result.success).toBe(true);
  });

  it("accepts valid rejected status with reason", () => {
    const result = updateTransactionStatusSchema.safeParse({
      transactionId: validUUID,
      status: "rejected",
      reason: "Insufficient documentation",
    });
    expect(result.success).toBe(true);
  });

  it("validates the optional wallet UUID", () => {
    expect(updateTransactionStatusSchema.safeParse({
      transactionId: validUUID,
      status: "approved",
      financialAccountId: validUUID,
    }).success).toBe(true);
    expect(updateTransactionStatusSchema.safeParse({
      transactionId: validUUID,
      status: "approved",
      financialAccountId: "bank",
    }).success).toBe(false);
  });

  it("rejects invalid status value", () => {
    const result = updateTransactionStatusSchema.safeParse({
      transactionId: validUUID,
      status: "pending",
    });
    expect(result.success).toBe(false);
  });

  it("rejects invalid transaction ID", () => {
    const result = updateTransactionStatusSchema.safeParse({
      transactionId: "not-uuid",
      status: "approved",
    });
    expect(result.success).toBe(false);
  });
});

// ---------------------------------------------------------------------------
// deleteTransactionSchema
// ---------------------------------------------------------------------------

describe("deleteTransactionSchema", () => {
  it("accepts a valid UUID id", () => {
    const result = deleteTransactionSchema.safeParse({
      id: "550e8400-e29b-41d4-a716-446655440000",
    });
    expect(result.success).toBe(true);
  });

  it("rejects a non-UUID id", () => {
    const result = deleteTransactionSchema.safeParse({ id: "abc" });
    expect(result.success).toBe(false);
  });
});

// ---------------------------------------------------------------------------
// updateUserPasswordSchema
// ---------------------------------------------------------------------------

describe("updateUserPasswordSchema", () => {
  it("accepts a valid password with lowercase, uppercase, and digit (8+ chars)", () => {
    const result = updateUserPasswordSchema.safeParse({
      password: "Abcdefg1",
    });
    expect(result.success).toBe(true);
  });

  it("rejects password shorter than 8 characters", () => {
    const result = updateUserPasswordSchema.safeParse({
      password: "Abcde1",
    });
    expect(result.success).toBe(false);
  });

  it("rejects password without uppercase letter", () => {
    const result = updateUserPasswordSchema.safeParse({
      password: "abcdefg1",
    });
    expect(result.success).toBe(false);
  });

  it("rejects password without lowercase letter", () => {
    const result = updateUserPasswordSchema.safeParse({
      password: "ABCDEFG1",
    });
    expect(result.success).toBe(false);
  });

  it("rejects password without digit", () => {
    const result = updateUserPasswordSchema.safeParse({
      password: "Abcdefgh",
    });
    expect(result.success).toBe(false);
  });

  it("accepts long password meeting all criteria", () => {
    const result = updateUserPasswordSchema.safeParse({
      password: "SuperSecure123!@#",
    });
    expect(result.success).toBe(true);
  });
});

// ---------------------------------------------------------------------------
// upsertBudgetSchema
// ---------------------------------------------------------------------------

describe("upsertBudgetSchema", () => {
  const validUUID = "550e8400-e29b-41d4-a716-446655440000";

  it("accepts valid budget with required fields", () => {
    const result = upsertBudgetSchema.safeParse({
      accountingGroupId: validUUID,
      amount: 100000,
    });
    expect(result.success).toBe(true);
  });

  it("accepts zero amount", () => {
    const result = upsertBudgetSchema.safeParse({
      accountingGroupId: validUUID,
      amount: 0,
    });
    expect(result.success).toBe(true);
  });

  it("rejects negative amount", () => {
    const result = upsertBudgetSchema.safeParse({
      accountingGroupId: validUUID,
      amount: -1,
    });
    expect(result.success).toBe(false);
  });

  it("accepts optional carryover and fiscal year", () => {
    const result = upsertBudgetSchema.safeParse({
      accountingGroupId: validUUID,
      amount: 50000,
      carryoverAmount: 10000,
      fiscalYear: 2025,
    });
    expect(result.success).toBe(true);
  });

  it("rejects fiscal year below 2000", () => {
    const result = upsertBudgetSchema.safeParse({
      accountingGroupId: validUUID,
      amount: 50000,
      fiscalYear: 1999,
    });
    expect(result.success).toBe(false);
  });

  it("rejects fiscal year above 2100", () => {
    const result = upsertBudgetSchema.safeParse({
      accountingGroupId: validUUID,
      amount: 50000,
      fiscalYear: 2101,
    });
    expect(result.success).toBe(false);
  });
});

// ---------------------------------------------------------------------------
// addMemberSchema
// ---------------------------------------------------------------------------

describe("addMemberSchema", () => {
  it("accepts valid member data", () => {
    const result = addMemberSchema.safeParse({
      name: "Test User",
      student_number: "1234567",
      grade: 2,
    });
    expect(result.success).toBe(true);
  });

  it("rejects empty name", () => {
    const result = addMemberSchema.safeParse({
      name: "",
      student_number: "1234567",
      grade: 2,
    });
    expect(result.success).toBe(false);
  });

  it("rejects grade below 1", () => {
    const result = addMemberSchema.safeParse({
      name: "Test",
      student_number: "1234567",
      grade: 0,
    });
    expect(result.success).toBe(false);
  });

  it("rejects grade above 4", () => {
    const result = addMemberSchema.safeParse({
      name: "Test",
      student_number: "1234567",
      grade: 5,
    });
    expect(result.success).toBe(false);
  });

  it("rejects invalid student number", () => {
    const result = addMemberSchema.safeParse({
      name: "Test",
      student_number: "123",
      grade: 1,
    });
    expect(result.success).toBe(false);
  });
});

// ---------------------------------------------------------------------------
// createAccountingGroupSchema
// ---------------------------------------------------------------------------

describe("createAccountingGroupSchema", () => {
  it("accepts valid group data", () => {
    const result = createAccountingGroupSchema.safeParse({
      name: "New Group",
      type: "general",
    });
    expect(result.success).toBe(true);
  });

  it("rejects empty name", () => {
    const result = createAccountingGroupSchema.safeParse({
      name: "",
      type: "general",
    });
    expect(result.success).toBe(false);
  });

  it("rejects name exceeding 100 characters", () => {
    const result = createAccountingGroupSchema.safeParse({
      name: "a".repeat(101),
      type: "general",
    });
    expect(result.success).toBe(false);
  });

  it.each(["general", "team"])("accepts type %s", (type) => {
    const result = createAccountingGroupSchema.safeParse({ name: "Group", type });
    expect(result.success).toBe(true);
  });

  it.each(["club", "部門", "General", ""])("rejects type %j", (type) => {
    const result = createAccountingGroupSchema.safeParse({ name: "Group", type });
    expect(result.success).toBe(false);
  });
});

// ---------------------------------------------------------------------------
// validateInput utility
// ---------------------------------------------------------------------------

describe("validateInput", () => {
  it("returns success with data for valid input", () => {
    const result = validateInput(uuidSchema, "550e8400-e29b-41d4-a716-446655440000");
    expect(result.success).toBe(true);
    if (result.success) {
      expect(result.data).toBe("550e8400-e29b-41d4-a716-446655440000");
    }
  });

  it("returns error message for invalid input", () => {
    const result = validateInput(uuidSchema, "bad");
    expect(result.success).toBe(false);
    if (!result.success) {
      expect(result.error).toBeTruthy();
    }
  });

  it("returns first error message when multiple validations fail", () => {
    const result = validateInput(addMemberSchema, {
      name: "",
      student_number: "bad",
      grade: 99,
    });
    expect(result.success).toBe(false);
    if (!result.success) {
      expect(typeof result.error).toBe("string");
    }
  });
});

// ---------------------------------------------------------------------------
// Japanese error messages (#77): messages reach the UI toast as-is
// ---------------------------------------------------------------------------

describe("Japanese validation messages", () => {
  const validUUID = "550e8400-e29b-41d4-a716-446655440000";
  const containsJapanese = (text: string) =>
    /[\u3040-\u30ff\u4e00-\u9fff]/.test(text);
  const messagesOf = (
    schema: Parameters<typeof validateInput>[0],
    input: unknown,
  ) => {
    const result = schema.safeParse(input);
    return result.success ? [] : result.error.issues.map((i) => i.message);
  };

  const validTransfer = {
    date: "2026-04-01",
    amount: 1000,
    fromAccountId: validUUID,
    toAccountId: "660e8400-e29b-41d4-a716-446655440000",
    description: "移動",
  };

  it("reports empty required fields in Japanese", () => {
    expect(messagesOf(createTransferSchema, { ...validTransfer, description: "" })).toEqual([
      "摘要を入力してください",
    ]);
    expect(messagesOf(createTransferSchema, { ...validTransfer, date: "" })).toEqual([
      "日付を入力してください",
    ]);
    expect(
      messagesOf(updateTransferSchema, {
        ...validTransfer,
        transferId: validUUID,
        expectedFromVersion: 1,
        expectedToVersion: 1,
        description: "   ",
      }),
    ).toEqual(["摘要を入力してください"]);
    expect(messagesOf(addMemberSchema, { name: "", student_number: "1234567", grade: 1 })).toEqual([
      "名前を入力してください",
    ]);
    expect(messagesOf(createAccountingGroupSchema, { name: "", type: "general" })).toEqual([
      "グループ名を入力してください",
    ]);
    expect(messagesOf(createAccountingGroupSchema, { name: "Group", type: "club" })).toEqual([
      "公開範囲を選択してください",
    ]);
  });

  it("reports boundary violations in Japanese", () => {
    expect(messagesOf(createTransferSchema, { ...validTransfer, amount: 0 })).toEqual([
      "金額は1円以上で入力してください",
    ]);
    expect(messagesOf(upsertBudgetSchema, { accountingGroupId: validUUID, amount: -1 })).toEqual([
      "金額は0以上で入力してください",
    ]);
    expect(messagesOf(studentNumberSchema, "123456")).toEqual([
      "学籍番号は7桁の数字で入力してください",
    ]);
    expect(messagesOf(updateUserPasswordSchema, { password: "Ab1" })).toEqual([
      "パスワードは8文字以上で入力してください",
    ]);
    expect(messagesOf(updateUserPasswordSchema, { password: "abcdefgh1" })).toEqual([
      "パスワードには英小文字・英大文字・数字をそれぞれ含めてください",
    ]);
    expect(
      messagesOf(createTransferSchema, { ...validTransfer, toAccountId: validTransfer.fromAccountId }),
    ).toEqual(["移動元と移動先には異なる財布を選択してください"]);
    expect(messagesOf(uuidSchema, "bad")).toEqual(["IDの形式が正しくありません"]);
  });

  it("returns a Japanese fallback from validateInput for type errors without a custom message", () => {
    const nan = validateInput(createTransferSchema, { ...validTransfer, amount: Number.NaN });
    const wrongType = validateInput(updateMySubsidyItemSchema, {
      id: validUUID,
      values: { requested_amount: "abc" },
    });
    const missing = validateInput(createTransferSchema, {});

    for (const result of [nan, wrongType, missing]) {
      expect(result.success).toBe(false);
      if (!result.success) {
        expect(result.error).toBe(INVALID_INPUT_MESSAGE);
        expect(containsJapanese(result.error)).toBe(true);
      }
    }
  });

  it("returns the schema's own Japanese message from validateInput", () => {
    const result = validateInput(createTransferSchema, { ...validTransfer, description: "" });

    expect(result).toEqual({ success: false, error: "摘要を入力してください" });
  });
});
