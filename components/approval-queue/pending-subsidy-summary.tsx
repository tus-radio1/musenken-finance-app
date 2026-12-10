import Link from "next/link";
import { Card, CardContent, CardHeader } from "@/components/ui/card";

type Props = {
  /** `null` when the count could not be read. */
  count: number | null;
};

const TITLE_ID = "pending-subsidy-title";

/**
 * 「受付待ちの支援金申請」。支援金の受付は承認・却下ではなく状態変更の
 * 手順なので、ここでは件数と支援金管理へのリンクだけを出す（Issue #85）。
 */
export function PendingSubsidySummary({ count }: Props) {
  return (
    <section aria-labelledby={TITLE_ID}>
      <Card>
        <CardHeader>
          <h2 id={TITLE_ID} className="text-sm font-semibold">
            受付待ちの支援金申請
            {count !== null && (
              <span className="ml-2 text-muted-foreground" data-testid="pending-subsidy-count">
                {count}件
              </span>
            )}
          </h2>
        </CardHeader>
        <CardContent className="text-xs text-muted-foreground">
          {count === null ? (
            <p role="alert">件数を読み込めませんでした。支援金管理で確認してください。</p>
          ) : count === 0 ? (
            <p>受付待ちの支援金申請はありません。</p>
          ) : (
            <p>受付の手続きは支援金管理で行います。</p>
          )}
          <Link
            href="/subsidies/manage"
            className="mt-2 inline-block text-sm text-primary underline underline-offset-2"
          >
            支援金管理を開く
          </Link>
        </CardContent>
      </Card>
    </section>
  );
}
