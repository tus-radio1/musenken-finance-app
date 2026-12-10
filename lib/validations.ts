/**
 * Server Action 入力のバリデーションスキーマ集。
 *
 * 各 Server Action はこのモジュールのスキーマで入力を検証してから
 * DB 操作に進む。クライアント側 (lib/schema.ts) のスキーマとは役割が異なり、
 * こちらはサーバー側の最終防衛線として厳密に検証する。
 */

import { z } from "zod";
import { Constants } from "@/lib/database.types";

// --- Common field schemas ---

export const uuidSchema = z.string().uuid("Invalid UUID format");

export const studentNumberSchema = z
  .string()
  .regex(/^\d{7}$/, "Student number must be 7 digits");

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
  amount: z.number().min(0, "Amount must be non-negative"),
  carryoverAmount: z.number().min(0, "Carryover must be non-negative").optional(),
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

/** updateUserPassword */
export const updateUserPasswordSchema = z.object({
  password: z
    .string()
    .min(8, "Password must be at least 8 characters")
    .regex(
      /^(?=.*[a-z])(?=.*[A-Z])(?=.*\d)/,
      "Password must contain lowercase, uppercase, and digit",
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
  name: z.string().min(1, "Name is required"),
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
  name: z.string().min(1, "Group name is required").max(100),
  type: z.string().min(1, "Group type is required").max(100),
});

/** createTransfer */
export const createTransferSchema = z
  .object({
    date: z.string().min(1, "Date is required"),
    amount: z.number().int().min(1, "Amount must be positive"),
    fromAccountId: uuidSchema,
    toAccountId: uuidSchema,
    description: z.string().min(1, "Description is required"),
    receiptUrl: z.string().nullable().optional(),
    remarks: z.string().nullable().optional(),
  })
  .refine((data) => data.fromAccountId !== data.toAccountId, {
    message: "Source and destination accounts must be different",
    path: ["toAccountId"],
  });

const transferVersionSchema = z.number().int().min(1);

/** updateTransfer */
export const updateTransferSchema = z
  .object({
    transferId: uuidSchema,
    expectedFromVersion: transferVersionSchema,
    expectedToVersion: transferVersionSchema,
    date: z.string().min(1, "Date is required"),
    amount: z.number().int().min(1, "Amount must be positive"),
    fromAccountId: uuidSchema,
    toAccountId: uuidSchema,
    description: z.string().trim().min(1, "Description is required"),
    remarks: z.string().nullable().optional(),
  })
  .refine((data) => data.fromAccountId !== data.toAccountId, {
    message: "Source and destination accounts must be different",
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

export type ValidationResult<T> =
  | { success: true; data: T }
  | { success: false; error: string };

export function validateInput<T>(
  schema: z.ZodType<T>,
  input: unknown,
): ValidationResult<T> {
  const result = schema.safeParse(input);
  if (!result.success) {
    const firstError = result.error.issues[0];
    return {
      success: false,
      error: firstError?.message || "Invalid input",
    };
  }
  return { success: true, data: result.data };
}
