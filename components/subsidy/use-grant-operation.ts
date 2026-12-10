"use client";

import { useRef, useState } from "react";
import { classifyGrantFailure, type GrantActionResult, type GrantResult } from "@/lib/subsidy-grant";

/**
 * Dry-run then execute discipline shared by the grant dialogs (PR7 spec 8.3).
 * A preview belongs to the exact input key it was made for; any input change
 * drops it. Execution is single-flight. A conflict hands control back to the
 * page for an authoritative refresh (never an automatic retry); an execution
 * whose outcome is unknown blocks further attempts until reload.
 */

export const GRANT_UNCERTAIN_MESSAGE = "操作が反映されたか確認できませんでした。再読み込みして、入金の状態を確認してください";

export type GrantOperationCallbacks<TFull> = {
  onDefiniteFailure?: (errorKey: string | undefined, input: TFull) => string | undefined;
  onApplied: (result: GrantResult) => void;
  onConflict: (message: string) => void;
};

export function useGrantOperation<TFull extends { dry_run: boolean }>(
  run: (input: TFull) => Promise<GrantActionResult>,
  callbacks: GrantOperationCallbacks<TFull>,
) {
  const [preview, setPreview] = useState<{ key: string; result: GrantResult } | null>(null);
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [uncertain, setUncertain] = useState(false);
  const generation = useRef(0);
  // React state alone does not stop two clicks in one frame.
  const inFlight = useRef(false);

  const invalidate = () => {
    generation.current += 1;
    setPreview(null);
    setError(null);
  };

  const handleFailure = (failure: Extract<GrantActionResult, { error: string }>, requestGeneration: number) => {
    const action = classifyGrantFailure(failure);
    if (action === "refresh") {
      generation.current += 1;
      setPreview(null);
      callbacks.onConflict(failure.error);
      return;
    }
    if (action === "uncertain") {
      generation.current += 1;
      setPreview(null);
      setUncertain(true);
      setError(GRANT_UNCERTAIN_MESSAGE);
      return;
    }
    if (requestGeneration === generation.current) setError(failure.error);
  };

  type TInput = Omit<TFull, "dry_run">;
  const send = async (input: TInput, key: string, dryRun: boolean) => {
    if (inFlight.current || uncertain) return;
    inFlight.current = true;
    const requestGeneration = generation.current;
    setPending(true);
    setError(null);
    try {
      const request = { ...input, dry_run: dryRun } as TFull;
      const result = await run(request);
      if ("error" in result) {
        const message = classifyGrantFailure(result) === "show"
          ? callbacks.onDefiniteFailure?.(result.errorKey, request) : undefined;
        if (message) {
          invalidate();
          setError(message);
        } else {
          handleFailure(result, requestGeneration);
        }
        return;
      }
      if (dryRun) {
        if (requestGeneration === generation.current) setPreview({ key, result: result.data });
        return;
      }
      callbacks.onApplied(result.data);
    } catch {
      if (dryRun) {
        if (requestGeneration === generation.current) setError("確認に失敗しました。もう一度確認してください");
      } else {
        handleFailure({ error: GRANT_UNCERTAIN_MESSAGE, uncertain: true }, requestGeneration);
      }
    } finally {
      inFlight.current = false;
      setPending(false);
    }
  };

  return {
    preview,
    pending,
    error,
    uncertain,
    invalidate,
    runPreview: (input: TInput, key: string) => send(input, key, true),
    execute: (input: TInput, key: string) => send(input, key, false),
    previewFor: (key: string): GrantResult | null => (preview?.key === key ? preview.result : null),
  };
}
