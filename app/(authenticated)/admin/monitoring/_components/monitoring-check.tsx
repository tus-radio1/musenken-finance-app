"use client";

import { useState, type ReactElement } from "react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { throwMonitoringCheckError } from "../actions";

const BROWSER_CHECK_MESSAGE = "Sentry monitoring check (browser)";

export function MonitoringCheck(): ReactElement {
  const [isServerCheckRunning, setIsServerCheckRunning] = useState(false);

  // ブラウザのグローバルエラーとして Sentry に拾われるよう、ハンドラから投げ直す。
  function handleBrowserCheck(): void {
    toast.info("ブラウザ側でエラーを発生させました");
    throw new Error(BROWSER_CHECK_MESSAGE);
  }

  async function handleServerCheck(): Promise<void> {
    setIsServerCheckRunning(true);
    try {
      const result = await throwMonitoringCheckError();
      toast.error(result.error);
    } catch {
      // 本番ではサーバー側のエラーはメッセージが伏せられて届く。想定どおりの結果。
      toast.info("サーバー側でエラーを発生させました");
    } finally {
      setIsServerCheckRunning(false);
    }
  }

  return (
    <div className="flex flex-wrap gap-3">
      <Button type="button" variant="outline" onClick={handleBrowserCheck}>
        ブラウザ側のエラーを発生させる
      </Button>
      <Button
        type="button"
        variant="outline"
        disabled={isServerCheckRunning}
        onClick={handleServerCheck}
      >
        サーバー側のエラーを発生させる
      </Button>
    </div>
  );
}
