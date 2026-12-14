/**
 * 操作ごとの権限判定（純粋関数）。
 *
 * すべての判定はここに集約し、Server Action・ページ・クライアントコンポーネントは
 * この関数を呼ぶ。サイドバーなどブラウザからも使うため server-only にしない。
 *
 * ロールの判定方法は DB の関数と揃える:
 *   - 管理者: roles.type = "admin"（is_admin()）
 *   - 会計: roles.name = "会計"（has_role('会計')）
 *   - 部長・副部長: roles.name
 * 部全体会計（type = "club"）の判定は他より先に行い、部長・副部長には
 * 部全体会計は閲覧のみを許可する。
 */

import { GROUP_TYPES, ROLE_NAMES_JA } from "./constants";
import type { RoleAccessContext } from "./types";
import { isConfirmedPurchase } from "@/lib/subsidy-purchase";

/** Minimal shape of an accounting group needed for permission checks. */
export type GroupRef = { id: string; type: string | null };

/** Minimal shape of a transaction needed for permission checks. */
export type TransactionRef = {
  created_by: string | null;
  approval_status: string | null;
  accounting_group_type?: string | null;
  transaction_kind?: string | null;
  subsidy_link?: { role: string } | null;
};

const PENDING = "pending";

// ---------------------------------------------------------------------------
// Roles
// ---------------------------------------------------------------------------

export function isAdmin(access: RoleAccessContext): boolean {
  return !isTier7(access) && access.isAdmin;
}

export function isTier7(access: RoleAccessContext): boolean {
  return access.isTier7;
}

export function isAccounting(access: RoleAccessContext): boolean {
  return !isTier7(access) && access.hasAccountingRole;
}

export function isAdminOrAccounting(access: RoleAccessContext): boolean {
  return !isTier7(access) && (access.isAdmin || access.hasAccountingRole);
}

export function canViewLedger(access: RoleAccessContext): boolean {
  return !isTier7(access);
}

export function canViewMembers(access: RoleAccessContext): boolean {
  return !isTier7(access);
}

export function canCreateApplications(access: RoleAccessContext): boolean {
  return !isTier7(access);
}

/** 管理者・会計・部長・副部長は部全体会計以外の全グループを扱える。 */
export function hasAllNonClubGroupAccess(access: RoleAccessContext): boolean {
  if (isTier7(access)) return false;
  return (
    isAdminOrAccounting(access) ||
    access.roles.some(
      (r) =>
        r.name === ROLE_NAMES_JA.CHAIR || r.name === ROLE_NAMES_JA.VICE_CHAIR,
    )
  );
}

export function hasRoleInGroup(
  access: RoleAccessContext,
  accountingGroupId: string,
): boolean {
  if (isTier7(access)) return false;
  return access.roles.some((r) => r.accountingGroupId === accountingGroupId);
}

// ---------------------------------------------------------------------------
// Accounting groups
// ---------------------------------------------------------------------------

export function isClubGroup(group: Pick<GroupRef, "type">): boolean {
  return group.type === GROUP_TYPES.CLUB;
}

/** type が general または未設定のグループは全員に公開する。 */
export function isOpenGroup(group: Pick<GroupRef, "type">): boolean {
  return group.type === GROUP_TYPES.GENERAL || group.type === null;
}

function canUseGroup(
  access: RoleAccessContext,
  group: GroupRef | null | undefined,
): boolean {
  if (isTier7(access)) return false;
  if (!group) return false;
  if (isClubGroup(group)) return isAdminOrAccounting(access);
  return (
    hasAllNonClubGroupAccess(access) ||
    isOpenGroup(group) ||
    hasRoleInGroup(access, group.id)
  );
}

/** 出納帳・グループ一覧の表示可否（アプリ側の判定。DB の SELECT は別）。 */
export function canViewGroup(
  access: RoleAccessContext,
  group: GroupRef | null | undefined,
): boolean {
  if (isTier7(access)) return false;
  if (group && isClubGroup(group)) return canViewClubLedger(access);
  return canUseGroup(access, group);
}

/** 取引をこのグループに登録・移動できるか。見つからないグループは不可。 */
export function canFileTransactionInGroup(
  access: RoleAccessContext,
  group: GroupRef | null | undefined,
): boolean {
  if (isTier7(access)) return false;
  return canUseGroup(access, group);
}

// ---------------------------------------------------------------------------
// Transactions
// ---------------------------------------------------------------------------

export type ApprovalDenialReason =
  | "forbidden"
  | "own_transaction"
  | "not_pending"
  | "past_fiscal_year";

export type ApprovalCheck =
  | { ok: true }
  | { ok: false; reason: ApprovalDenialReason };

/**
 * 通常の承認・却下（pending → approved / rejected）。
 * 承認者は管理者と会計のみ。自分の申請は誰も承認できない（管理者を含む）。
 * 過年度の取引は管理者のみ。
 */
export function checkTransactionApproval(
  access: RoleAccessContext,
  tx: TransactionRef,
  actorId: string,
  isCurrentFiscalYear: boolean,
): ApprovalCheck {
  if (isTier7(access)) return { ok: false, reason: "forbidden" };
  if (tx.transaction_kind === "transfer" || !isAdminOrAccounting(access)) {
    return { ok: false, reason: "forbidden" };
  }
  if (tx.created_by === actorId) return { ok: false, reason: "own_transaction" };
  if (tx.approval_status !== PENDING) return { ok: false, reason: "not_pending" };
  if (!isAdmin(access) && !isCurrentFiscalYear) {
    return { ok: false, reason: "past_fiscal_year" };
  }
  return { ok: true };
}

export function canApproveTransaction(
  access: RoleAccessContext,
  tx: TransactionRef,
  actorId: string,
  isCurrentFiscalYear: boolean,
): boolean {
  if (isTier7(access)) return false;
  return checkTransactionApproval(access, tx, actorId, isCurrentFiscalYear).ok;
}

/** 編集フォームを開けるか: 管理者・会計、または pending の自分の取引。 */
export function canEditTransaction(
  access: RoleAccessContext,
  tx: TransactionRef,
  actorId: string,
): boolean {
  if (isTier7(access)) return false;
  if (tx.transaction_kind === "transfer") return false;
  if (isAdminOrAccounting(access)) return true;
  return tx.created_by === actorId && tx.approval_status === PENDING;
}

/**
 * 編集フォームから承認項目（approval_status / approved_by / approved_at /
 * rejected_reason）を直接変更できるか。
 *   - 管理者: 常に可。自分の取引（変更前後どちらかで申請者が自分）の場合も可。
 *     DB の監査トリガーが変更履歴に `break_glass: "admin_self_row_correction"` を付け、
 *     変更履歴画面の「確認対象」で他の管理者・会計が確認する（#72）。
 *   - 会計: 自分の取引以外、かつ現年度のみ。
 */
export function canSetApprovalFieldsDirectly(
  access: RoleAccessContext,
  params: { isOwnRow: boolean; isCurrentFiscalYear: boolean },
): boolean {
  if (isTier7(access)) return false;
  if (isAdmin(access)) return true;
  return (
    isAccounting(access) && !params.isOwnRow && params.isCurrentFiscalYear
  );
}

/** 申請者・承認者の付け替えは管理者のみ。 */
export function canReassignTransactionPeople(access: RoleAccessContext): boolean {
  return !isTier7(access) && access.isAdmin;
}

/** Admins/accounting may delete any row; owners may delete pending rows. */
export function canDeleteTransaction(
  access: RoleAccessContext,
  tx: TransactionRef,
  actorId: string,
): boolean {
  if (isTier7(access)) return false;
  if (tx.transaction_kind === "transfer") return false;
  if (isAdminOrAccounting(access)) return true;
  return tx.created_by === actorId && tx.approval_status === PENDING;
}

// ---------------------------------------------------------------------------
// Budgets and groups
// ---------------------------------------------------------------------------

/** Only admins and accounting may open the audit-log viewer. */
export function canViewAuditLogs(access: RoleAccessContext): boolean {
  return isAdminOrAccounting(access);
}

/** 金庫の枚数（cash_counts）の閲覧・登録・編集・削除。DB の is_accounting_or_admin() と揃える。 */
export function canManageCashCounts(access: RoleAccessContext): boolean {
  return isAdminOrAccounting(access);
}

/** 予算管理ページを開けるか。 */
export function canViewBudgetPage(access: RoleAccessContext): boolean {
  return isAdminOrAccounting(access);
}

/** 予算の編集: 管理者は常に可、会計は現年度のみ、班長は不可。 */
export function canEditBudget(
  access: RoleAccessContext,
  fiscalYear: { isCurrent: boolean },
): boolean {
  if (isTier7(access)) return false;
  if (isAdmin(access)) return true;
  return isAccounting(access) && fiscalYear.isCurrent;
}

export function canCreateFiscalYear(access: RoleAccessContext): boolean {
  return isAdminOrAccounting(access);
}

/** グループの作成・有効化切り替え・年度データ削除。 */
export function canManageGroups(access: RoleAccessContext): boolean {
  return isAdminOrAccounting(access);
}

// ---------------------------------------------------------------------------
// Subsidies, members, club ledger
// ---------------------------------------------------------------------------

export function canManageSubsidies(access: RoleAccessContext): boolean {
  return isAdminOrAccounting(access);
}

export function canAccessSubsidyConversion(access: RoleAccessContext): boolean {
  return !access.isTier7 && canManageSubsidies(access);
}

/** Admins and accounting may soft-delete subsidy items. */
export function canSoftDeleteSubsidyItems(access: RoleAccessContext): boolean {
  return isAdminOrAccounting(access);
}

export function canManageMembers(access: RoleAccessContext): boolean {
  return !isTier7(access) && access.canManageMembers;
}

/** 部全体会計の閲覧: 管理者・会計・部長・副部長。 */
export function canViewClubLedger(access: RoleAccessContext): boolean {
  return !isTier7(access) && hasAllNonClubGroupAccess(access);
}

/** 部全体会計の取引作成・編集、資金移動: 会計と管理者のみ。 */
export function canCreateClubTransaction(access: RoleAccessContext): boolean {
  return isAdminOrAccounting(access);
}

/** Wallet selection is available to accountants and admins, never Tier 7. */
export function canSelectTransactionWallet(access: RoleAccessContext): boolean {
  return isAdminOrAccounting(access);
}

/** A wallet correction by accounting is limited to rows whose old and new
 * fiscal years are both known current years. Admins may correct any year. */
export function canChangeTransactionWallet(
  access: RoleAccessContext,
  fiscalYears: { storedIsCurrent: boolean; newIsCurrent: boolean },
): boolean {
  if (isTier7(access)) return false;
  if (isAdmin(access)) return true;
  return (
    isAccounting(access) &&
    fiscalYears.storedIsCurrent &&
    fiscalYears.newIsCurrent
  );
}

/** 財布マスタの管理: 管理者のみ。 */
export function canManageFinancialAccounts(access: RoleAccessContext): boolean {
  return !isTier7(access) && access.isAdmin;
}

// ---------------------------------------------------------------------------
// Ledger rows (UI)
// ---------------------------------------------------------------------------

export type TransactionRowPermissions = {
  canEdit: boolean;
  canDelete: boolean;
  canApprove: boolean;
  canChangeApprovalStatus: boolean;
};

const NO_ROW_PERMISSIONS: TransactionRowPermissions = {
  canEdit: false,
  canDelete: false,
  canApprove: false,
  canChangeApprovalStatus: false,
};

/**
 * Per-row flags for the ledger tables, from the same predicates the Server
 * Actions use. A read-only view (past fiscal year for non-admins) allows
 * nothing. Admins and accounting can delete from the ledger; owners delete their
 * pending rows from 経費申請.
 */
export function getTransactionRowPermissions(
  access: RoleAccessContext,
  tx: TransactionRef,
  context: {
    actorId: string | undefined;
    isCurrentFiscalYear: boolean;
    isReadOnly: boolean;
  },
): TransactionRowPermissions {
  if (isTier7(access)) return NO_ROW_PERMISSIONS;
  if (context.isReadOnly || !context.actorId || tx.transaction_kind === "transfer") {
    return NO_ROW_PERMISSIONS;
  }
  // Grant transactions change only through the PR7 grant operations on
  // /subsidies/manage; no ordinary edit, delete or approval affordance.
  if (tx.subsidy_link?.role === "grant") return NO_ROW_PERMISSIONS;
  if (
    tx.accounting_group_type === GROUP_TYPES.CLUB &&
    !canCreateClubTransaction(access)
  ) {
    return NO_ROW_PERMISSIONS;
  }
  const actorId = context.actorId;
  return {
    canEdit: tx.subsidy_link?.role === "purchase" ? canEditLinkedPurchase(access, tx, actorId) : canEditTransaction(access, tx, actorId),
    canDelete: isAdminOrAccounting(access) && (tx.subsidy_link?.role !== "purchase" || canDeleteLinkedPurchase(access, tx, actorId)),
    canApprove: canApproveTransaction(
      access,
      tx,
      actorId,
      context.isCurrentFiscalYear,
    ),
    canChangeApprovalStatus: tx.subsidy_link?.role !== "purchase" && canSetApprovalFieldsDirectly(access, {
      isOwnRow: tx.created_by === actorId,
      isCurrentFiscalYear: context.isCurrentFiscalYear,
    }),
  };
}

export type TransferRowPermissions = { canEdit: boolean; canDelete: boolean };

/**
 * A transfer (資金移動) is edited or deleted as one unit through the
 * update_transfer / delete_transfer RPCs, never leg by leg. Admins may act on
 * any fiscal year; accounting only on the current one. SQL rechecks both.
 */
export function getTransferRowPermissions(
  access: RoleAccessContext,
  context: { isCurrentFiscalYear: boolean; isReadOnly: boolean },
): TransferRowPermissions {
  const denied = { canEdit: false, canDelete: false };
  if (!isAdminOrAccounting(access) || context.isReadOnly) return denied;
  if (isAdmin(access) || context.isCurrentFiscalYear) {
    return { canEdit: true, canDelete: true };
  }
  return denied;
}

/** Linked decisions never permit administrative self-approval. SQL rechecks FY/state. */
export function canDecideLinkedPurchase(access: RoleAccessContext, tx: TransactionRef, actorId: string): boolean {
  return isAdminOrAccounting(access) && tx.created_by !== actorId &&
    tx.transaction_kind !== "transfer" && ["pending", "approved"].includes(tx.approval_status ?? "");
}
export function canEditLinkedPurchase(access: RoleAccessContext, tx: TransactionRef, actorId: string): boolean {
  return !["refunded", "rejected", "received"].includes(tx.approval_status ?? "") && canEditTransaction(access, tx, actorId);
}
export function canDeleteLinkedPurchase(access: RoleAccessContext, tx: TransactionRef, actorId: string): boolean {
  return tx.approval_status !== "refunded" && canDeleteTransaction(access, tx, actorId);
}
export function canLinkExistingPurchase(access: RoleAccessContext): boolean {
  return isAdminOrAccounting(access);
}
/** What the 「支援金品目に紐付け」 row action needs to know about an expense (issue #215). */
export type OwnExpenseLinkRef = TransactionRef & {
  amount: number;
  /** Legacy single-item FK: such an expense cannot be linked (the RPC refuses it). */
  subsidy_item_id?: string | null;
  /** Unknown (undefined) fails closed: the RPC refuses past-year changes for non-admins. */
  isCurrentFiscalYear?: boolean;
};

/**
 * Whether the actor may link their own pending expense to subsidy items after
 * filing (issue #215): the creator's still-pending, plain expense with no
 * purchase link, current year only. A mirror of the applicant branch of
 * `link_existing_subsidy_purchase`; SQL stays authoritative and also checks the
 * items (own, linkable, same group), the receipt and the expected versions.
 */
export function canLinkOwnExpenseToSubsidy(
  access: RoleAccessContext,
  tx: OwnExpenseLinkRef,
  actorId: string,
  context: { enabled: boolean },
): boolean {
  if (isTier7(access) || !context.enabled || !actorId) return false;
  if (tx.created_by !== actorId || tx.approval_status !== PENDING) return false;
  if (tx.amount >= 0 || (tx.transaction_kind ?? "expense") !== "expense") return false;
  if (tx.subsidy_link || tx.subsidy_item_id) return false;
  return tx.isCurrentFiscalYear === true;
}
/** What 「支援金の紐付けを外す」 needs to know about an expense: its purchase link, the items on it and its approval evidence. */
export type UnlinkSubsidyRef = TransactionRef & {
  subsidy_link?: { role: string; items: readonly unknown[] } | null;
  approved_by?: string | null;
  approved_at?: string | null;
  /** Only an explicit `false` hides the action from non-admins; unknown is left to the RPC. */
  isCurrentFiscalYear?: boolean;
};

/**
 * Whether the actor may remove every subsidy link of a 経費申請 so that it stays as an ordinary
 * expense (issue #215 B2). The creator may do it while the expense is still pending; 会計 / admin
 * also while it is confirmed (approved, or legacy accepted with a recorded approver, as in the
 * sibling purchase RPCs; the approval is kept and the dialog asks for a reason). Refunded,
 * rejected and every other state are refused. A mirror of `unlink_subsidy_purchase`: SQL stays
 * authoritative and also checks the items (own items for the creator, 未執行 / 領収書受領済 /
 * filed items refused), the past-year rule and the expected versions. The linked-ledger flag is
 * deliberately not required, as for deleting a linked purchase.
 */
export function canUnlinkSubsidyPurchase(access: RoleAccessContext, tx: UnlinkSubsidyRef, actorId: string): boolean {
  if (isTier7(access) || !actorId) return false;
  if (tx.subsidy_link?.role !== "purchase" || tx.subsidy_link.items.length === 0) return false;
  if (tx.transaction_kind === "transfer") return false;
  if (tx.isCurrentFiscalYear === false && !isAdmin(access)) return false;
  if (isAdminOrAccounting(access)) {
    return tx.approval_status === PENDING || (tx.approval_status !== "refunded" && isConfirmedPurchase(tx));
  }
  return tx.created_by === actorId && tx.approval_status === PENDING;
}
/**
 * Admin-only correction of a refunded linked purchase (PR6). Self-involvement
 * is allowed (PR6 Q2 = B); the RPC flags it in the audit and the dry-run.
 */
export function canCorrectLinkedPurchase(access: RoleAccessContext, tx: TransactionRef): boolean {
  return isAdmin(access) && tx.transaction_kind !== "transfer" && tx.approval_status === "refunded"
    && tx.subsidy_link?.role === "purchase";
}
