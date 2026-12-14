"use client";

import { useEffect } from "react";
import { ErrorState } from "@/components/feedback/error-state";
import { reportBoundaryError } from "@/lib/report-error";

export default function CashBoxError({
  error,
  reset,
}: {
  error: Error & { digest?: string };
  reset: () => void;
}) {
  useEffect(() => {
    reportBoundaryError(error, "CashBoxError");
  }, [error]);

  return (
    <ErrorState
      title="金庫の枚数の読み込みに失敗しました"
      description="金庫の枚数の取得中にエラーが発生しました。しばらくしてから再度お試しください。"
      digest={error.digest}
      onRetry={reset}
      showHomeLink
      headingLevel="h1"
    />
  );
}
