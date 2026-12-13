/**
 * Server Action 入力のバリデーションスキーマ集。
 *
 * 各 Server Action はこのモジュールのスキーマで入力を検証してから
 * DB 操作に進む。クライアント側 (lib/schema.ts) のスキーマとは役割が異なり、
 * こちらはサーバー側の最終防衛線として厳密に検証する。
 */

import { z } from "zod";
import { Constants } from "@/lib/database.types";
import { GROUP_TYPES } from "@/lib/roles/constants";

// --- Common field schemas ---

export const uuidSchema = z.string().uuid("IDの形式が正しくありません");

export const studentNumberSchema = z
  .string()
  .regex(/^\d{7}$/, "学籍番号は7桁の数字で入力してください");

// --- Server action input schemas ---

/** updateTransactionStatus */
export const updateTransactionStatusSchema = z.object({
  transactionId: uuidSchema,
  status: z.enum(["approved", "rejected"]),
  reason: z.string().optional(),
  financialAccountId: uuidSchema.optional(),
});

/** deleteTransaction */
export const deleteTransactionSchema = z.object({
  id: uuidSchema,
});

/** UUID references required when updating a transaction */
export const updateTransactionReferencesSchema = z.object({
  id: uuidSchema,
  accountingGroupId: uuidSchema,
  financialAccountId: z.union([uuidSchema, z.literal("")]).optional(),
});

/** setGlobalAdmin */
export const setGlobalAdminSchema = z.object({
  userId: uuidSchema,
  enable: z.boolean(),
});

/** assignGroupRole */
export const assignGroupRoleSchema = z.object({
  userId: uuidSchema,
  groupId: uuidSchema,
  roleType: z.enum(["general", "leader"]),
});

/** removeGroupRole */
export const removeGroupRoleSchema = z.object({
  userId: uuidSchema,
  groupId: uuidSchema,
});

/** adminResetPassword */
export const adminResetPasswordSchema = z.object({
  userId: uuidSchema,
});

/** toggleAccountingGroupActive */
export const toggleAccountingGroupActiveSchema = z.object({
  groupId: uuidSchema,
  isActive: z.boolean(),
});

/** upsertBudget */
export const upsertBudgetSchema = z.object({
  accountingGroupId: uuidSchema,
  amount: z.number().min(0, "金額は0以上で入力してください"),
  carryoverAmount: z.number().min(0, "繰入金は0以上で入力してください").optional(),
  fiscalYear: z.number().int().min(2000).max(2100).optional(),
});

/** createFiscalYearBudgets */
export const createFiscalYearBudgetsSchema = z.object({
  year: z.number().int().min(2000).max(2100),
  budgets: z.array(
    z.object({
      groupId: uuidSchema,
      amount: z.number().min(0),
      carryoverAmount: z.number().min(0).optional(),
    }),
  ),
});

/** fetchLedgerTransactions */
export const fetchLedgerTransactionsSchema = z.object({
  accountingGroupId: uuidSchema,
  fyYear: z.number().int().optional(),
});

/** fetchWalletBalances */
export const fetchWalletBalancesSchema = z.object({
  fyYear: z.number().int().optional(),
});

/** updateUserPassword */
export const updateUserPasswordSchema = z.object({
  password: z
    .string()
    .min(8, "パスワードは8文字以上で入力してください")
    .regex(
      /^(?=.*[a-z])(?=.*[A-Z])(?=.*\d)/,
      "パスワードには英小文字・英大文字・数字をそれぞれ含めてください",
    ),
});

/** setSubsidyStatus */
export const updateSubsidyStatusSchema = z.object({
  id: uuidSchema,
  expectedFrom: z.enum(Constants.public.Enums.subsidy_status),
  expectedVersion: z.number().int().positive(),
  to: z.enum(Constants.public.Enums.subsidy_status),
  reason: z.string().max(1000).optional(),
  approvedAmount: z.number().int().min(0).max(2_147_483_647).optional(),
  // Linked receipt-stage targets only; the RPC rejects it anywhere else.
  partialPurchaseConfirmed: z.boolean().optional(),
  dryRun: z.boolean(),
});

// DB enum values, taken from the generated types so validated input keeps its
// literal type for the typed Supabase client.
const SUBSIDY_CATEGORIES = Constants.public.Enums.subsidy_category;
const SUBSIDY_EXPENSE_TYPES = Constants.public.Enums.subsidy_expense_type;
const INCOME_TYPES = Constants.public.Enums.income_type;

/** updateSubsidyItem */
export const updateSubsidyItemSchema = z.object({
  id: uuidSchema,
  updates: z.object({
    category: z.enum(SUBSIDY_CATEGORIES).optional(),
    term: z.number().int().min(1).max(3).optional(),
    expense_type: z.enum(SUBSIDY_EXPENSE_TYPES).optional(),
    accounting_group_id: uuidSchema.optional(),
    name: z.string().min(1).optional(),
    applicant_id: uuidSchema.optional(),
    requested_amount: z.number().min(0).optional(),
    approved_amount: z.number().min(0).optional(),
    actual_amount: z.number().min(0).optional(),
    created_at: z.string().optional(),
    receipt_date: z.string().nullable().optional(),
    receipt_url: z.string().nullable().optional(),
    remarks: z.string().optional(),
    usage_period: z.string().nullable().optional(),
    justification: z.string().nullable().optional(),
    evidence_url: z.string().nullable().optional(),
  }),
});

/** deleteSubsidyItem */
export const deleteSubsidyItemSchema = z.object({
  id: uuidSchema,
});

/** updateMySubsidyItem */
export const updateMySubsidyItemSchema = z.object({
  id: uuidSchema,
  values: z.object({
    category: z.enum(SUBSIDY_CATEGORIES).optional(),
    term: z.number().int().min(1).max(3).optional(),
    expense_type: z.enum(SUBSIDY_EXPENSE_TYPES).optional(),
    income_type: z.enum(INCOME_TYPES).optional(),
    date: z.date().optional(),
    accounting_group_id: uuidSchema.optional(),
    name: z.string().min(1).optional(),
    requested_amount: z.number().min(1).optional(),
    justification: z.string().optional(),
    usage_period: z.string().optional(),
    remarks: z.string().nullable().optional(),
    receipt_url: z.string().nullable().optional(),
    evidence_url: z.string().nullable().optional(),
  }),
});

/** addMember */
export const addMemberSchema = z.object({
  name: z.string().min(1, "名前を入力してください"),
  student_number: studentNumberSchema,
  grade: z.number().int().min(1).max(4),
});

/** updateMember */
export const updateMemberSchema = z.object({
  userId: uuidSchema,
  data: z.object({
    name: z.string().min(1),
    student_number: studentNumberSchema,
    grade: z.number().int().min(0).max(4),
    role_ids: z.array(uuidSchema),
  }),
});

/** deleteGroupYearData */
export const deleteGroupYearDataSchema = z.object({
  groupId: uuidSchema,
  fiscalYear: z.number().int().min(2000).max(2100),
});

/** retireMember / deleteMember / resetPasswordMember */
export const memberIdSchema = z.object({
  userId: uuidSchema,
});

/** createAccountingGroup */
export const createAccountingGroupSchema = z.object({
  name: z.string().min(1, "グループ名を入力してください").max(100),
  type: z.enum([GROUP_TYPES.GENERAL, GROUP_TYPES.TEAM], {
    message: "公開範囲を選択してください",
  }),
});

/** createTransfer */
export const createTransferSchema = z
  .object({
    date: z.string().min(1, "日付を入力してください"),
    amount: z.number().int().min(1, "金額は1円以上で入力してください"),
    fromAccountId: uuidSchema,
    toAccountId: uuidSchema,
    description: z.string().min(1, "摘要を入力してください"),
    receiptUrl: z.string().nullable().optional(),
    remarks: z.string().nullable().optional(),
  })
  .refine((data) => data.fromAccountId !== data.toAccountId, {
    message: "移動元と移動先には異なる財布を選択してください",
    path: ["toAccountId"],
  });

const transferVersionSchema = z.number().int().min(1);

/** updateTransfer */
export const updateTransferSchema = z
  .object({
    transferId: uuidSchema,
    expectedFromVersion: transferVersionSchema,
    expectedToVersion: transferVersionSchema,
    date: z.string().min(1, "日付を入力してください"),
    amount: z.number().int().min(1, "金額は1円以上で入力してください"),
    fromAccountId: uuidSchema,
    toAccountId: uuidSchema,
    description: z.string().trim().min(1, "摘要を入力してください"),
    remarks: z.string().nullable().optional(),
  })
  .refine((data) => data.fromAccountId !== data.toAccountId, {
    message: "移動元と移動先には異なる財布を選択してください",
    path: ["toAccountId"],
  });

/** deleteTransfer */
export const deleteTransferSchema = z.object({
  transferId: uuidSchema,
  expectedFromVersion: transferVersionSchema,
  expectedToVersion: transferVersionSchema,
});

/** fetchLedgerTransactions (extended with financial account and kind filters) */
export const fetchClubLedgerTransactionsSchema = z.object({
  accountingGroupId: uuidSchema,
  fyYear: z.number().int().optional(),
  financialAccountId: uuidSchema.optional(),
  transactionKind: z.enum(["income", "expense", "transfer"]).optional(),
});

// --- Utility: Safe validation wrapper ---

/**
 * Message shown when a check has no Japanese message of its own (type
 * mismatches, range checks without a custom message, ...). Server Action
 * errors reach the UI as-is, so zod's built-in English text must never leak.
 */
export const INVALID_INPUT_MESSAGE = "入力データが不正です";

export type ValidationResult<T> =
  | { success: true; data: T }
  | { success: false; error: string };

export function validateInput<T>(
  schema: z.ZodType<T>,
  input: unknown,
): ValidationResult<T> {
  // Per-parse error map: a message written on the schema wins; only checks
  // without one fall back to the Japanese default (no global zod config).
  const result = schema.safeParse(input, { error: () => INVALID_INPUT_MESSAGE });
  if (!result.success) {
    const firstError = result.error.issues[0];
    return {
      success: false,
      error: firstError?.message || INVALID_INPUT_MESSAGE,
    };
  }
  return { success: true, data: result.data };
}
