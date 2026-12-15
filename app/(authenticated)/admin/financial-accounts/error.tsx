"use client";

import { useEffect } from "react";
import { ErrorState } from "@/components/feedback/error-state";
import { reportBoundaryError } from "@/lib/report-error";

export default function FinancialAccountsError({
  error,
  reset,
}: {
  error: Error & { digest?: string };
  reset: () => void;
}) {
  useEffect(() => {
    reportBoundaryError(error, "FinancialAccountsError");
  }, [error]);

  return (
    <ErrorState
      title="財布の管理の読み込みに失敗しました"
      description="財布の一覧の取得中にエラーが発生しました。しばらくしてから再度お試しください。"
      digest={error.digest}
      onRetry={reset}
      showHomeLink
      headingLevel="h1"
    />
  );
}
