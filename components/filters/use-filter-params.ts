"use client";

/**
 * フィルタ状態を URL のクエリで持つフック。
 *
 * - 値は画面ごとの zod スキーマで読む (不正な値は既定値になる)
 * - 既定値と同じ値は URL から外し、フィルタが変わったら page を外す
 * - mode "history" (既定): ブラウザの history だけを書き換える。サーバーを
 *   呼び直さないので、読み込み済みの行を画面内で絞る画面に向く
 * - mode "router": router.replace で遷移する。サーバーで絞る画面に向く
 *
 * 続けて setParams を呼んでも、直前に要求した URL を起点にするので変更を取りこぼさない
 * (router.replace は遷移が確定するまで useSearchParams に反映されないため)。
 *
 * isPending: router モードで遷移の完了を待っている間 true。history モードは常に false。
 */

import { useCallback, useEffect, useMemo, useRef, useTransition } from "react";
import { usePathname, useRouter, useSearchParams } from "next/navigation";
import type { z } from "zod";
import {
  buildFilterSearch,
  buildHref,
  parseFilterParams,
  type FilterParamPatch,
} from "@/lib/filter-params";

export type FilterParamsMode = "history" | "router";

export type UseFilterParamsOptions = {
  mode?: FilterParamsMode;
  /** フィルタ変更のたびに URL から外すキー。既定は page */
  resetKeys?: readonly string[];
};

export type UseFilterParamsResult<S extends z.ZodType> = {
  values: z.output<S>;
  /** router モードで遷移が進行中のとき true。history モードは常に false */
  isPending: boolean;
  /** 指定したキーだけを更新する。空・既定値の指定は URL から外れる */
  setParams: (patch: FilterParamPatch) => void;
  /** 指定したキーを既定値に戻す */
  clearParams: (keys: readonly string[]) => void;
};

export function useFilterParams<S extends z.ZodType>(
  schema: S,
  options: UseFilterParamsOptions = {},
): UseFilterParamsResult<S> {
  const { mode = "history", resetKeys } = options;
  const router = useRouter();
  const pathname = usePathname();
  const searchParams = useSearchParams();
  const search = searchParams.toString();
  const [isPending, startTransition] = useTransition();
  // 直前に要求したクエリ。URL に反映されるまでの間、次の変更の起点にする
  const pendingSearchRef = useRef<string | null>(null);

  useEffect(() => {
    // URL が実際に変わったら、要求済みのクエリは役目を終える
    pendingSearchRef.current = null;
  }, [search]);

  const values = useMemo(
    () => parseFilterParams(schema, new URLSearchParams(search)),
    [schema, search],
  );

  const setParams = useCallback(
    (patch: FilterParamPatch) => {
      const current =
        pendingSearchRef.current ??
        (mode === "history" ? window.location.search : search);
      const nextSearch = buildFilterSearch(
        schema,
        new URLSearchParams(current),
        patch,
        resetKeys,
      );
      pendingSearchRef.current = nextSearch;
      const href = buildHref(pathname, nextSearch);
      if (mode === "router") {
        startTransition(() => router.replace(href, { scroll: false }));
        return;
      }
      window.history.replaceState(null, "", href);
    },
    [schema, search, resetKeys, pathname, mode, router, startTransition],
  );

  const clearParams = useCallback(
    (keys: readonly string[]) => {
      setParams(Object.fromEntries(keys.map((key) => [key, undefined])));
    },
    [setParams],
  );

  return { values, isPending, setParams, clearParams };
}
