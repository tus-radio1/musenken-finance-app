/**
 * 却下された取引の却下理由を表示する。
 *
 * 却下（rejected）かつ理由が空でない行にだけ表示する。理由はユーザー入力の
 * ため React のエスケープに任せたプレーンテキストで描画し、改行を保持して
 * 長文は折り返す。
 */

type Props = {
  status: string | null | undefined;
  reason: string | null | undefined;
  className?: string;
};

export function RejectedReasonDisplay({ status, reason, className }: Props) {
  if (status !== "rejected" || !reason || reason.trim() === "") return null;

  return (
    <div className={className ?? "text-sm"}>
      <span className="text-muted-foreground font-medium">却下理由: </span>
      <span className="whitespace-pre-wrap break-words">{reason}</span>
    </div>
  );
}
