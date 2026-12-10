import type { LedgerTransaction } from "@/lib/ledger";

/** Both legs of one transfer (資金移動): `from` is the negative leg. */
export type TransferPair = { from: LedgerTransaction; to: LedgerTransaction };

/** Default for views that render no transfer menu. */
export const NO_TRANSFER_PAIRS: ReadonlyMap<string, TransferPair> = new Map();

/**
 * Pairs transfer legs by transfer_id. Callers pass the unfiltered ledger rows,
 * so a wallet filter that hides one leg cannot break a pair. A group that is
 * not exactly one negative and one positive leg of equal size on the same
 * date and group (or whose legs lack a version) gets no entry: the row then offers no edit or delete, and
 * the update_transfer / delete_transfer RPCs refuse such a group anyway.
 */
export function buildTransferPairs(
  rows: readonly LedgerTransaction[],
): Map<string, TransferPair> {
  const legsByTransfer = new Map<string, LedgerTransaction[]>();
  for (const row of rows) {
    if (row.transaction_kind !== "transfer" || !row.transfer_id) continue;
    legsByTransfer.set(row.transfer_id, [
      ...(legsByTransfer.get(row.transfer_id) ?? []),
      row,
    ]);
  }

  const pairs = new Map<string, TransferPair>();
  for (const [transferId, legs] of legsByTransfer) {
    if (legs.length !== 2) continue;
    const from = legs.find((leg) => Number(leg.amount) < 0);
    const to = legs.find((leg) => Number(leg.amount) > 0);
    if (!from || !to) continue;
    if (Number(from.amount) + Number(to.amount) !== 0) continue;
    // Equal dates imply the same fiscal year (years are date ranges), which is
    // what update_transfer checks as transfer_inconsistent.
    if (from.date !== to.date) continue;
    if (from.accounting_group_id !== to.accounting_group_id) continue;
    if (!from.version || !to.version) continue;
    pairs.set(transferId, { from, to });
  }
  return pairs;
}
