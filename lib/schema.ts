/**
 * クライアント側フォームの Zod スキーマ定義。
 *
 * react-hook-form の zodResolver に渡してフォームバリデーションに使用する。
 * サーバー側の最終検証は lib/validations.ts のスキーマが担う。
 */

import { z } from "zod";
import {
  REJECTED_REASON_MAX_LENGTH,
  REJECTED_REASON_TOO_LONG_ERROR,
} from "@/lib/rejected-reason";

export const formSchema = z.object({
  date: z.date({
    error: (issue) =>
      issue.input === undefined ? "日付を選択してください" : undefined,
  }),
  amount: z.coerce.number().min(1, "金額は1円以上で入力してください"),
  type: z.enum(["expense", "income"], {
    error: (issue) =>
      issue.input === undefined ? "収支の種類を選択してください" : undefined,
  }),
  accounting_group_id: z.string({
    error: (issue) =>
      issue.input === undefined ? "会計グループを選択してください" : undefined,
  }),
  financial_account_id: z.string().uuid().or(z.literal("")).optional(),
  description: z.string().min(1, "摘要を入力してください"),
  // 領収書URL（任意）
  receipt_url: z.string().nullable().optional(),
  // 備考（任意）
  remarks: z.string().nullable().optional(),
  // Admin用: 申請者 (作成者) の変更
  created_by: z.string().optional(),
  // Admin用: 承認者 の変更
  approved_by: z.string().nullable().optional(),
  // Admin/Accounting用: 承認ステータス
  approval_status: z
    .enum([
      "pending",
      "accepted",
      "approved",
      "rejected",
      "receipt_received",
      "refunded",
      "received",
    ])
    .optional(),
  // 却下理由: ここでは長さだけを検証する。「却下への変更時は必須」は
  // 状態遷移の判定が要るため、フォーム送信時と updateTransaction で行う。
  rejected_reason: z.string().nullable().optional(),
}).superRefine((data, ctx) => {
  if (data.approval_status !== "rejected") return;
  if ((data.rejected_reason ?? "").trim().length > REJECTED_REASON_MAX_LENGTH) {
    ctx.addIssue({
      code: "custom",
      message: REJECTED_REASON_TOO_LONG_ERROR,
      path: ["rejected_reason"],
    });
  }
});

export const transferFormSchema = z
  .object({
    date: z.date({
      error: (issue) =>
        issue.input === undefined ? "日付を選択してください" : undefined,
    }),
    amount: z.coerce.number().min(1, "金額は1円以上で入力してください"),
    from_account_id: z.string({
      error: (issue) =>
        issue.input === undefined ? "移動元財布を選択してください" : undefined,
    }),
    to_account_id: z.string({
      error: (issue) =>
        issue.input === undefined ? "移動先財布を選択してください" : undefined,
    }),
    description: z.string().min(1, "摘要を入力してください"),
    receipt_url: z.string().nullable().optional(),
    remarks: z.string().nullable().optional(),
  })
  .refine((data) => data.from_account_id !== data.to_account_id, {
    message: "移動元と移動先は異なる財布を選択してください",
    path: ["to_account_id"],
  });

export const subsidyFormSchema = z.object({
  category: z.enum(["activity", "league", "special"], {
    error: (issue) =>
      issue.input === undefined ? "支援金種別を選択してください" : undefined,
  }),
  term: z.coerce.number().min(1).max(3),
  expense_type: z.enum(
    [
      "facility",
      "participation",
      "equipment",
      "registration",
      "travel",
      "accommodation",
      "other",
      "tournament",
      "expensive_goods",
    ],
    {
      error: (issue) =>
        issue.input === undefined ? "経費種別を選択してください" : undefined,
    },
  ),
  income_type: z.enum(["expense", "income"], {
    error: (issue) =>
      issue.input === undefined ? "収支区分を選択してください" : undefined,
  }),
  date: z.date({
    error: (issue) =>
      issue.input === undefined ? "日付を選択してください" : undefined,
  }),
  accounting_group_id: z.string({
    error: (issue) =>
      issue.input === undefined ? "会計グループを選択してください" : undefined,
  }),
  name: z.string().min(1, "項目名を入力してください"),
  requested_amount: z.coerce.number().min(1, "金額は1円以上で入力してください"),
  justification: z.string({
    error: (issue) =>
      issue.input === undefined ? "申請理由を入力してください" : undefined,
  }).min(1, "申請理由を入力してください"),
  usage_period: z.string().optional(),
  remarks: z.string().nullable().optional(),
  evidence_url: z.string(),
});
