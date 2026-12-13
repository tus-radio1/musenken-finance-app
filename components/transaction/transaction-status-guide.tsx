import type { ReactElement } from "react";
import { StatusBadge } from "@/components/status-badge";
import { StatusGuide, type StatusGuideEntry } from "@/components/status-guide";
import {
  TRANSACTION_STATUS_DISPLAY,
  TRANSFER_STATUS_DISPLAY,
} from "@/lib/status-display";

type TransactionStatusGuideProps = {
  /** Also explain the transfer (資金移動) status shown in the ledger. */
  showTransfer?: boolean;
  className?: string;
};

const TRANSACTION_ENTRIES: StatusGuideEntry[] = Object.entries(
  TRANSACTION_STATUS_DISPLAY,
).map(([status, display]) => ({
  key: status,
  badge: <StatusBadge status={status} domain="transaction" />,
  description: display.description,
}));

const TRANSFER_ENTRY: StatusGuideEntry = {
  key: "transfer",
  badge: (
    <StatusBadge
      status="approved"
      domain="transaction"
      transactionKind="transfer"
    />
  ),
  description: TRANSFER_STATUS_DISPLAY.description,
};

/** Collapsible list of every transaction status and its meaning. */
export function TransactionStatusGuide({
  showTransfer = false,
  className,
}: TransactionStatusGuideProps): ReactElement {
  return (
    <StatusGuide
      entries={
        showTransfer ? [...TRANSACTION_ENTRIES, TRANSFER_ENTRY] : TRANSACTION_ENTRIES
      }
      testId="transaction-status-guide"
      className={className}
    />
  );
}
