"use client";

import { useEffect } from "react";
import { reportBoundaryError } from "@/lib/report-error";

/**
 * ルートレイアウトが壊れたときの最後の砦。レイアウトも globals.css も
 * 使えないため、<html> から自前で描画し、スタイルはインラインに留める。
 */
export default function GlobalError({
  error,
  reset,
}: {
  error: Error & { digest?: string };
  reset: () => void;
}) {
  useEffect(() => {
    reportBoundaryError(error, "GlobalLayoutError");
  }, [error]);

  return (
    <html lang="ja">
      <body>
        <main
          role="alert"
          style={{
            display: "flex",
            minHeight: "100vh",
            flexDirection: "column",
            alignItems: "center",
            justifyContent: "center",
            gap: "16px",
            padding: "32px",
            fontFamily: "system-ui, sans-serif",
            textAlign: "center",
          }}
        >
          <h1 style={{ fontSize: "20px", fontWeight: 700 }}>
            予期しないエラーが発生しました
          </h1>
          <p style={{ maxWidth: "28rem", color: "#555" }}>
            申し訳ありません。問題が発生しました。しばらくしてからもう一度お試しください。
          </p>
          {error.digest && (
            <p style={{ fontSize: "12px", color: "#777" }}>
              エラーID: {error.digest}
            </p>
          )}
          <button type="button" onClick={reset}>
            再試行
          </button>
        </main>
      </body>
    </html>
  );
}
