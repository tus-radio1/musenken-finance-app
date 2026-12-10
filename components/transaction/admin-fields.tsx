"use client";

/**
 * 管理者/会計担当者向けの追加フォームフィールド。
 * 申請者変更・承認ステータス変更・承認者変更を担当する。
 * 承認ステータスは canChangeApprovalStatus が true のときだけ表示する
 * （会計は自分の取引を変更できない。判定は lib/roles/permissions.ts）。
 * form.watch を useWatch に置き換えて incompatible-library 警告を解消。
 */

import { useWatch, type UseFormReturn } from "react-hook-form";
import type { z } from "zod";
import {
  FormControl,
  FormField,
  FormItem,
  FormLabel,
  FormMessage,
} from "@/components/ui/form";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Combobox } from "@/components/ui/combobox";
import { buildMemberOptions } from "@/lib/member-options";
import { ROLE_TYPES } from "@/lib/roles/constants";
import type { formSchema } from "@/lib/schema";
import { getStatusDisplay } from "@/lib/status-display";

/** 承認者の「(未設定)」を表す値 (保存時に null へ変換される) */
const APPROVER_CLEAR_VALUE = "clear";

type FormInputValues = z.input<typeof formSchema>;
type FormOutputValues = z.output<typeof formSchema>;

type Props = {
  form: UseFormReturn<FormInputValues, unknown, FormOutputValues>;
  userRole?: "admin" | "accounting" | "general" | null;
  users?: { id: string; name: string }[];
  accountingUserId: string;
  isEditing: boolean;
  /** Row-level result of canSetApprovalFieldsDirectly, computed by the caller. */
  canChangeApprovalStatus?: boolean;
};

export function AdminFields({
  form,
  userRole,
  users,
  accountingUserId,
  isEditing,
  canChangeApprovalStatus = false,
}: Props) {
  // useWatch で type フィールドを監視し incompatible-library 警告を回避
  const currentType = useWatch({ control: form.control, name: "type" });

  if (!isEditing) return null;

  // 会計を先頭に置いた部員候補
  const memberOptions = buildMemberOptions(users ?? [], accountingUserId);
  // 承認者は「(未設定)」を先頭に置く。値は従来どおり "clear" で送る
  const approverOptions = [
    { value: APPROVER_CLEAR_VALUE, label: "(未設定)" },
    ...memberOptions,
  ];

  return (
    <>
      {/* Admin用: 申請者変更 */}
      {userRole === ROLE_TYPES.ADMIN && users && (
        <FormField
          control={form.control}
          name="created_by"
          render={({ field }) => (
            <FormItem>
              <FormLabel>申請者</FormLabel>
              <FormControl>
                <Combobox
                  options={memberOptions}
                  value={field.value}
                  onValueChange={field.onChange}
                  placeholder="申請者を選択"
                />
              </FormControl>
              <FormMessage />
            </FormItem>
          )}
        />
      )}

      {/* Admin/Accounting用: 承認ステータス変更（会計は自分の取引を除く） */}
      {canChangeApprovalStatus && (
        <FormField
          control={form.control}
          name="approval_status"
          render={({ field }) => {
            const statuses =
              currentType === "expense"
                ? ["pending", "accepted", "approved", "rejected", "refunded"]
                : ["pending", "accepted", "approved", "rejected", "received"];

            return (
              <FormItem>
                <FormLabel>承認ステータス</FormLabel>
                <Select
                  onValueChange={field.onChange}
                  defaultValue={field.value}
                >
                  <FormControl>
                    <SelectTrigger>
                      <SelectValue placeholder="ステータスを選択" />
                    </SelectTrigger>
                  </FormControl>
                  <SelectContent>
                    {statuses.map((st) => (
                      <SelectItem key={st} value={st}>
                        {getStatusDisplay("transaction", st).label}
                      </SelectItem>
                    ))}
                  </SelectContent>
                </Select>
                <FormMessage />
              </FormItem>
            );
          }}
        />
      )}

      {/* Admin用: 承認者変更 */}
      {userRole === ROLE_TYPES.ADMIN && users && (
        <FormField
          control={form.control}
          name="approved_by"
          render={({ field }) => (
            <FormItem>
              <FormLabel>承認者</FormLabel>
              <FormControl>
                <Combobox
                  options={approverOptions}
                  value={field.value || undefined}
                  onValueChange={field.onChange}
                  placeholder="承認者を選択"
                />
              </FormControl>
              <FormMessage />
            </FormItem>
          )}
        />
      )}
    </>
  );
}
