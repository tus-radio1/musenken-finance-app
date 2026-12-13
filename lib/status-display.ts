import type { BadgeVariant } from "@/components/ui/badge";

export type StatusDomain = "transaction" | "subsidy";

export type StatusDisplay = {
  label: string;
  variant: BadgeVariant;
  description: string;
};

export const TRANSACTION_STATUS_DISPLAY = {
  pending: {
    label: "受付中",
    variant: "warning",
    description: "申請が提出され、確認待ちの状態です",
  },
  accepted: {
    label: "受付済",
    variant: "info",
    description: "担当者が申請を受理しました",
  },
  approved: {
    label: "承認済",
    variant: "success",
    description: "申請内容が承認され、次の処理へ進みます",
  },
  rejected: {
    label: "却下",
    variant: "danger",
    description: "申請が却下されました",
  },
  receipt_received: {
    label: "領収書受領済",
    variant: "success",
    description: "領収書の提出が確認されました",
  },
  refunded: {
    label: "精算済",
    variant: "neutral",
    description: "会計が申請者へ立替金を支払い、精算が終わりました",
  },
  received: {
    label: "受領済",
    variant: "neutral",
    description: "金額の受領が完了しました",
  },
} as const satisfies Record<string, StatusDisplay>;

/**
 * Display-only status of a transfer (資金移動). The database keeps `approved`;
 * a transfer is processed by accounting when it is registered. Not the
 * `refunded` label, which carries the subsidy-purchase meaning.
 */
export const TRANSFER_STATUS_DISPLAY = {
  label: "処理済",
  variant: "neutral",
  description: "資金移動は登録時点で会計が処理済みです",
} as const satisfies StatusDisplay;

/** Status display of a ledger row; transfers show the transfer label. */
export function getTransactionStatusDisplay(
  status: string,
  transactionKind?: string | null,
): StatusDisplay {
  // Legacy pending transfer legs keep the ordinary 受付中 label.
  if (transactionKind === "transfer" && status === "approved") {
    return TRANSFER_STATUS_DISPLAY;
  }
  return getStatusDisplay("transaction", status);
}

// Keys follow the subsidy flow order in docs/manual/business-flows/flows.md.
// Dropdown options and the status guide render in this order.
export const SUBSIDY_STATUS_DISPLAY = {
  pending: {
    label: "受付中",
    variant: "warning",
    description: "申請を受け付けています。会計が確認するまで、申請者が内容を編集できます",
  },
  accounting_received: {
    label: "受付済",
    variant: "info",
    description: "会計が申請を受理しました",
  },
  rejected: {
    label: "却下",
    variant: "danger",
    description: "会計が、支援課へ申請できないと判断しました。申請はここで終わります",
  },
  application_in_progress: {
    label: "申請中",
    variant: "info",
    description: "会計が支援課へ申請しています",
  },
  application_rejected: {
    label: "申請拒否",
    variant: "danger",
    description: "支援課が申請を認めませんでした。申請はここで終わります",
  },
  approved: {
    label: "審査通過",
    variant: "success",
    description:
      "支援課が申請を認め、算定額が決まりました。申請者は領収書をアップロードできます",
  },
  receipt_received: {
    label: "領収書受領済",
    variant: "success",
    description: "申請者がアップロードした領収書を、会計が確認しました",
  },
  receipt_submitted: {
    label: "領収書提出済",
    variant: "success",
    description: "会計が算定額の支払いを求めて、支援課へ領収書を提出しました",
  },
  unexecuted: {
    label: "未執行",
    variant: "neutral",
    description:
      "領収書がない、または足りないため、支援金を受け取れません。購入は元の会計グループの出納帳に記録され、申請はここで終わります",
  },
  paid: {
    label: "受領済",
    variant: "neutral",
    description: "支援課から支援金を受け取りました。手続きはすべて完了です",
  },
} as const satisfies Record<string, StatusDisplay>;

export type SubsidyStatus = keyof typeof SUBSIDY_STATUS_DISPLAY;

/** Subsidy statuses where the flow has ended (rejected, application_rejected, unexecuted, paid). */
export const SUBSIDY_TERMINAL_STATUSES = [
  "rejected",
  "application_rejected",
  "unexecuted",
  "paid",
] as const satisfies readonly SubsidyStatus[];

/** Subsidy statuses where the flow is still in progress. */
export const SUBSIDY_ACTIVE_STATUSES = [
  "pending",
  "accounting_received",
  "application_in_progress",
  "approved",
  "receipt_received",
  "receipt_submitted",
] as const satisfies readonly SubsidyStatus[];

/**
 * Subsidy statuses before 審査 has decided: purchases may already be linked
 * (issue #215), but the subsidy is not certain to be paid.
 */
export const SUBSIDY_PRE_APPROVAL_STATUSES = [
  "pending",
  "accounting_received",
  "application_in_progress",
] as const satisfies readonly SubsidyStatus[];

/** Subsidy statuses a purchase can be linked to (mirrors the allocatable-items rule in SQL). */
export const SUBSIDY_PURCHASE_LINKABLE_STATUSES = [
  ...SUBSIDY_PRE_APPROVAL_STATUSES,
  "approved",
] as const satisfies readonly SubsidyStatus[];

/** Whether the status is one of SUBSIDY_PRE_APPROVAL_STATUSES. */
export function isPreApprovalSubsidyStatus(status: string): boolean {
  return (SUBSIDY_PRE_APPROVAL_STATUSES as readonly string[]).includes(status);
}

const TERMINAL_SUBSIDY_STATUS_SET: ReadonlySet<string> = new Set(
  SUBSIDY_TERMINAL_STATUSES,
);
const ACTIVE_SUBSIDY_STATUS_SET: ReadonlySet<string> = new Set(
  SUBSIDY_ACTIVE_STATUSES,
);

export function isTerminalSubsidyStatus(status: string): boolean {
  return TERMINAL_SUBSIDY_STATUS_SET.has(status);
}

export function isActiveSubsidyStatus(status: string): boolean {
  return ACTIVE_SUBSIDY_STATUS_SET.has(status);
}

const STATUS_DISPLAY_BY_DOMAIN = {
  transaction: TRANSACTION_STATUS_DISPLAY,
  subsidy: SUBSIDY_STATUS_DISPLAY,
} as const;

export function getStatusDisplay(
  domain: StatusDomain,
  status: string,
): StatusDisplay {
  const display = STATUS_DISPLAY_BY_DOMAIN[domain][
    status as keyof (typeof STATUS_DISPLAY_BY_DOMAIN)[typeof domain]
  ];

  return display ?? {
    label: status,
    variant: "neutral",
    description: "ステータス情報",
  };
}

export function getStatusOptions(
  domain: StatusDomain,
): Array<{ value: string } & StatusDisplay> {
  return Object.entries(STATUS_DISPLAY_BY_DOMAIN[domain]).map(
    ([value, display]) => ({ value, ...display }),
  );
}
