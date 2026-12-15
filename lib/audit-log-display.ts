import { z } from "zod";
import type { Json } from "@/lib/database.types";
import { formatCurrency } from "@/lib/format";
import { JPY_DENOMINATIONS, jpyTotal, type JpyQuantities } from "@/lib/cash-count";
import { getStatusDisplay } from "@/lib/status-display";
import { financialAccountTypeLabel } from "@/lib/financial-accounts";

export const AUDIT_PAGE_SIZE = 50;
export const AUDIT_TABLE_LABELS = {
  transactions: "取引",
  subsidy_items: "支援金",
  subsidy_item_links: "支援金の紐づけ",
  profiles: "部員",
  budgets: "予算",
  accounting_groups: "会計グループ",
  fiscal_years: "会計年度",
  roles: "役職",
  user_roles: "役職割当",
  financial_accounts: "財布",
  system_config: "システム設定",
  cash_counts: "金庫の枚数",
} as const;
export const AUDIT_ACTION_LABELS = {
  INSERT: "登録", UPDATE: "更新", DELETE: "削除", SOFT_DELETE: "論理削除",
} as const;
/** `new_data.break_glass` value written by private.audit_row_change() (and by legacy app rows). */
export const AUDIT_BREAK_GLASS_MARKER = "admin_self_row_correction";
export const AUDIT_FLAG_LABELS = { break_glass: "管理者の自己修正（要確認）" } as const;
/** Fields shown in the break-glass review summary, in display order. */
export const AUDIT_APPROVAL_FIELD_LABELS: Record<string, string> = {
  created_by: "申請者",
  approval_status: "承認ステータス",
  approved_by: "承認者",
  approved_at: "承認日時",
  rejected_reason: "却下理由",
};

export function auditActorDisplay(
  actorKind: string,
  actorLabel: string | null,
  actorName?: string,
): string {
  if (actorKind === "system") return `システム (${actorLabel ?? "不明"})`;
  if (actorName) return actorName;
  return actorKind === "service" ? "サービス" : "不明";
}

const optionalParam = <T extends z.ZodType>(schema: T) =>
  z.preprocess((value) => value === "" ? undefined : value, schema.optional());

export const auditLogParamsSchema = z.object({
  page: z.preprocess((value) => value === "" ? undefined : value,
    z.coerce.number().int().min(1).max(1_000_000).default(1)),
  table: optionalParam(z.enum(Object.keys(AUDIT_TABLE_LABELS) as [keyof typeof AUDIT_TABLE_LABELS, ...(keyof typeof AUDIT_TABLE_LABELS)[]])),
  action: optionalParam(z.enum(["INSERT", "UPDATE", "DELETE", "SOFT_DELETE"])),
  actor: optionalParam(z.string().uuid()),
  flag: optionalParam(z.enum(["break_glass"])),
  from: optionalParam(z.string().date()),
  to: optionalParam(z.string().date()),
}).refine((value) => !value.from || !value.to || value.from <= value.to, {
  message: "開始日は終了日以前にしてください", path: ["to"],
});
export type AuditLogParams = z.infer<typeof auditLogParamsSchema>;

/** Inclusive date filters are interpreted in JST, independent of server timezone. */
export function auditDateBounds(params: Pick<AuditLogParams, "from" | "to">): {
  from?: string; until?: string;
} {
  return {
    from: params.from ? new Date(`${params.from}T00:00:00+09:00`).toISOString() : undefined,
    until: params.to ? new Date(new Date(`${params.to}T00:00:00+09:00`).getTime() + 86_400_000).toISOString() : undefined,
  };
}

export function auditPageHref(params: AuditLogParams, page: number): string {
  const query = new URLSearchParams();
  for (const [key, value] of Object.entries({ ...params, page })) {
    if (value !== undefined) query.set(key, String(value));
  }
  return `/audit-logs?${query}`;
}

function asRecord(data: Json | undefined): Record<string, Json | undefined> {
  return data && typeof data === "object" && !Array.isArray(data) ? data : {};
}

/** True when the row carries the admin self-row correction (break-glass) marker. */
export function isBreakGlassAuditLog(newData: Json): boolean {
  return asRecord(newData).break_glass === AUDIT_BREAK_GLASS_MARKER;
}

/** Legacy app rows written before the UPDATE ran: the attempt may have failed. */
export function isLegacyIntentAuditLog(newData: Json): boolean {
  return asRecord(newData).phase === "intent";
}

/** Sort object keys recursively: JSON object key order is not a change. */
function canonical(value: Json | undefined): string {
  if (value === undefined) return "undefined";
  if (Array.isArray(value)) return `[${value.map(canonical).join(",")}]`;
  if (value !== null && typeof value === "object") {
    return `{${Object.keys(value).sort().map((key) => `${JSON.stringify(key)}:${canonical(value[key])}`).join(",")}}`;
  }
  return JSON.stringify(value);
}

export type AuditFieldChange = { key: string; before: Json | undefined; after: Json | undefined };

export function auditChangedFields(oldData: Json, newData: Json): AuditFieldChange[] {
  const before = asRecord(oldData);
  const after = asRecord(newData);
  return [...new Set([...Object.keys(before), ...Object.keys(after)])].sort()
    .filter((key) => key !== "_rpc")
    .filter((key) => canonical(before[key]) !== canonical(after[key]))
    .map((key) => ({ key, before: before[key], after: after[key] }));
}

/** Changed approval-related fields, in the fixed order of AUDIT_APPROVAL_FIELD_LABELS. */
export function auditApprovalChanges(oldData: Json, newData: Json): AuditFieldChange[] {
  const changes = auditChangedFields(oldData, newData);
  return Object.keys(AUDIT_APPROVAL_FIELD_LABELS).flatMap((key) =>
    changes.filter((change) => change.key === key));
}

export function auditValueText(value: Json | undefined): string {
  if (value === undefined) return "（なし）";
  return typeof value === "string" ? value : JSON.stringify(value);
}

/** Japanese names of the wallet (financial_accounts) columns shown in the change details. */
const FINANCIAL_ACCOUNT_FIELD_LABELS: Record<string, string> = {
  name: "名前",
  type: "種別",
  is_active: "状態",
  display_order: "並び順",
};

/** Label of a changed field in the change details; tables without a label map show the column name. */
export function auditFieldLabel(table: string, key: string): string {
  if (table === "financial_accounts" && FINANCIAL_ACCOUNT_FIELD_LABELS[key]) {
    return `${FINANCIAL_ACCOUNT_FIELD_LABELS[key]}（${key}）`;
  }
  return key;
}

/** Value of a changed field in the change details; wallet state and type are shown in Japanese. */
export function auditFieldValueText(table: string, key: string, value: Json | undefined): string {
  if (table === "financial_accounts") {
    if (key === "is_active" && typeof value === "boolean") return value ? "有効" : "停止中";
    if (key === "type" && typeof value === "string") return financialAccountTypeLabel(value);
  }
  return auditValueText(value);
}

/** Summary of a wallet change: name, type, and what an update did (rename, stop, resume). */
function financialAccountSummary(oldData: Json, newData: Json, recordId: string): string {
  const before = asRecord(oldData);
  const after = asRecord(newData);
  const data = { ...before, ...after };
  const name = typeof data.name === "string" && data.name ? data.name : recordId;
  const type = typeof data.type === "string" ? financialAccountTypeLabel(data.type) : undefined;
  const changes: string[] = [];
  if (oldData && newData) {
    if (typeof before.name === "string" && before.name !== after.name) {
      changes.push(`名前の変更: ${before.name} → ${auditValueText(after.name)}`);
    }
    if (typeof before.is_active === "boolean" && typeof after.is_active === "boolean"
      && before.is_active !== after.is_active) {
      changes.push(after.is_active ? "再開" : "停止");
    }
  }
  return [name, type, ...changes].filter((part) => part !== undefined).join(" / ");
}

/** PR6 linked status metadata: filing record and partial acknowledgement. */
function linkedStatusDetails(rpc: Record<string, Json | undefined>): string {
  const details: string[] = [];
  if (typeof rpc.filing_no === "number") details.push(`提出記録 第${rpc.filing_no}回`);
  // `_input` (6c) is the acknowledgement actually given; older rows only carry
  // the effective `partial_purchase_confirmed`.
  const confirmed = "partial_purchase_confirmed_input" in rpc
    ? rpc.partial_purchase_confirmed_input
    : rpc.partial_purchase_confirmed;
  if (confirmed === true) details.push("一部購入を確認");
  return details.map((detail) => ` / ${detail}`).join("");
}

/** Japanese names of the PR7 grant RPCs (`_rpc.name`). */
export const GRANT_RPC_LABELS: Record<string, string> = {
  create_subsidy_grant: "支援課入金の登録",
  confirm_subsidy_grant: "支援課入金の確認",
  cancel_subsidy_grant: "未確認入金の取消",
  complete_subsidy_grant_items: "記録済み入金で受領完了",
  void_subsidy_grant: "入金確認の記録訂正",
};

function completionCount(value: Json | undefined): number {
  if (!Array.isArray(value)) return 0;
  return value.filter((row) => !!row && typeof row === "object" && !Array.isArray(row) && row.complete === true).length;
}

/** Details of a grant semantic event: reason, completions, acknowledgements, self-involvement. */
function grantRpcDetails(rpc: Record<string, Json | undefined>, name: string): string[] {
  const details: string[] = [];
  if (name === "confirm_subsidy_grant") {
    const completed = completionCount(rpc.completion_flags);
    details.push(completed > 0 ? `受領完了 ${completed}品目` : "分割入金として確認");
    if (rpc.overpayment_confirmed === true) details.push("超過入金を確認");
  }
  if (name === "void_subsidy_grant") {
    if (rpc.recording_error_confirmed === true) details.push("記録の誤りとして訂正（返金ではない）");
    if (Array.isArray(rpc.reopened_item_ids) && rpc.reopened_item_ids.length > 0) {
      details.push(`受領済から戻した品目 ${rpc.reopened_item_ids.length}件`);
    }
  }
  if (name === "complete_subsidy_grant_items") details.push("新しい入金なし");
  if (typeof rpc.reason === "string" && rpc.reason) details.push(`理由: ${rpc.reason}`);
  if (rpc.self_involved === true) details.push("本人が関係する操作");
  return details;
}

export function auditRecordSummary(table: string, oldData: Json, newData: Json, recordId: string): string {
  const after = asRecord(newData);
  if (
    table === "profiles"
    && after.event === "password_reset_requested"
    && after.target_user_id === recordId
  ) {
    return `パスワードリセット要求 / ${recordId}`;
  }

  const data = { ...asRecord(oldData), ...asRecord(newData) };
  if (table === "subsidy_items" && after._rpc && typeof after._rpc === "object" && !Array.isArray(after._rpc)) {
    const rpc = after._rpc;
    if (typeof rpc.name === "string" && GRANT_RPC_LABELS[rpc.name]) {
      const oldStatus = asRecord(oldData).status;
      const newStatus = after.status;
      const transition = typeof oldStatus === "string" && typeof newStatus === "string"
        ? `${getStatusDisplay("subsidy", oldStatus).label} → ${getStatusDisplay("subsidy", newStatus).label}`
        : "状況変更";
      const preserved = rpc.name === "void_subsidy_grant" ? ["入金記録は保持"] : [];
      return [typeof data.name === "string" && data.name ? data.name : "支援金", GRANT_RPC_LABELS[rpc.name], transition,
        ...preserved, ...grantRpcDetails(rpc, rpc.name)].join(" / ");
    }
    if (rpc.name === "convert_subsidy_to_linked") {
      const delta = rpc.report_delta;
      const totals = delta && typeof delta === "object" && !Array.isArray(delta)
        ? Object.entries({ expenses: "支出", pending: "申請中", income: "収入", remaining: "残額" })
          .flatMap(([key, label]) => typeof delta[key] === "number" ? [`${label} ${delta[key].toLocaleString("ja-JP")}円`] : [])
        : [];
      const attached = Array.isArray(rpc.attached) ? rpc.attached.flatMap((tx) =>
        tx && typeof tx === "object" && !Array.isArray(tx) && typeof tx.transaction_id === "string"
          && typeof tx.allocated_amount === "number"
          ? [`経費申請 ${tx.transaction_id}（${tx.allocated_amount.toLocaleString("ja-JP")}円）`] : []) : [];
      return ["旧方式からの移行", ...totals, ...attached, ...(typeof rpc.reason === "string" ? [rpc.reason] : [])].join(" / ");
    }
    if (rpc.name === "set_subsidy_status") {
      const oldStatus = asRecord(oldData).status;
      const newStatus = after.status;
      const transition = typeof oldStatus === "string" && typeof newStatus === "string"
        ? `${getStatusDisplay("subsidy", oldStatus).label} → ${getStatusDisplay("subsidy", newStatus).label}`
        : "状況変更";
      const classLabel = rpc.transition_class === "warn" ? "確認付き" : rpc.transition_class === "allow" ? "通常" : "要確認";
      const reason = typeof rpc.reason === "string" && rpc.reason ? ` / 理由: ${rpc.reason}` : "";
      const linked = rpc.ledger_mode === "linked" ? linkedStatusDetails(rpc) : "";
      return `${typeof data.name === "string" && data.name ? data.name : "支援金"} / ${transition} / ${classLabel}${linked}${reason}`;
    }
  }
  if (table === "transactions" && after._rpc && typeof after._rpc === "object" && !Array.isArray(after._rpc)) {
    const rpc = after._rpc;
    if (typeof rpc.name === "string" && GRANT_RPC_LABELS[rpc.name]) {
      const amount = typeof after.amount === "number" ? [formatCurrency(after.amount)] : [];
      return [GRANT_RPC_LABELS[rpc.name], ...amount, ...grantRpcDetails(rpc, rpc.name)].join(" / ");
    }
    const labels: Record<string, string> = {
      record_subsidy_purchase: "支援金の購入登録", link_existing_subsidy_purchase: "既存経費の紐付け",
      update_linked_purchase: "購入内容の変更", delete_linked_purchase: "購入の削除", decide_linked_purchase: "購入の承認・却下・返金",
      correct_linked_purchase_allocation: "返金済み購入の紐付け訂正（管理者）",
      unlink_subsidy_purchase: "支援金の紐付けをすべて外す",
    };
    const operation = typeof rpc.name === "string" ? labels[rpc.name] : undefined;
    if (operation) {
      const details = [operation];
      if (typeof rpc.reason === "string" && rpc.reason) details.push(`理由: ${rpc.reason}`);
      if (typeof rpc.decision === "string") details.push(rpc.decision === "approve" ? "承認" : rpc.decision === "reject" ? "却下" : "返金済み");
      if (rpc.name === "unlink_subsidy_purchase" && rpc.approval_preserved === true) details.push("承認は保持");
      if (rpc.name === "unlink_subsidy_purchase" && rpc.self_involved === true) details.push("本人の経費申請");
      if (rpc.reapproval_required === true || rpc.approval_reset === true) details.push("受付中へ戻し、再承認が必要");
      if (JSON.stringify(asRecord(oldData).allocations) !== JSON.stringify(after.allocations)) details.push("購入内訳の変更");
      if (Array.isArray(rpc.receipt_confirmations) && rpc.receipt_confirmations.length) details.push("領収書の同時確認");
      if (rpc.self_involved === true) details.push("本人が関係する訂正");
      return details.join(" / ");
    }
  }
  if (table === "transactions") {
    return [data.date, data.description, typeof data.amount === "number" ? formatCurrency(data.amount) : undefined]
      .filter((value) => value !== undefined && value !== null && value !== "").join(" / ") || recordId;
  }
  if (table === "financial_accounts") return financialAccountSummary(oldData, newData, recordId);
  if (table === "cash_counts") {
    const yen = Object.fromEntries(JPY_DENOMINATIONS.map((d) => [d.key, Number(data[d.key]) || 0])) as JpyQuantities;
    return [typeof data.counted_on === "string" ? data.counted_on : undefined, `日本円 ${formatCurrency(jpyTotal(yen))}`]
      .filter((value) => value !== undefined).join(" / ");
  }
  return [data.name].filter((value) => typeof value === "string" && value).join(" / ") || recordId;
}

export function formatAuditTimestamp(timestamp: string): string {
  return new Intl.DateTimeFormat("ja-JP", {
    timeZone: "Asia/Tokyo", year: "numeric", month: "2-digit", day: "2-digit",
    hour: "2-digit", minute: "2-digit", second: "2-digit", hourCycle: "h23",
  }).format(new Date(timestamp));
}
