/**
 * フィルタ状態を URL クエリで持つための純粋関数。
 *
 * 画面ごとの zod スキーマで URL を読み、変更後のクエリ文字列を組み立てる。
 * React には依存しないので、そのまま単体テストできる。
 * 既定値と同じ値は URL から外し、共有する URL を短く保つ。
 */

import type { z } from "zod";

/** `useSearchParams()` と `URLSearchParams` の両方を受け取れる最小の形 */
export type SearchParamsLike = { toString(): string };

/** setParams に渡す値。空・false・既定値は URL から取り除かれる */
export type FilterParamValue =
  | string
  | number
  | boolean
  | readonly string[]
  | null
  | undefined;

export type FilterParamPatch = Record<string, FilterParamValue>;

/** ページ番号。フィルタが変わったら 1 ページ目へ戻すために外す */
export const PAGE_PARAM = "page";

const LIST_SEPARATOR = ",";
const TRUE_PARAM = "1";

/** URL に載せる文字列へ変換する。空文字は「条件なし」を表す */
export function serializeFilterParam(value: FilterParamValue): string {
  if (value === null || value === undefined || value === false) return "";
  if (value === true) return TRUE_PARAM;
  if (typeof value === "object") return value.join(LIST_SEPARATOR);
  return String(value);
}

/** カンマ区切りの URL 値を配列に戻す */
export function parseListParam(value: string): string[] {
  return value
    .split(LIST_SEPARATOR)
    .map((item) => item.trim())
    .filter((item) => item !== "");
}

function toRecord(search: SearchParamsLike): Record<string, string> {
  const record: Record<string, string> = {};
  for (const [key, value] of new URLSearchParams(search.toString())) {
    // 同じキーが複数あるときは最初の値を使う
    if (!(key in record)) record[key] = value;
  }
  return record;
}

/** URL から画面のフィルタ値を読む。不正な値はスキーマ側の catch で既定値になる */
export function parseFilterParams<S extends z.ZodType>(
  schema: S,
  search: SearchParamsLike,
): z.output<S> {
  const parsed = schema.safeParse(toRecord(search));
  if (parsed.success) return parsed.data;
  // 各項目に .catch がないスキーマでも例外にしない。既定値も作れなければ空にする
  const defaults = schema.safeParse({});
  return defaults.success ? defaults.data : ({} as z.output<S>);
}

/**
 * 現在のクエリへ変更を重ねた、新しいクエリ文字列を返す。
 * 「すべて」(条件なし) は空文字にシリアライズされて URL から外れる。そのため
 * 既定値が空でない項目では、grade の "all" のように「すべて」を表す値をスキーマの
 * 既定値として明示しておく (空文字に戻すと既定値と食い違い、読み戻しで条件が変わる)。
 * - スキーマにないキー (year など) はそのまま残す
 * - 空・既定値と同じ値のキーは取り除く
 * - resetKeys (既定は page) は常に取り除く
 */
export function buildFilterSearch<S extends z.ZodType>(
  schema: S,
  current: SearchParamsLike,
  patch: FilterParamPatch,
  resetKeys: readonly string[] = [PAGE_PARAM],
): string {
  const parsedDefaults = schema.safeParse({});
  const defaults = (parsedDefaults.success ? parsedDefaults.data : {}) as Record<
    string,
    FilterParamValue
  >;
  const next = new URLSearchParams(current.toString());

  for (const [key, value] of Object.entries(patch)) {
    const serialized = serializeFilterParam(value);
    const isDefault = serialized === serializeFilterParam(defaults[key]);
    if (serialized === "" || isDefault) {
      next.delete(key);
    } else {
      next.set(key, serialized);
    }
  }
  for (const key of resetKeys) next.delete(key);

  return next.toString();
}

/** パス名とクエリ文字列から遷移先を作る。クエリが空ならパス名だけにする */
export function buildHref(pathname: string, search: string): string {
  return search === "" ? pathname : `${pathname}?${search}`;
}

export type SortDirection = "asc" | "desc";
export type SortState<K extends string> = {
  key: K;
  direction: SortDirection;
} | null;

/**
 * 見出しクリックの並び替え。同じ列は 初回の向き → 逆向き → 解除 の順に進む。
 * 初回の向き (initialDirection) の既定は昇順。金額のように降順から始めたい列だけ
 * "desc" を渡す。
 */
export function nextSortState<K extends string>(
  current: SortState<K>,
  key: K,
  initialDirection: SortDirection = "asc",
): SortState<K> {
  if (current?.key !== key) return { key, direction: initialDirection };
  if (current.direction === initialDirection) {
    return { key, direction: initialDirection === "asc" ? "desc" : "asc" };
  }
  return null;
}

/** 現在のクエリへ年度だけを重ねた遷移先 (他の条件は残し、ページは 1 に戻す) */
export function buildYearHref(
  basePath: string,
  current: SearchParamsLike,
  year: number | string,
): string {
  const next = new URLSearchParams(current.toString());
  next.set("year", String(year));
  next.delete(PAGE_PARAM);
  return buildHref(basePath, next.toString());
}
