/**
 * サーバーで絞り込む一覧 (経費申請・支援金申請) で共通の部品。
 * URL のクエリを読み、Supabase のクエリに安全に渡せる形へ直す。
 */

import { z } from "zod";
import type { SortDirection } from "@/lib/filter-params";

/** 1 ページの件数 */
export const LIST_PAGE_SIZE = 50;

/** 検索語の最大文字数。これを超えた分は切り捨てる */
export const SEARCH_MAX_LENGTH = 100;

/** `ilike` の特殊文字をエスケープするための接頭辞 */
const LIKE_ESCAPE_CHAR = "\\";

/** 「すべて」を表す値。既定値が空でない項目のため、URL でも明示する */
export const LIST_ALL = "all";

/** 0 始まりのページ番号。不正な値は 0 (先頭) に戻す */
export const pageIndexSchema = z
  .preprocess(
    (value) => (value === "" ? undefined : value),
    z.coerce.number().int().min(0).max(1_000_000).default(0),
  )
  .catch(0);

/** 検索語。入力中の空白を消さないよう trim せず、長さだけ抑える */
export const searchTextSchema = z
  .string()
  .catch("")
  .transform((value) => value.slice(0, SEARCH_MAX_LENGTH));

/** 「すべて」または列挙値。それ以外は「すべて」に戻す */
export function allOrEnum<const T extends readonly [string, ...string[]]>(
  values: T,
) {
  return z.union([z.literal(LIST_ALL), z.enum(values)]).catch(LIST_ALL);
}

/** 「すべて」または UUID。それ以外は「すべて」に戻す */
export const allOrUuidSchema = z
  .union([z.literal(LIST_ALL), z.string().uuid()])
  .catch(LIST_ALL);

export const sortDirectionSchema = z.enum(["asc", "desc"]).catch("asc");

/**
 * `ilike` の部分一致パターンを作る。
 * - `\` `%` `_` は文字そのものとして探すためエスケープする
 * - PostgREST は `ilike` の値の `*` を `%` に読み替えるため、`*` は 1 文字
 *   マッチの `_` に置き換える (エスケープできない。文字としての `*` も拾える)
 * - 前後の空白は取り除く。空なら null (条件なし)
 */
export function buildContainsPattern(text: string): string | null {
  const trimmed = text.trim();
  if (trimmed === "") return null;
  const escaped = trimmed
    .replaceAll(LIKE_ESCAPE_CHAR, `${LIKE_ESCAPE_CHAR}${LIKE_ESCAPE_CHAR}`)
    .replaceAll("%", `${LIKE_ESCAPE_CHAR}%`)
    .replaceAll("_", `${LIKE_ESCAPE_CHAR}_`)
    .replaceAll("*", "_");
  return `%${escaped}%`;
}

/** `.range()` に渡す範囲 (0 始まりのページ番号) */
export function pageRange(page: number): { from: number; to: number } {
  const from = page * LIST_PAGE_SIZE;
  return { from, to: from + LIST_PAGE_SIZE - 1 };
}

/** Next.js の searchParams (キーごとに文字列か配列) を URLSearchParams にする */
export function toURLSearchParams(
  record: Record<string, string | string[] | undefined>,
): URLSearchParams {
  const result = new URLSearchParams();
  for (const [key, value] of Object.entries(record)) {
    const first = Array.isArray(value) ? value[0] : value;
    if (first !== undefined) result.set(key, first);
  }
  return result;
}

/** 現在の条件を残したまま、ページだけを変えた遷移先。0 ページ目は page を外す */
export function buildPageHref(
  pathname: string,
  current: URLSearchParams,
  page: number,
): string {
  const next = new URLSearchParams(current);
  if (page <= 0) next.delete("page");
  else next.set("page", String(page));
  const search = next.toString();
  return search === "" ? pathname : `${pathname}?${search}`;
}

/** 並び順の向きを Supabase の `ascending` に直す */
export function isAscending(direction: SortDirection): boolean {
  return direction === "asc";
}

/** PostgREST が範囲外のページを要求されたときに返すコード */
export const RANGE_NOT_SATISFIABLE_CODE = "PGRST103";

/**
 * 2 ページ目以降を開いたのに、行が 1 件もない (最後のページの行が消えた、条件で
 * 件数が減った) とき true。先頭ページへ戻す判断に使う。範囲外 (PGRST103) は
 * 件数ちょうどのとき行なしで返ることもあるので、どちらも同じ扱いにする。
 * 別の理由の失敗では戻さない (本当のエラーを隠さない)。
 */
export function shouldResetToFirstPage(
  page: number,
  rowCount: number,
  error: { code?: string } | null,
): boolean {
  if (page <= 0) return false;
  if (error) return error.code === RANGE_NOT_SATISFIABLE_CODE;
  return rowCount === 0;
}
