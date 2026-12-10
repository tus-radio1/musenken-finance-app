/**
 * 部員選択欄 (申請者・承認者・操作者など) の候補を組み立てる。
 * 共有の「会計」アカウントを必ず先頭に置き、残りは渡された順序を保つ。
 */

export type MemberOption = { value: string; label: string };

/** 共有会計アカウントの表示名 */
export const ACCOUNTING_MEMBER_LABEL = "会計";

type MemberLike = { id: string; name: string };

/**
 * 「会計」を先頭に置いた部員候補を返す。
 * - 会計ユーザーが members に含まれていれば、その位置から取り除いて先頭へ移す
 * - 含まれていなければ先頭に追加する
 * - 会計以外の部員は元の順序のまま、重複なく並べる
 */
export function buildMemberOptions(
  members: readonly MemberLike[],
  accountingUserId: string,
): MemberOption[] {
  const others = members
    .filter((member) => member.id !== accountingUserId)
    .map((member) => ({ value: member.id, label: member.name }));
  return [
    { value: accountingUserId, label: ACCOUNTING_MEMBER_LABEL },
    ...others,
  ];
}
