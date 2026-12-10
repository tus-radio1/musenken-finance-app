"use client";

/**
 * フィルタ状態を URL のクエリで持つフック。
 *
 * - 値は画面ごとの zod スキーマで読む (不正な値は既定値になる)
 * - 既定値と同じ値は URL から外し、フィルタが変わったら page を外す
 * - mode "history" (既定): ブラウザの history だけを書き換える。サーバーを
 *   呼び直さないので、読み込み済みの行を画面内で絞る画面に向く
 * - mode "router": router.replace で遷移する。サーバーで絞る画面に向く
 */

import { useCallback, useMemo } from "react";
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

  const values = useMemo(
    () => parseFilterParams(schema, new URLSearchParams(search)),
    [schema, search],
  );

  const setParams = useCallback(
    (patch: FilterParamPatch) => {
      // history モードは Next の再描画を待たずに続けて呼ばれても取りこぼさないよう、
      // ブラウザの現在の URL を起点にする
      const current =
        mode === "history" ? window.location.search : `?${search}`;
      const nextSearch = buildFilterSearch(
        schema,
        new URLSearchParams(current),
        patch,
        resetKeys,
      );
      const href = buildHref(pathname, nextSearch);
      if (mode === "router") {
        router.replace(href, { scroll: false });
        return;
      }
      window.history.replaceState(null, "", href);
    },
    [schema, search, resetKeys, pathname, mode, router],
  );

  const clearParams = useCallback(
    (keys: readonly string[]) => {
      setParams(Object.fromEntries(keys.map((key) => [key, undefined])));
    },
    [setParams],
  );

  return { values, setParams, clearParams };
}
