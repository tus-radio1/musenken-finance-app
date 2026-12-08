"use client";

/**
 * 支援金管理画面: オーケストレーター
 * 状態管理とビジネスロジックを保持し、表示は子コンポーネントに委譲する。
 */

import { useState, useMemo } from "react";
import { useRouter } from "next/navigation";
import {
  updateSubsidyStatus,
  updateSubsidyItem,
  deleteSubsidyItem,
} from "./actions";
import { useReceiptUpload } from "@/components/receipt/use-receipt-upload";
import { toast } from "sonner";
import { dateInputValueToJstTimestamp, toDateInputValue } from "@/lib/date";

import { ManageFilterBar } from "./_components/manage-filter-bar";
import { ManageMobileCardList } from "./_components/manage-mobile-card-list";
import { ManageDesktopTable } from "./_components/manage-desktop-table";
import { ManageEditDialog } from "./_components/manage-edit-dialog";
import type { SubsidyItem, SortKey, SortOrder, EditFormState } from "./_components/types";
import { ConfirmDialog } from "@/components/feedback/confirm-dialog";
import { SubsidyStatusGuide } from "@/components/subsidy/subsidy-status-guide";
import { StatusChangeDialog, type StatusChangeTarget } from "./_components/status-change-dialog";
import { LinkedItemDetail } from "./_components/linked-item-detail";
import type { ItemFiling, LinkedItemDetail as LinkedItemDetailData } from "@/lib/subsidy-filing-data";
import type { LinkedStatusContext } from "@/lib/subsidy-status";

export function SubsidiesManageClientPage({
  initialData,
  profiles,
  accountingGroups = [],
  isAdmin = false,
  isReadOnly = false,
  linkedDetails = {},
  linkedFilings = {},
}: {
  initialData: SubsidyItem[];
  profiles: { id: string; name: string }[];
  accountingGroups?: { id: string; name: string }[];
  isAdmin?: boolean;
  isReadOnly?: boolean;
  /** Linked items only; null when the read failed. */
  linkedDetails?: Record<string, LinkedItemDetailData> | null;
  linkedFilings?: Record<string, ItemFiling[]> | null;
}) {
  const ACCOUNTING_USER_ID =
    process.env.NEXT_PUBLIC_ACCOUNTING_SYSTEM_USER_ID ??
    "9701edd2-bd9d-4d57-9dd6-7235686103bf";

  const augmentedProfiles = profiles.some(
    (p) => p.id === ACCOUNTING_USER_ID,
  )
    ? profiles
    : [
        { id: ACCOUNTING_USER_ID, name: "会計" },
        ...profiles,
      ];

  // --- フィルタ・ソート状態 ---
  const router = useRouter();
  const [items, setItems] = useState<SubsidyItem[]>(initialData);
  const [previousInitialData, setPreviousInitialData] = useState(initialData);
  if (initialData !== previousInitialData) {
    setPreviousInitialData(initialData);
    setItems(initialData);
  }
  const [pendingStatusChange, setPendingStatusChange] = useState<StatusChangeTarget | null>(null);
  const [selectedCategory, setSelectedCategory] = useState<string>("all");
  const [selectedTerm, setSelectedTerm] = useState<string>("all");
  const [searchQuery, setSearchQuery] = useState("");
  const [selectedApplicant, setSelectedApplicant] = useState<string>("all");
  const [selectedStatus, setSelectedStatus] = useState<string>("all");
  const [sortKey, setSortKey] = useState<SortKey>("created_at");
  const [sortOrder, setSortOrder] = useState<SortOrder>("desc");

  // --- UI展開状態 ---
  const [openCards, setOpenCards] = useState<Set<string>>(new Set());
  const [openDetailRows, setOpenDetailRows] = useState<Set<string>>(new Set());

  // --- 編集ダイアログ状態 ---
  const [editingItem, setEditingItem] = useState<SubsidyItem | null>(null);
  const [deleteTargetId, setDeleteTargetId] = useState<string | null>(null);
  const [isSubmitting, setIsSubmitting] = useState(false);
  const [editForm, setEditForm] = useState<EditFormState>({
    category: "",
    term: "1",
    accounting_group_id: "",
    expense_type: "",
    name: "",
    applicant_id: "",
    requested_amount: 0,
    calculated_amount: 0,
    actual_amount: 0,
    created_at: "",
    receipt_date: "",
    receipt_url: "",
    remarks: "",
    usage_period: "",
    justification: "",
    evidence_url: "",
  });
  const { file, setFile, upload, withSubmission, error: uploadError } = useReceiptUpload();
  const { file: evidenceFile, setFile: setEvidenceFile, upload: uploadEvidence, withSubmission: withEvidenceSubmission, error: evidenceUploadError } = useReceiptUpload();

  // --- トグル・ソートハンドラ ---
  const toggleCard = (id: string) => {
    setOpenCards((prev) => {
      const next = new Set(prev);
      if (next.has(id)) {
        next.delete(id);
      } else {
        next.add(id);
      }
      return next;
    });
  };

  const toggleDetailRow = (id: string) => {
    setOpenDetailRows((prev) => {
      const next = new Set(prev);
      if (next.has(id)) {
        next.delete(id);
      } else {
        next.add(id);
      }
      return next;
    });
  };

  const handleSortToggle = (key: SortKey) => {
    if (sortKey === key) {
      setSortOrder((prev) => (prev === "desc" ? "asc" : "desc"));
    } else {
      setSortKey(key);
      setSortOrder("desc");
    }
  };

  // --- フィルタリング・ソート ---
  const filteredItems = useMemo(() => {
    const normalizedQuery = searchQuery.toLowerCase().trim();

    const filtered = items.filter((item) => {
      if (selectedCategory !== "all" && item.category !== selectedCategory)
        return false;
      if (selectedTerm !== "all" && item.term.toString() !== selectedTerm)
        return false;
      if (normalizedQuery && !item.name.toLowerCase().includes(normalizedQuery))
        return false;
      if (selectedApplicant !== "all" && item.applicant_id !== selectedApplicant)
        return false;
      if (selectedStatus !== "all" && item.status !== selectedStatus)
        return false;
      return true;
    });

    const sorted = [...filtered].sort((a, b) => {
      let cmp = 0;
      if (sortKey === "created_at") {
        cmp = new Date(a.created_at).getTime() - new Date(b.created_at).getTime();
      } else {
        cmp = a.requested_amount - b.requested_amount;
      }
      return sortOrder === "asc" ? cmp : -cmp;
    });

    return sorted;
  }, [
    items,
    selectedCategory,
    selectedTerm,
    searchQuery,
    selectedApplicant,
    selectedStatus,
    sortKey,
    sortOrder,
  ]);

  // --- 購入連携 (PR6) ---
  // Unknown link facts leave every linked target as a consult hint (fail closed).
  const getLinkedContext = (item: SubsidyItem): LinkedStatusContext | null => {
    if (item.ledger_mode !== "linked") return null;
    const detail = linkedDetails?.[item.id];
    if (!detail) return null;
    return {
      filingLocked: item.filing_locked,
      hasPurchaseLinks: detail.purchaseLinkCount > 0,
      hasGrantLinks: detail.grantLinkCount > 0,
    };
  };
  // Links of any role lock the group, applicant and amount (the server guard
  // counts both roles); unknown link facts lock them (fail closed).
  const hasItemLinks = (item: SubsidyItem): boolean => {
    if (item.ledger_mode !== "linked") return false;
    const detail = linkedDetails?.[item.id];
    if (!detail) return true;
    return detail.purchaseLinkCount + detail.grantLinkCount > 0;
  };
  const renderLinkedDetail = (item: SubsidyItem) => item.ledger_mode !== "linked" ? null : (
    <LinkedItemDetail
      itemName={item.name}
      detail={linkedDetails?.[item.id] ?? null}
      filings={linkedFilings ? linkedFilings[item.id] ?? [] : null}
      canCorrect={isAdmin && !isReadOnly}
    />
  );

  // --- ステータス変更 ---
  const handleStatusChange = (id: string, newStatus: SubsidyItem["status"]) => {
    const item = items.find((currentItem) => currentItem.id === id);
    if (!item || item.status === newStatus) return;
    setPendingStatusChange({ item, status: newStatus });
  };

  const runSubsidyStatusAction = async (input: Parameters<typeof updateSubsidyStatus>[0]) => {
    const result = await updateSubsidyStatus(input);
    return { result: result.success ? result.result : undefined, error: result.error, errorKey: result.errorKey };
  };

  // --- 編集開始 ---
  const handleEditClick = (item: SubsidyItem) => {
    setEditForm({
      category: item.category,
      term: item.term.toString(),
      accounting_group_id: item.accounting_group_id || "",
      expense_type: item.expense_type,
      name: item.name,
      applicant_id: item.applicant_id,
      requested_amount: item.requested_amount,
      calculated_amount: item.calculated_amount,
      actual_amount: item.actual_expense || 0,
      created_at: toDateInputValue(item.created_at),
      receipt_date: toDateInputValue(item.receipt_date),
      receipt_url: item.receipt_url || "",
      remarks: item.remarks || "",
      usage_period: item.usage_period || "",
      justification: item.justification || "",
      evidence_url: item.evidence_url || "",
    });
    setFile(null);
    setEvidenceFile(null);
    setEditingItem(item);
  };

  // --- 編集送信 ---
  const handleEditSubmit = async () => withSubmission(() => withEvidenceSubmission(async () => {
    if (!editingItem) return;
    setIsSubmitting(true);

    let uploadedReceiptUrl = editingItem.receipt_url;

    if (file) {
      const uploaded = await upload();
      if (uploaded.error !== undefined) {
        toast.error(uploaded.error);
        setIsSubmitting(false);
        return;
      }
      uploadedReceiptUrl = uploaded.filePath;
    }

    let uploadedEvidenceUrl = editingItem.evidence_url;

    if (evidenceFile) {
      const uploaded = await uploadEvidence();
      if (uploaded.error !== undefined) {
        toast.error(uploaded.error);
        setIsSubmitting(false);
        return;
      }
      uploadedEvidenceUrl = uploaded.filePath;
    }

    // A filed item accepts only 備考 (PR6 filing freeze).
    const result = editingItem.filing_locked ? await updateSubsidyItem(editingItem.id, { remarks: editForm.remarks }) : await updateSubsidyItem(editingItem.id, {
      category: editForm.category,
      term: parseInt(editForm.term, 10),
      accounting_group_id: editForm.accounting_group_id || undefined,
      expense_type: editForm.expense_type,
      name: editForm.name,
      applicant_id: editForm.applicant_id,
      requested_amount: editForm.requested_amount,
      approved_amount: editForm.calculated_amount,
      actual_amount: editForm.actual_amount,
      created_at: editForm.created_at
        ? dateInputValueToJstTimestamp(editForm.created_at)
        : undefined,
      receipt_date: editForm.receipt_date || null,
      receipt_url: uploadedReceiptUrl,
      remarks: editForm.remarks,
      usage_period: editForm.usage_period || null,
      justification: editForm.justification || null,
      evidence_url: uploadedEvidenceUrl,
    });

    setIsSubmitting(false);

    if (result.error) {
      toast.error(result.error);
    } else if (editingItem.filing_locked) {
      toast.success("申請情報を更新しました");
      setItems((prev) => prev.map((i) => i.id === editingItem.id
        ? { ...i, version: result.version ?? i.version, remarks: editForm.remarks }
        : i));
      setEditingItem(null);
    } else {
      toast.success("申請情報を更新しました");
      const updatedProfile = augmentedProfiles.find(
        (p) => p.id === editForm.applicant_id,
      );
      const updatedGroup = accountingGroups.find(
        (g) => g.id === editForm.accounting_group_id,
      );

      setItems((prev) =>
        prev.map((i) =>
          i.id === editingItem.id
            ? {
                ...i,
                ...editForm,
                version: result.version ?? i.version,
                approved_amount: editForm.calculated_amount,
                calculated_amount: editForm.calculated_amount,
                term: parseInt(editForm.term, 10),
                actual_expense: editForm.actual_amount,
                applicant_name: updatedProfile
                  ? updatedProfile.name
                  : i.applicant_name,
                accounting_group_name: updatedGroup
                  ? updatedGroup.name
                  : i.accounting_group_name,
                created_at: editForm.created_at
                  ? dateInputValueToJstTimestamp(editForm.created_at)
                  : i.created_at,
                receipt_date: editForm.receipt_date || null,
                receipt_url: uploadedReceiptUrl,
                remarks: editForm.remarks,
                usage_period: editForm.usage_period || null,
                justification: editForm.justification || null,
                evidence_url: uploadedEvidenceUrl,
              }
            : i,
        ),
      );
      setEditingItem(null);
      setFile(null);
      setEvidenceFile(null);
    }
  }));

  // --- 削除 ---
  const handleDelete = (id: string) => {
    setDeleteTargetId(id);
  };

  const handleConfirmDelete = async () => {
    if (!deleteTargetId) return;
    setIsSubmitting(true);
    try {
      const result = await deleteSubsidyItem(deleteTargetId);
      if (result.error) {
        toast.error(result.error);
      } else {
        toast.success("申請を削除しました");
        setItems((prev) => prev.filter((i) => i.id !== deleteTargetId));
        setEditingItem(null);
      }
    } catch {
      toast.error("申請の削除に失敗しました");
    } finally {
      setIsSubmitting(false);
      setDeleteTargetId(null);
    }
  };

  const handleEditDialogClose = () => {
    setEditingItem(null);
    setFile(null);
    setEvidenceFile(null);
  };

  return (
    <div className="space-y-6">
      <StatusChangeDialog
        key={pendingStatusChange
          ? `${pendingStatusChange.item.id}:${pendingStatusChange.item.version}:${pendingStatusChange.status}`
          : "closed"}
        target={pendingStatusChange}
        onOpenChange={(open) => { if (!open) setPendingStatusChange(null); }}
        onDryRun={runSubsidyStatusAction}
        onExecute={runSubsidyStatusAction}
        onSuccess={() => {
          setPendingStatusChange(null);
          toast.success("ステータスを更新しました");
          router.refresh();
        }}
        onConflict={() => {
          setPendingStatusChange(null);
          toast.error("申請が更新されています。再読み込みして、あらためて状況変更を確認してください");
          router.refresh();
        }}
      />

      <SubsidyStatusGuide />

      {/* フィルタバー */}
      <ManageFilterBar
        searchQuery={searchQuery}
        onSearchQueryChange={setSearchQuery}
        selectedCategory={selectedCategory}
        onCategoryChange={setSelectedCategory}
        selectedTerm={selectedTerm}
        onTermChange={setSelectedTerm}
        selectedApplicant={selectedApplicant}
        onApplicantChange={setSelectedApplicant}
        selectedStatus={selectedStatus}
        onStatusChange={setSelectedStatus}
        sortKey={sortKey}
        sortOrder={sortOrder}
        onSortToggle={handleSortToggle}
        profiles={augmentedProfiles}
      />

      {/* モバイルカード一覧 (xl未満) */}
      <div className="xl:hidden space-y-3">
        <ManageMobileCardList
          filteredItems={filteredItems}
          getLinkedContext={getLinkedContext}
          renderLinkedDetail={renderLinkedDetail}
          openCards={openCards}
          onToggleCard={toggleCard}
          onStatusChange={handleStatusChange}
          onEditClick={handleEditClick}
          isReadOnly={isReadOnly}
        />
      </div>

      {/* デスクトップテーブル (xl以上) */}
      <ManageDesktopTable
        filteredItems={filteredItems}
        getLinkedContext={getLinkedContext}
        renderLinkedDetail={renderLinkedDetail}
        openDetailRows={openDetailRows}
        onToggleDetailRow={toggleDetailRow}
        onStatusChange={handleStatusChange}
        onEditClick={handleEditClick}
        onSortToggle={handleSortToggle}
        sortKey={sortKey}
        sortOrder={sortOrder}
        isReadOnly={isReadOnly}
      />

      {/* 編集ダイアログ */}
      <ManageEditDialog
        editingItem={editingItem}
        onClose={handleEditDialogClose}
        editForm={editForm}
        onEditFormChange={setEditForm}
        onSubmit={handleEditSubmit}
        onDelete={handleDelete}
        isSubmitting={isSubmitting}
        uploadError={uploadError}
        evidenceUploadError={evidenceUploadError}
        isAdmin={isAdmin}
        linkedContentLocked={editingItem ? hasItemLinks(editingItem) : false}
        profiles={augmentedProfiles}
        accountingGroups={accountingGroups}
        file={file}
        onFileChange={setFile}
        evidenceFile={evidenceFile}
        onEvidenceFileChange={setEvidenceFile}
      />
      <ConfirmDialog
        open={deleteTargetId !== null}
        onOpenChange={(open) => !open && setDeleteTargetId(null)}
        title="申請を削除しますか？"
        description="この操作は元に戻せません。選択した申請を削除します。"
        confirmLabel="削除する"
        destructive
        pending={isSubmitting}
        onConfirm={handleConfirmDelete}
      />
    </div>
  );
}
