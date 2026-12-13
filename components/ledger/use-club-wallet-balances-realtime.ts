"use client";

/**
 * 部全体の出納帳で、財布別残高を Realtime で最新に保つ (Issue #194)。
 * 残高は全グループの取引の合計なので、表示中グループの購読だけでは
 * 班の取引の承認・編集・削除に追従できない。ここではグループで絞り込まない
 * 購読を追加し、変更が止まってから残高だけを取り直す。
 */

import { useEffect } from "react";
import { fetchWalletBalances } from "@/app/(authenticated)/ledger/actions";
import type { WalletBalance } from "@/lib/ledger";
import { createClient } from "@/utils/supabase/client";

/** Changes arriving within this window cause a single balance re-fetch. */
export const WALLET_BALANCE_REFETCH_DEBOUNCE_MS = 750;

type Options = {
  /** True only while the club-wide group is shown and the viewer may see it. */
  enabled: boolean;
  fyYear: number | undefined;
  onBalances: (balances: WalletBalance[]) => void;
};

export function useClubWalletBalancesRealtime({
  enabled,
  fyYear,
  onBalances,
}: Options): void {
  useEffect(() => {
    if (!enabled) return;

    let active = true;
    let requestId = 0;
    let timer: ReturnType<typeof setTimeout> | null = null;
    const supabase = createClient();

    const refetchBalances = async () => {
      const currentRequest = ++requestId;
      const res = await fetchWalletBalances({ fyYear });
      // Ignore a response that was overtaken by a newer request, or that
      // arrives after a year / group change or unmount.
      if (!active || currentRequest !== requestId) return;
      if ("error" in res) {
        console.error("[useClubWalletBalancesRealtime] Balance refresh failed:", res.error);
        return;
      }
      onBalances(res.walletBalances);
    };

    const scheduleRefetch = () => {
      if (timer !== null) clearTimeout(timer);
      timer = setTimeout(() => {
        timer = null;
        void refetchBalances();
      }, WALLET_BALANCE_REFETCH_DEBOUNCE_MS);
    };

    // No group filter: balances aggregate every group's transactions.
    const channel = supabase
      .channel("ledger-wallet-balances")
      .on(
        "postgres_changes",
        { event: "*", schema: "public", table: "transactions" },
        scheduleRefetch,
      )
      .subscribe();

    return () => {
      active = false;
      if (timer !== null) clearTimeout(timer);
      void supabase.removeChannel(channel);
    };
  }, [enabled, fyYear, onBalances]);
}
