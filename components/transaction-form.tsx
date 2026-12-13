"use client";

/**
 * 取引登録/編集フォーム。
 * 管理者フィールドは components/transaction/admin-fields.tsx に分離。
 * 領収書アップロードは components/transaction/receipt-upload.tsx に分離。
 * P-6: URL.createObjectURL のリークを ReceiptUpload 内で修正済み。
 * B-4: useEffect の exhaustive-deps 警告を key によるリマウントで回避。
 */

import { useEffect, useMemo, useState } from "react";
import { useForm, useWatch } from "react-hook-form";
import { zodResolver } from "@hookform/resolvers/zod";
import { z } from "zod";
import { CalendarIcon, Loader2 } from "lucide-react";
import { format } from "date-fns";
import { ja } from "date-fns/locale";
import { useRouter } from "next/navigation";

import { Button } from "@/components/ui/button";
import {
  Form,
  FormControl,
  FormDescription,
  FormField,
  FormItem,
  FormLabel,
  FormMessage,
} from "@/components/ui/form";
import { Input } from "@/components/ui/input";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Calendar } from "@/components/ui/calendar";
import {
  Popover,
  PopoverContent,
  PopoverTrigger,
} from "@/components/ui/popover";
import { RadioGroup, RadioGroupItem } from "@/components/ui/radio-group";
import { toast } from "sonner";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import {
  createTransaction,
  updateTransaction,
} from "@/app/actions";

import { formSchema } from "@/lib/schema";
import { useReceiptUpload } from "@/components/receipt/use-receipt-upload";
import { parseDateInputValue, parseDateOnly } from "@/lib/date";
import { ACCOUNTING_USER_ID_FALLBACK } from "@/lib/system-config.shared";
import { canClosePurchaseDraft } from "@/lib/purchase-draft";
import { isRejectionTransition, parseRejectedReason } from "@/lib/rejected-reason";

import { ReceiptUpload } from "@/components/transaction/receipt-upload";
import { AdminFields } from "@/components/transaction/admin-fields";
import { RejectedReasonField } from "@/components/transaction/rejected-reason-field";
import { DIALOG_WIDTH_CLASS } from "@/components/layout/page-shell";

import { fetchSubsidyPurchaseFormOptions } from "@/app/(authenticated)/subsidies/purchase-search-actions";
import { recordSubsidyPurchase, updateLinkedPurchase } from "@/app/(authenticated)/subsidies/purchase-actions";
import { SubsidyAllocationFields } from "@/components/transaction/subsidy-allocation-fields";
import { SubsidyLinkChecklist } from "@/components/transaction/subsidy-link-checklist";
import { shouldShowSubsidyChecklist, type ExpenseSubsidyItem } from "@/lib/expense-subsidy-items";
import { isConfirmedPurchase, purchaseExpectations, linkAllocations, purchaseErrorMessage, isPurchaseSubmission, purchaseAllocationsSubmittable, type PurchaseAllocation, type EligiblePurchaseItem } from "@/lib/subsidy-purchase";
import type { TransactionSubsidyLink } from "@/lib/ledger";

// ---------------------------------------------------------------------------
// 型定義
// ---------------------------------------------------------------------------

type Category = {
  id: string;
  name: string;
};

type TransactionData = {
  version?: number;
  approved_at?: string | null;
  subsidy_link?: TransactionSubsidyLink | null;
  id: string;
  date: string | null;
  amount: number;
  description: string | null;
  accounting_group_id?: string | null;
  financial_account_id?: string | null;
  financial_account_name?: string | null;
  financial_account_is_active?: boolean | null;
  approval_status?: string | null;
  rejected_reason?: string | null;
  receipt_url?: string | null;
  remarks?: string | null;
  created_by?: string | null;
  approved_by?: string | null;
};

type FinancialAccount = {
  id: string;
  name: string;
  is_active?: boolean | null;
};

type PurchaseFormProps = {
  subsidyPurchaseEnabled?: boolean;
  eligiblePurchaseItems?: EligiblePurchaseItem[];
  /** The applicant's own active subsidy items for the new-expense checklist; refetched on open. */
  applicantSubsidyItems?: ExpenseSubsidyItem[];
  purchasePreset?: EligiblePurchaseItem;
  purchaseManagerContext?: boolean;
};

type Props = PurchaseFormProps & {
  categories: Category[];
  initialData?: TransactionData;
  triggerButton?: React.ReactNode;
  open?: boolean;
  onOpenChange?: (open: boolean) => void;
  userRole?: "admin" | "accounting" | "general" | null;
  users?: { id: string; name: string }[];
  accountingUserId?: string;
  financialAccounts?: FinancialAccount[];
  /** Default financial_account_id to pre-select */
  defaultFinancialAccountId?: string;
  canSelectFinancialAccount?: boolean;
  financialAccountLoadError?: boolean;
  /** Whether the approval status field is shown (edit form only). */
  canChangeApprovalStatus?: boolean;
};

// ---------------------------------------------------------------------------
// フォーム内部コンポーネント — key でリマウントして exhaustive-deps を回避 (B-4)
// ---------------------------------------------------------------------------

type FormValues = z.input<typeof formSchema>;
type FormOutputValues = z.output<typeof formSchema>;

function TransactionFormInner({
  categories,
  initialData: initialDataProp,
  userRole,
  users,
  accountingUserId,
  onClose,
  uncertainOutcome,
  onUncertainOutcome,
  onResolvedOutcome,
  onDiscardUncertain,
  financialAccounts,
  defaultFinancialAccountId,
  canSelectFinancialAccount = false,
  financialAccountLoadError = false,
  canChangeApprovalStatus,
  subsidyPurchaseEnabled = false, eligiblePurchaseItems = [], applicantSubsidyItems = [], purchasePreset: purchasePresetProp, purchaseManagerContext = false,
}: PurchaseFormProps & {
  categories: Category[];
  initialData?: TransactionData;
  userRole?: "admin" | "accounting" | "general" | null;
  users?: { id: string; name: string }[];
  accountingUserId: string;
  onClose: () => void;
  uncertainOutcome: boolean;
  onUncertainOutcome: () => void;
  onResolvedOutcome: () => void;
  onDiscardUncertain: () => void;
  financialAccounts?: FinancialAccount[];
  defaultFinancialAccountId?: string;
  canSelectFinancialAccount?: boolean;
  financialAccountLoadError?: boolean;
  canChangeApprovalStatus?: boolean;
}) {
  // Keep optimistic expectations from the draft opening, even if its list refreshes.
  const [initialData] = useState(initialDataProp);
  const [purchasePreset] = useState(purchasePresetProp);
  const { file, setFile, upload, retain, withSubmission, isUploading, error: uploadError } = useReceiptUpload();
  const router = useRouter();

  const linked = initialData?.subsidy_link?.role === "purchase" ? initialData.subsidy_link : null;
  const preventCoreEdits = !!linked || !!purchasePreset;
  const [draftId] = useState(() => crypto.randomUUID());
  const [uploadedReceipt, setUploadedReceipt] = useState<string | null>(null);
  const [allocations, setAllocations] = useState<PurchaseAllocation[]>(() => linked ? linkAllocations(linked) : purchasePreset ? [{ subsidy_item_id: purchasePreset.id, allocated_amount: 0 }] : []);
  const [reason, setReason] = useState("");
  const [options, setOptions] = useState<{ enabled: boolean; items: EligiblePurchaseItem[]; expenseItems: ExpenseSubsidyItem[] }>({ enabled: subsidyPurchaseEnabled, items: eligiblePurchaseItems, expenseItems: applicantSubsidyItems });
  useEffect(() => {
    let active = true;
    void fetchSubsidyPurchaseFormOptions(purchaseManagerContext, !initialData && !purchasePreset).then((result) => {
      if (active && "enabled" in result && result.enabled !== undefined) setOptions({ enabled: result.enabled, items: result.items ?? [], expenseItems: result.expenseItems ?? [] });
      else if (active && result.error) toast.error(result.error);
    }).catch(() => { if (active) toast.error("支援金品目の取得に失敗しました"); });
    return () => { active = false; };
  }, [purchaseManagerContext, initialData, purchasePreset]);
  const availableItems = options.items;
  const showSubsidyChecklist = shouldShowSubsidyChecklist({ isNew: !initialData, hasPreset: !!purchasePreset, enabled: options.enabled, itemCount: options.expenseItems.length });

  const confirmed = !!initialData && isConfirmedPurchase(initialData);
  const refunded = initialData?.approval_status === "refunded";


  const defaultValues = useMemo(
    (): FormValues =>
      initialData
        ? {
            date: parseDateOnly(initialData.date ?? ""),
            amount: Math.abs(initialData.amount),
            type: (initialData.amount < 0 ? "expense" : "income") as FormValues["type"],
            accounting_group_id: initialData.accounting_group_id ?? "",
            financial_account_id:
              initialData.financial_account_id ??
              defaultFinancialAccountId ??
              "",
            description: initialData.description ?? "",
            remarks: initialData.remarks || "",
            created_by: initialData.created_by ?? undefined,
            approved_by: initialData.approved_by || null,
            approval_status: (initialData.approval_status || "pending") as FormValues["approval_status"],
            // 却下理由欄は承認ステータス欄と同時にだけ表示する。非表示のときは
            // 値を持たせず、見えない欄の検証で送信が止まらないようにする。
            rejected_reason: canChangeApprovalStatus
              ? (initialData.rejected_reason ?? "")
              : undefined,
          }
        : {
            date: new Date(),
            amount: purchasePreset ? "" : 0,
            type: "expense",
            accounting_group_id: purchasePreset?.accounting_group_id ?? "",
            financial_account_id:
              defaultFinancialAccountId ??
              "",
            description: purchasePreset ? `[支援金] ${purchasePreset.name}` : "",
            remarks: "",
          },
    [initialData, defaultFinancialAccountId, purchasePreset, canChangeApprovalStatus],
  );

  const form = useForm<FormValues, unknown, FormOutputValues>({
    resolver: zodResolver(formSchema),
    defaultValues,
  });

  const watchedType = useWatch({ control: form.control, name: "type" });
  const watchedGroup = useWatch({ control: form.control, name: "accounting_group_id" });
  const watchedAmount = useWatch({ control: form.control, name: "amount" });
  const watchedApprovalStatus = useWatch({ control: form.control, name: "approval_status" });

  const walletOptions = useMemo(() => {
    const active = (financialAccounts ?? []).filter((account) => account.is_active === true);
    const currentId = initialData?.financial_account_id;
    if (currentId && !active.some((account) => account.id === currentId)) {
      active.push({
        id: currentId,
        name: `${initialData.financial_account_name ?? "現在の財布"}（無効）`,
        is_active: false,
      });
    }
    return active;
  }, [financialAccounts, initialData]);
  const walletSelectionUnavailable =
    canSelectFinancialAccount &&
    (financialAccountLoadError || !(financialAccounts ?? []).some((account) => account.is_active === true));

  async function onSubmit(values: FormOutputValues) {
    // 却下への変更時だけ理由を必須にする（既に却下済みの取引の編集では不要）。
    if (
      canChangeApprovalStatus &&
      isRejectionTransition(initialData?.approval_status, values.approval_status)
    ) {
      const reasonResult = parseRejectedReason(values.rejected_reason);
      if (!reasonResult.ok) {
        form.setError("rejected_reason", { message: reasonResult.error });
        return;
      }
    }
    await withSubmission(async () => {
      const isPurchase = isPurchaseSubmission(!!linked, allocations);
      let newlyUploadedReceiptPath: string | null = null;
      let purchaseRequestStarted = false;
      let purchaseRequestResolved = false;
      const releaseNewlyUploadedReceipt = () => {
        if (newlyUploadedReceiptPath) {
          setUploadedReceipt(null);
          setFile(null);
        }
      };
      try {
        if (refunded && linked) { toast.error(purchaseErrorMessage("subsidy_transition_consult_required")); return; }
        if (isPurchase && !purchaseAllocationsSubmittable(allocations, values.amount)) {
          toast.error("購入内訳の金額・数量を確認してください"); return;
        }
        if (linked && confirmed && !reason.trim()) { toast.error(purchaseErrorMessage("subsidy_reason_required")); return; }
        let receiptPath: string | null | undefined = uploadedReceipt ?? undefined;
        const transactionId = initialData?.id || draftId;
        if (file && !uploadedReceipt) {
          const uploaded = await upload();
          if (uploaded.error !== undefined) { toast.error(uploaded.error); return; }
          receiptPath = uploaded.filePath;
          if (isPurchase) {
            newlyUploadedReceiptPath = uploaded.filePath;
            setUploadedReceipt(uploaded.filePath);
          }
        }
        if (!initialData && receiptPath === undefined) receiptPath = null;
        let result;
        if (isPurchase) {
          const path = receiptPath ?? initialData?.receipt_url;
          if (!path) { releaseNewlyUploadedReceipt(); toast.error(purchaseErrorMessage("subsidy_receipt_required")); return; }
          const currentExpected = linked ? purchaseExpectations(linked) : [];
          const addedItems = allocations.filter((a) => !currentExpected?.some((i) => i.id === a.subsidy_item_id)).map((a) => availableItems.find((i) => i.id === a.subsidy_item_id) ?? (purchasePreset?.id === a.subsidy_item_id ? purchasePreset : undefined));
          if (!currentExpected || addedItems.some((i) => !i)) { releaseNewlyUploadedReceipt(); toast.error("購入情報を再読み込みしてください"); return; }
          const expectedItems = [...currentExpected, ...addedItems.filter((i): i is EligiblePurchaseItem => !!i).map(({ id, status, version }) => ({ id, status, version }))];
          const changes = { date: format(values.date, "yyyy-MM-dd"), amount: values.amount, description: values.description,
            receipt_url: path, remarks: values.remarks || null,
            ...(canSelectFinancialAccount ? { financial_account_id: values.financial_account_id } : {}) };
          purchaseRequestStarted = true;
          result = linked && initialData ? await updateLinkedPurchase({ transaction_id: initialData.id,
            expected_tx_version: initialData.version ?? 0, expected_items: expectedItems, changes,
            allocations, reason: reason.trim() || null }) : await recordSubsidyPurchase({ transaction_id: transactionId,
              purchase: { ...changes, accounting_group_id: values.accounting_group_id }, allocations, expected_items: expectedItems });
          purchaseRequestResolved = true;
        } else if (initialData) {
          result = await updateTransaction(initialData.id, { ...values, financial_account_id: canSelectFinancialAccount ? values.financial_account_id : undefined, receipt_url: receiptPath });
        } else {
          result = await createTransaction(values, receiptPath, transactionId);
        }

        if ("error" in result) {
          toast.error(result.error);
          const outcomeUncertain = "uncertain" in result && result.uncertain === true;
          if (outcomeUncertain && isPurchase) {
            if (newlyUploadedReceiptPath) retain(newlyUploadedReceiptPath);
            onUncertainOutcome();
            return;
          }
          if (isPurchase && newlyUploadedReceiptPath) {
            // A definite rejection means this new upload was not attached.
            // Let the upload controller's existing cleanup path remove it.
            releaseNewlyUploadedReceipt();
          }
          if ("errorKey" in result && ["subsidy_purchase_conflict", "subsidy_status_conflict"].includes(String(result.errorKey))) {
            if (!uncertainOutcome) onClose();
            router.refresh(); window.dispatchEvent(new Event("ledger-refresh"));
          }
          return;
        }

        if (isPurchase && receiptPath) retain(receiptPath);
        onResolvedOutcome();
        toast.success(initialData ? "変更を保存しました" : "取引を登録しました");
        form.reset();
        setFile(null);
        onClose();
        window.dispatchEvent(new Event("ledger-refresh"));
        router.refresh();
      } catch (error) {
        console.error("Transaction submit error:", error);
        if (isPurchase && purchaseRequestStarted && !purchaseRequestResolved) {
          if (newlyUploadedReceiptPath) retain(newlyUploadedReceiptPath);
          onUncertainOutcome();
        } else if (isPurchase && newlyUploadedReceiptPath) {
          releaseNewlyUploadedReceipt();
        }
        toast.error("予期せぬエラーが発生しました");
      }
    });
  }

  return (
    <Form {...form}>
      {uncertainOutcome && <div role="alert" className="mb-4 space-y-2 rounded border border-warning/50 bg-warning p-3 text-sm">
        <p>保存結果を確認できませんでした。同じ内容で再試行してください。閉じると下書きが失われるため、破棄する場合は明示的に選択してください。</p>
        <Button type="button" variant="destructive" onClick={onDiscardUncertain}>下書きを破棄して閉じる</Button>
      </div>}
      <form
        onSubmit={form.handleSubmit(onSubmit)}
        className="grid gap-4 lg:grid-cols-[minmax(0,1.35fr)_minmax(18rem,1fr)]"
      >
        <div className="grid content-start gap-3 md:grid-cols-2">
          {/* 収支タイプ */}
          <FormField
            control={form.control}
            name="type"
            render={({ field }) => (
              <FormItem
                className={
                  financialAccounts?.length
                    ? "space-y-2 md:col-span-2"
                    : "space-y-2"
                }
              >
                <FormLabel>収支区分</FormLabel>
                <FormControl>
                  <RadioGroup
                    onValueChange={(next) => {
                      if (allocations.length && next !== field.value) { toast.error("先に内訳を削除してください"); return; }
                      field.onChange(next);
                    }}
                    defaultValue={field.value}
                    className="flex space-x-4"
                    disabled={preventCoreEdits}
                  >
                    <FormItem className="flex items-center space-x-2 space-y-0">
                      <FormControl>
                        <RadioGroupItem value="expense" />
                      </FormControl>
                      <FormLabel className="font-normal cursor-pointer">
                        支出
                      </FormLabel>
                    </FormItem>
                    <FormItem className="flex items-center space-x-2 space-y-0">
                      <FormControl>
                        <RadioGroupItem value="income" />
                      </FormControl>
                      <FormLabel className="font-normal cursor-pointer">
                        収入
                      </FormLabel>
                    </FormItem>
                  </RadioGroup>
                </FormControl>
              </FormItem>
            )}
          />

          {/* 会計グループ */}
          <FormField
            control={form.control}
            name="accounting_group_id"
            render={({ field }) => (
              <FormItem>
                <FormLabel>会計グループ</FormLabel>
                <Select
                  onValueChange={(next) => {
                      if (allocations.length && next !== field.value) { toast.error("先に内訳を削除してください"); return; }
                      field.onChange(next);
                    }}
                  value={field.value}
                  disabled={preventCoreEdits}
                >
                  <FormControl>
                    <SelectTrigger>
                      <SelectValue placeholder="グループを選択してください" />
                    </SelectTrigger>
                  </FormControl>
                  <SelectContent>
                    {categories.map((category) => (
                      <SelectItem key={category.id} value={category.id}>
                        {category.name}
                      </SelectItem>
                    ))}
                  </SelectContent>
                </Select>
                <FormMessage />
              </FormItem>
            )}
          />

          {/* 財布 (Financial Account) */}
          {canSelectFinancialAccount && (
            <FormField
              control={form.control}
              name="financial_account_id"
              render={({ field }) => (
                <FormItem>
                  <FormLabel>財布</FormLabel>
                  {walletSelectionUnavailable ? (
                    <div className="rounded-md border border-warning/50 bg-warning px-3 py-2 text-sm text-warning-foreground">
                      財布一覧を取得できません。再読み込みしてください。
                      <Button type="button" variant="ghost" size="sm" onClick={() => router.refresh()}>
                        再読み込み
                      </Button>
                    </div>
                  ) : null}
                  <Select
                    onValueChange={field.onChange}
                    defaultValue={field.value}
                    disabled={walletSelectionUnavailable}
                  >
                    <FormControl>
                      <SelectTrigger>
                        <SelectValue placeholder="財布を選択してください" />
                      </SelectTrigger>
                    </FormControl>
                    <SelectContent>
                      {walletOptions.map((fa) => (
                        <SelectItem key={fa.id} value={fa.id} disabled={fa.is_active === false}>
                          {fa.name}
                        </SelectItem>
                      ))}
                    </SelectContent>
                  </Select>
                  <FormMessage />
                </FormItem>
              )}
            />
          )}

          {/* 日付 + 金額 */}
          <div className="grid gap-3 md:grid-cols-2 md:col-span-2">
            <FormField
              control={form.control}
              name="date"
              render={({ field }) => (
                <FormItem className="flex flex-col">
                  <FormLabel>日付</FormLabel>
                  <div className="flex gap-2 items-center">
                    <FormControl>
                      <Input
                        type="text"
                        placeholder="2024/01/01"
                        disabled={refunded && !!linked}
                        value={
                          field.value ? format(field.value, "yyyy/MM/dd") : ""
                        }
                        onChange={(e) => {
                          const parsed = parseDateInputValue(e.target.value);
                          if (parsed) {
                            field.onChange(parsed);
                          }
                        }}
                        className="w-[140px]"
                      />
                    </FormControl>
                    <Popover>
                      <PopoverTrigger asChild>
                        <Button
                          variant={"outline"}
                          size="icon"
                          aria-label="日付を選択"
                          disabled={refunded && !!linked}
                        >
                          <CalendarIcon className="h-4 w-4" aria-hidden="true" />
                        </Button>
                      </PopoverTrigger>
                      <PopoverContent className="w-auto p-0" align="start">
                        <Calendar
                          mode="single"
                          selected={field.value}
                          onSelect={field.onChange}
                          disabled={(date) =>
                            date > new Date() || date < new Date("1900-01-01")
                          }
                          locale={ja}
                          autoFocus
                        />
                      </PopoverContent>
                    </Popover>
                  </div>
                  <FormMessage />
                </FormItem>
              )}
            />

            <FormField
              control={form.control}
              name="amount"
              render={({ field }) => (
                <FormItem>
                  <FormLabel>金額 (円)</FormLabel>
                  <FormControl>
                    <Input
                      type="number"
                      placeholder="1000"
                      {...field}
                      value={
                        typeof field.value === "number" ||
                        typeof field.value === "string"
                          ? field.value
                          : ""
                      }
                    />
                  </FormControl>
                  <FormMessage />
                </FormItem>
              )}
            />
          </div>

          {/* 概要 */}
          <FormField
            control={form.control}
            name="description"
            render={({ field }) => (
              <FormItem className="md:col-span-2">
                <FormLabel>概要</FormLabel>
                <FormControl>
                  <Input placeholder="例: 秋月電子 パーツ代" {...field} />
                </FormControl>
                <FormDescription>
                  具体的な購入内容や店名を記載してください。
                </FormDescription>
                <FormMessage />
              </FormItem>
            )}
          />

          {/* 管理者/会計担当者用フィールド — 将来 transaction_kind / financial_account_id はここに追加 */}
          <AdminFields
            form={form}
            userRole={linked ? "general" : userRole}
            users={users}
            accountingUserId={accountingUserId}
            isEditing={!!initialData}
            canChangeApprovalStatus={canChangeApprovalStatus}
          />
          {/* 承認ステータスが「却下」のときだけ却下理由を入力させる（必須） */}
          {canChangeApprovalStatus && watchedApprovalStatus === "rejected" && (
            <RejectedReasonField form={form} />
          )}

          {/* 備考 */}
          <FormField
            control={form.control}
            name="remarks"
            render={({ field }) => (
              <FormItem className="md:col-span-2">
                <FormLabel>備考 (任意)</FormLabel>
                <FormControl>
                  <Input
                    placeholder="追加のコメントやメモ"
                    {...field}
                    value={field.value || ""}
                  />
                </FormControl>
                <FormMessage />
              </FormItem>
            )}
          />

          {showSubsidyChecklist && watchedType === "expense" && <SubsidyLinkChecklist
            items={options.expenseItems} allocations={allocations} onChange={setAllocations}
            selectedGroupId={watchedGroup} groups={categories} receiptAmount={Number(watchedAmount)}
            onSelectGroup={(groupId) => form.setValue("accounting_group_id", groupId, { shouldValidate: true, shouldDirty: true })} />}
          {(linked || (!initialData && !showSubsidyChecklist && options.enabled && watchedType === "expense" && (purchasePreset || availableItems.some((i) => i.accounting_group_id === watchedGroup)))) && <SubsidyAllocationFields
            items={[
              ...(linked?.items.map((i) => ({ id: i.id, name: i.name ?? "閲覧できない項目", status: i.status, requested_amount: i.requested_amount ?? 0, approved_amount: null })) ?? []),
              ...availableItems.filter((i) => i.accounting_group_id === watchedGroup && !linked?.items.some((old) => old.id === i.id)),
              ...(purchasePreset && !availableItems.some((i) => i.id === purchasePreset.id) ? [purchasePreset] : []),
            ]}
            allocations={allocations} onChange={setAllocations} receiptAmount={Number(watchedAmount)} allowAdd={options.enabled} />}
          {linked && confirmed && !refunded && <label className="md:col-span-2 text-sm">変更すると受付中に戻り、再承認が必要です。変更理由（必須）<Input aria-label="変更理由" value={reason} onChange={(e) => setReason(e.target.value)} /></label>}
          {linked && refunded && <p role="alert">{purchaseErrorMessage("subsidy_transition_consult_required")}</p>}
        </div>

        {/* 領収書アップロード */}
        <div className="min-w-0 lg:min-h-full">
          <ReceiptUpload
            file={file}
            onFileChange={(next) => { setUploadedReceipt(null); setFile(next); }}
            existingUrl={initialData?.receipt_url}
            disabled={form.formState.isSubmitting || isUploading || walletSelectionUnavailable}
            error={uploadError}
            className="h-full lg:min-h-[24rem]"
            dropzoneClassName="lg:flex-1"
          />
        </div>

        <DialogFooter className="lg:col-span-2">
          <Button
            type="submit"
            className="w-full md:w-auto"
            disabled={form.formState.isSubmitting || isUploading || walletSelectionUnavailable}
          >
            {(form.formState.isSubmitting || isUploading) && (
              <Loader2 className="mr-2 h-4 w-4 animate-spin" aria-hidden="true" />
            )}
            {isUploading ? "画像を送信中..." : "登録する"}
          </Button>
        </DialogFooter>
      </form>
    </Form>
  );
}

// ---------------------------------------------------------------------------
// ダイアログラッパー
// ---------------------------------------------------------------------------

export function TransactionForm({
  categories,
  initialData,
  triggerButton,
  open: controlledOpen,
  onOpenChange: setControlledOpen,
  userRole,
  users,
  // Pure default for callers that pass no `users` (the 会計 option list is then
  // unused). Ledger, the only caller with `users`, passes the DB-backed ID.
  accountingUserId = ACCOUNTING_USER_ID_FALLBACK,
  financialAccounts,
  defaultFinancialAccountId,
  canSelectFinancialAccount,
  financialAccountLoadError,
  canChangeApprovalStatus,
  subsidyPurchaseEnabled, eligiblePurchaseItems, applicantSubsidyItems, purchasePreset, purchaseManagerContext,
}: Props) {
  const [internalOpen, setInternalOpen] = useState(false);
  const isControlled = controlledOpen !== undefined;
  const open = isControlled ? controlledOpen : internalOpen;
  const setOpen: (open: boolean) => void = isControlled
    ? (setControlledOpen ?? (() => {}))
    : setInternalOpen;

  // open が変わるたびに key を更新し、フォームをリマウントして deps 問題を回避 (B-4)
  const [formKey, setFormKey] = useState(0);
  const [uncertainOutcome, setUncertainOutcome] = useState(false);
  const handleOpenChange = (next: boolean, explicitDiscard = false) => {
    if (!next && !canClosePurchaseDraft(uncertainOutcome, explicitDiscard)) {
      toast.error("保存結果が不明なため、この画面を閉じるには下書きを明示的に破棄してください");
      return;
    }
    if (explicitDiscard) setUncertainOutcome(false);
    if (next) {
      setFormKey((k) => k + 1);
    }
    setOpen(next);
  };
  const discardUncertainDraft = () => handleOpenChange(false, true);

  return (
    <Dialog open={open} onOpenChange={handleOpenChange}>
      <DialogTrigger asChild>
        {triggerButton ? triggerButton : <Button>＋ 新規申請</Button>}
      </DialogTrigger>
      <DialogContent className={`${DIALOG_WIDTH_CLASS.form} max-h-[90vh] overflow-y-auto`}>
        <DialogHeader>
          <DialogTitle>
            {initialData ? "取引の編集" : "新規取引の登録"}
          </DialogTitle>
          <DialogDescription>
            領収書の内容を入力してください。
          </DialogDescription>
        </DialogHeader>

        {open && (
          <TransactionFormInner
            key={formKey}
            subsidyPurchaseEnabled={subsidyPurchaseEnabled}
            eligiblePurchaseItems={eligiblePurchaseItems}
            applicantSubsidyItems={applicantSubsidyItems}
            purchasePreset={purchasePreset}
            purchaseManagerContext={purchaseManagerContext}
            categories={categories}
            initialData={initialData}
            userRole={userRole}
            users={users}
            accountingUserId={accountingUserId}
            onClose={() => { setUncertainOutcome(false); setOpen(false); }}
            uncertainOutcome={uncertainOutcome}
            onUncertainOutcome={() => setUncertainOutcome(true)}
            onResolvedOutcome={() => setUncertainOutcome(false)}
            onDiscardUncertain={discardUncertainDraft}
            financialAccounts={financialAccounts}
            defaultFinancialAccountId={defaultFinancialAccountId}
            canSelectFinancialAccount={canSelectFinancialAccount}
            financialAccountLoadError={financialAccountLoadError}
            canChangeApprovalStatus={canChangeApprovalStatus}
          />
        )}
      </DialogContent>
    </Dialog>
  );
}
