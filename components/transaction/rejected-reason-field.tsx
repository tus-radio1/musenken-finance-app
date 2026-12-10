"use client";

/**
 * 取引編集フォームの「却下理由」入力欄。
 * 承認ステータスが「却下」のときだけ transaction-form.tsx から表示される。
 * 検証は lib/schema.ts の formSchema（superRefine）が担う。
 */

import type { UseFormReturn } from "react-hook-form";
import type { z } from "zod";
import {
  FormControl,
  FormDescription,
  FormField,
  FormItem,
  FormLabel,
  FormMessage,
} from "@/components/ui/form";
import { Textarea } from "@/components/ui/textarea";
import type { formSchema } from "@/lib/schema";
import { REJECTED_REASON_MAX_LENGTH } from "@/lib/rejected-reason";

type FormInputValues = z.input<typeof formSchema>;
type FormOutputValues = z.output<typeof formSchema>;

type Props = {
  form: UseFormReturn<FormInputValues, unknown, FormOutputValues>;
};

export function RejectedReasonField({ form }: Props) {
  return (
    <FormField
      control={form.control}
      name="rejected_reason"
      render={({ field }) => (
        <FormItem className="md:col-span-2">
          <FormLabel>却下理由</FormLabel>
          <FormControl>
            <Textarea
              rows={3}
              maxLength={REJECTED_REASON_MAX_LENGTH}
              placeholder="却下する理由を入力してください"
              {...field}
              value={field.value ?? ""}
            />
          </FormControl>
          <FormDescription>
            必須・{REJECTED_REASON_MAX_LENGTH}文字以内。申請者に表示されます。
          </FormDescription>
          <FormMessage />
        </FormItem>
      )}
    />
  );
}
