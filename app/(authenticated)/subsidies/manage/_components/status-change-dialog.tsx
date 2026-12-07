"use client";

import { useLayoutEffect, useRef, useState } from "react";
import { Button } from "@/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { getStatusDisplay } from "@/lib/status-display";
import {
  mapSubsidyStatusWarning,
  subsidyStatusBlockerMessage,
  type SubsidyStatusResult,
} from "@/lib/subsidy-status";
import type { SubsidyItem } from "./types";

export type StatusChangeTarget = { item: SubsidyItem; status: SubsidyItem["status"] };

type StatusChangeRequest = {
  id: string;
  expectedFrom: SubsidyItem["status"];
  expectedVersion: number;
  to: SubsidyItem["status"];
  reason?: string;
  approvedAmount?: number;
};

function makeRequest(target: StatusChangeTarget, reason: string, approvedAmount: string): StatusChangeRequest {
  const parsedAmount = approvedAmount.trim() === "" ? undefined : Number(approvedAmount);
  const normalizedReason = reason.trim();
  const amountIsValid = parsedAmount === undefined || (
    Number.isInteger(parsedAmount) && parsedAmount >= 0 && parsedAmount <= 2_147_483_647
  );

  return {
    id: target.item.id,
    expectedFrom: target.item.status,
    expectedVersion: target.item.version,
    to: target.status,
    ...(normalizedReason ? { reason: normalizedReason } : {}),
    ...(parsedAmount !== undefined && amountIsValid ? { approvedAmount: parsedAmount } : {}),
  };
}

function sameRequest(left: StatusChangeRequest, right: StatusChangeRequest): boolean {
  return left.id === right.id
    && left.expectedFrom === right.expectedFrom
    && left.expectedVersion === right.expectedVersion
    && left.to === right.to
    && left.reason === right.reason
    && left.approvedAmount === right.approvedAmount;
}

type Props = {
  target: StatusChangeTarget | null;
  onOpenChange: (open: boolean) => void;
  onDryRun: (input: {
    id: string;
    expectedFrom: SubsidyItem["status"];
    expectedVersion: number;
    to: SubsidyItem["status"];
    reason?: string;
    approvedAmount?: number;
    dryRun: true;
  }) => Promise<{ result?: SubsidyStatusResult; error?: string; errorKey?: string }>;
  onExecute: (input: {
    id: string;
    expectedFrom: SubsidyItem["status"];
    expectedVersion: number;
    to: SubsidyItem["status"];
    reason?: string;
    approvedAmount?: number;
    dryRun: false;
  }) => Promise<{ result?: SubsidyStatusResult; error?: string; errorKey?: string }>;
  onSuccess: () => void;
  onConflict: () => void;
};

export function StatusChangeDialog({ target, onOpenChange, onDryRun, onExecute, onSuccess, onConflict }: Props) {
  const [reason, setReason] = useState("");
  const [approvedAmount, setApprovedAmount] = useState("");
  const [preview, setPreview] = useState<SubsidyStatusResult | null>(null);
  const [confirmedRequest, setConfirmedRequest] = useState<StatusChangeRequest | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [dryRunPending, setDryRunPending] = useState(false);
  const [executing, setExecuting] = useState(false);
  const inFlight = useRef(false);
  const requestGeneration = useRef(0);
  const currentRequest = useRef<StatusChangeRequest | null>(
    target ? makeRequest(target, reason, approvedAmount) : null,
  );
  useLayoutEffect(() => {
    currentRequest.current = target ? makeRequest(target, reason, approvedAmount) : null;
  }, [target, reason, approvedAmount]);

  if (!target) return null;

  const { item, status } = target;
  const pending = dryRunPending || executing;
  const parsedAmount = approvedAmount.trim() === "" ? undefined : Number(approvedAmount);
  const amountIsValid = parsedAmount === undefined || (Number.isInteger(parsedAmount) && parsedAmount >= 0 && parsedAmount <= 2_147_483_647);
  const normalizedReason = reason.trim();
  const reasonSatisfied = !preview?.reason_required || normalizedReason.length > 0;
  const amountSatisfied = !preview?.blockers.some((blocker) => blocker.field === "approved_amount") || parsedAmount !== undefined;
  const request = makeRequest(target, reason, approvedAmount);

  const canConfirm = Boolean(
    preview?.can_execute
      && confirmedRequest
      && sameRequest(confirmedRequest, request)
      && reasonSatisfied
      && amountSatisfied
      && amountIsValid
      && !pending,
  );
  const isCurrentRequest = (generation: number, snapshot: StatusChangeRequest) => {
    const latest = currentRequest.current;
    return generation === requestGeneration.current && latest !== null && sameRequest(snapshot, latest);
  };

  const invalidatePreview = (nextRequest: StatusChangeRequest) => {
    requestGeneration.current += 1;
    currentRequest.current = nextRequest;
    setPreview(null);
    setConfirmedRequest(null);
    setError(null);
    setDryRunPending(false);
  };

  const runPreview = async () => {
    if (pending || !amountIsValid) return;
    const snapshot = currentRequest.current ?? request;
    const generation = requestGeneration.current + 1;
    requestGeneration.current = generation;
    setPreview(null);
    setConfirmedRequest(null);
    setDryRunPending(true);
    setError(null);
    try {
      const result = await onDryRun({ ...snapshot, dryRun: true });
      if (!isCurrentRequest(generation, snapshot)) return;
      if (result.error) {
        setError(result.error);
        if (result.errorKey === "subsidy_status_conflict" || result.errorKey === "concurrency") {
          setPreview(null);
          setConfirmedRequest(null);
          onConflict();
        }
      } else if (result.result) {
        setPreview(result.result);
        setConfirmedRequest(snapshot);
      } else {
        setError("状況変更の確認結果を取得できませんでした");
      }
    } catch {
      if (isCurrentRequest(generation, snapshot)) {
        setError("状況変更の確認に失敗しました");
      }
    } finally {
      if (generation === requestGeneration.current) setDryRunPending(false);
    }
  };

  const execute = async () => {
    if (!canConfirm || !confirmedRequest || inFlight.current) return;
    const snapshot = confirmedRequest;
    const latestRequest = currentRequest.current;
    if (!latestRequest || !sameRequest(snapshot, latestRequest)) return;
    inFlight.current = true;
    setExecuting(true);
    setError(null);
    try {
      const result = await onExecute({ ...snapshot, dryRun: false });
      if (result.error) {
        setError(result.error);
        if (result.errorKey === "subsidy_status_conflict" || result.errorKey === "concurrency") {
          setPreview(null);
          onConflict();
        }
        return;
      }
      if (result.result?.applied) {
        onSuccess();
      } else if (result.result?.idempotent) {
        setError("申請の状況はすでに変更されています。再読み込みしてください");
        setPreview(null);
        onConflict();
      } else {
        setError("状況変更を実行できませんでした。内容を確認してもう一度確認してください");
        setPreview(null);
      }
    } catch {
      setError("ステータスの更新に失敗しました");
    } finally {
      inFlight.current = false;
      setExecuting(false);
    }
  };

  const classLabel = preview?.class === "allow" ? "変更可能" : preview?.class === "warn" ? "確認が必要" : preview?.class === "consult" ? "会計処理の確認が必要" : preview?.class === "forbidden" ? "変更できません" : null;

  return (
    <Dialog open={target !== null} onOpenChange={(open) => !pending && onOpenChange(open)}>
      <DialogContent className="max-h-[90vh] overflow-y-auto">
        <DialogHeader>
          <DialogTitle>「{item.name}」の状況を変更</DialogTitle>
          <DialogDescription>
            {getStatusDisplay("subsidy", item.status).label} → {getStatusDisplay("subsidy", status).label}。変更内容を確認し、実行前にもう一度確認します。
          </DialogDescription>
        </DialogHeader>

        {status === "approved" && item.status !== "approved" && (
          <div className="space-y-2">
            <Label htmlFor="subsidy-status-approved-amount">算定額（円）</Label>
            <Input
              id="subsidy-status-approved-amount"
              type="number"
              min={0}
              step={1}
              value={approvedAmount}
              aria-invalid={!amountIsValid}
              disabled={executing}
              onChange={(event) => {
                const nextAmount = event.target.value;
                setApprovedAmount(nextAmount);
                invalidatePreview(makeRequest(target, reason, nextAmount));
              }}
            />
            <p className="text-xs text-muted-foreground">未入力の場合は現在登録されている算定額を使います。0円も入力できます。</p>
          </div>
        )}

        <div className="space-y-2">
          <Label htmlFor="subsidy-status-reason">変更理由{preview?.reason_required ? "（必須）" : ""}</Label>
          <Textarea
            id="subsidy-status-reason"
            maxLength={1000}
            value={reason}
            disabled={executing}
            onChange={(event) => {
              const nextReason = event.target.value;
              setReason(nextReason);
              invalidatePreview(makeRequest(target, nextReason, approvedAmount));
            }}
            placeholder="変更理由を入力してください"
          />
          <p className="text-xs text-muted-foreground">入力した理由は変更履歴に記録されます。</p>
        </div>

        {error && <p role="alert" className="rounded-md border border-destructive/40 bg-destructive/10 p-3 text-sm">{error}</p>}
        {!amountIsValid && <p role="alert" className="text-sm text-destructive">算定額は0以上の整数で入力してください。</p>}

        {preview && (
          <section aria-label="状況変更の確認結果" className="space-y-3 rounded-md border p-3 text-sm">
            <p className="font-semibold">確認結果: {classLabel}</p>
            <p>算定額: {preview.effective_approved_amount === null ? "未登録" : `${preview.effective_approved_amount.toLocaleString("ja-JP")}円`}</p>
            <ul className="list-disc space-y-1 pl-5">
              <li>取引は変更・削除されず、そのまま残ります。</li>
              <li>実経費額・領収書情報は保持されます。</li>
              <li>{status === "approved" && item.status !== "approved" ? "算定額は上に表示された値を登録します。" : "算定額は変更されず保持されます。"}</li>
              {preview.effects.legacy_ledger_may_change && <li>従来方式の支援金集計が再計算されます。</li>}
            </ul>
            {preview.warnings.length > 0 && <ul className="list-disc space-y-1 pl-5 text-warning-foreground">
              {preview.warnings.map((warning) => <li key={warning}>{mapSubsidyStatusWarning(warning)}</li>)}
            </ul>}
            {preview.blockers.length > 0 && <div className="space-y-1 text-destructive">
              {preview.blockers.map((blocker, index) => <p key={`${blocker.code}-${index}`}>{subsidyStatusBlockerMessage(blocker.code)}</p>)}
            </div>}
            {preview.can_execute && <p>この内容で変更するには、下の「変更する」を押してください。</p>}
          </section>
        )}

        <DialogFooter>
          <Button type="button" variant="outline" onClick={() => void runPreview()} disabled={pending || !amountIsValid}>
            {dryRunPending ? "確認中…" : "変更内容を確認"}
          </Button>
          <Button type="button" onClick={() => void execute()} disabled={!canConfirm}>
            {executing ? "更新中…" : "変更する"}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
