import {
  completeReceiptUploadAction,
  createReceiptUploadUrlAction,
} from "@/app/receipt-upload-actions";
import { discardReceiptUpload } from "@/app/actions";
import { getReceiptFileErrorMessage, prepareReceiptFile } from "@/lib/image";
import { validateReceiptFileBeforePreparation } from "@/lib/receipt-file-selection";
import {
  RECEIPT_SIZE_ERROR_MESSAGE,
  RECEIPT_TYPE_ERROR_MESSAGE,
  validateReceiptFile,
} from "@/lib/receipt-upload";
import { createClient } from "@/utils/supabase/client";

export type ReceiptUploadStatus = "idle" | "preparing" | "uploading" | "done" | "error";
export type ReceiptUploadState = {
  file: File | null;
  status: ReceiptUploadStatus;
  error: string | null;
};
export type ReceiptUploadResult = { filePath: string; error?: never } | { error: string; filePath?: never };

const UPLOAD_SESSION_CANCELED_ERROR = "アップロードはキャンセルされました";
const UPLOAD_NETWORK_ERROR = "通信に失敗しました。ネットワークを確認して再試行してください";

function storageErrorMessage(error: unknown): string {
  const detail = error && typeof error === "object"
    ? [
      typeof (error as { message?: unknown }).message === "string"
        ? (error as { message: string }).message
        : "",
      ...Object.values(error).filter((value) => typeof value === "string"),
    ].join(" ").toLowerCase()
    : typeof error === "string" ? error.toLowerCase() : "";

  if (/413|payload too large|entity too large|file size|maximum allowed size/.test(detail)) {
    return RECEIPT_SIZE_ERROR_MESSAGE;
  }
  if (/415|mime|content.?type|unsupported media/.test(detail)) {
    return RECEIPT_TYPE_ERROR_MESSAGE;
  }
  if (/network|fetch failed|failed to fetch|timeout|connection/.test(detail)) {
    return UPLOAD_NETWORK_ERROR;
  }
  return "書類のアップロード中にエラーが発生しました";
}

/** External store keeps the upload lifecycle directly testable without a DOM. */
export function createReceiptUploadController() {
  let state: ReceiptUploadState = { file: null, status: "idle", error: null };
  let generation = 0;
  let submissions = 0;
  const pendingPaths = new Map<string, number>();
  const inFlightTransfers = new Set<string>();
  const retainedPaths = new Set<string>();
  const discard = async (path: string): Promise<void> => {
    try {
      const result = await discardReceiptUpload(path);
      if (result.error) console.warn("[receipt cleanup]", result.error);
    } catch (error) {
      console.error("[receipt cleanup] Request failed:", error);
    }
  };
  const cleanup = async (ownerGeneration?: number): Promise<void> => {
    if (submissions > 0) return;
    const paths = [...pendingPaths.entries()]
      .filter(([, pathGeneration]) => ownerGeneration === undefined || pathGeneration === ownerGeneration)
      .map(([path]) => path);
    paths.forEach((path) => pendingPaths.delete(path));
    await Promise.all(paths.map(discard));
  };
  const cleanupSettledTransfer = async (path: string, ownerGeneration: number): Promise<void> => {
    if (retainedPaths.delete(path)) return;
    const currentOwner = pendingPaths.get(path);
    if (currentOwner !== undefined && currentOwner !== ownerGeneration) return;
    if (submissions > 0) {
      if (currentOwner === undefined) pendingPaths.set(path, ownerGeneration);
      return;
    }
    if (currentOwner === ownerGeneration) {
      await cleanup(ownerGeneration);
      return;
    }
    // Cancellation may already have removed this entry and sent a discard
    // before Storage created the object. The operation still owns this path.
    await discard(path);
  };
  const listeners = new Set<() => void>();
  const isBusy = (): boolean => state.status === "preparing" || state.status === "uploading";
  const update = (next: ReceiptUploadState): void => {
    state = next;
    listeners.forEach((listener) => listener());
  };
  const fail = (error: string): ReceiptUploadResult => {
    update({ ...state, status: "error", error });
    return { error };
  };

  return {
    retain: (path: string): void => {
      pendingPaths.delete(path);
      if (inFlightTransfers.has(path)) retainedPaths.add(path);
    },
    // Keep cleanup behind the save request: closing a dialog must not delete
    // an upload that an in-flight create/update is about to reference.
    withSubmission: async <T>(save: () => Promise<T>): Promise<T> => {
      submissions += 1;
      try { return await save(); }
      finally { submissions -= 1; await cleanup(); }
    },
    cancel: (): void => {
      generation += 1;
      update({ file: null, status: "idle", error: null });
      void cleanup();
    },
    getSnapshot: (): ReceiptUploadState => state,
    subscribe: (listener: () => void): (() => void) => {
      listeners.add(listener);
      return () => { listeners.delete(listener); };
    },
    setFile: (file: File | null): void => {
      if (file === null) {
        generation += 1;
        update({ file: null, status: "idle", error: null });
        void cleanup();
        return;
      }
      if (isBusy()) return;
      const error = validateReceiptFileBeforePreparation(file);
      if (error) { fail(error); return; }
      generation += 1;
      void cleanup();
      update({ file, status: "idle", error: null });
    },
    upload: async (): Promise<ReceiptUploadResult> => {
      if (isBusy()) return { error: "アップロード中です。しばらくお待ちください。" };
      const uploadGeneration = generation;
      const file = state.file;
      if (!file) return fail("ファイルを選択してください");
      const selectionError = validateReceiptFileBeforePreparation(file);
      if (selectionError) return fail(selectionError);
      update({ ...state, status: "preparing", error: null });
      let stage: "preparing" | "uploading" = "preparing";
      let activePath: string | null = null;
      let transferAttempted = false;

      try {
        const preparedFile = await prepareReceiptFile(file);
        if (uploadGeneration !== generation) return { error: UPLOAD_SESSION_CANCELED_ERROR };

        const preparedError = validateReceiptFile(preparedFile);
        if (preparedError) return fail(preparedError);
        stage = "uploading";
        update({ ...state, status: "uploading" });

        const issued = await createReceiptUploadUrlAction({
          size: preparedFile.size,
          mimeType: preparedFile.type,
        });
        const issuedPath = "filePath" in issued ? issued.filePath : undefined;
        if (issuedPath) {
          activePath = issuedPath;
          pendingPaths.set(issuedPath, uploadGeneration);
        }
        if (uploadGeneration !== generation) {
          await cleanup(uploadGeneration);
          return { error: UPLOAD_SESSION_CANCELED_ERROR };
        }
        if ("error" in issued) return fail(issued.error ?? "書類のアップロードに失敗しました");
        if (!issued.filePath || !issued.token) return fail("書類のアップロードに失敗しました");

        const supabase = createClient();
        transferAttempted = true;
        inFlightTransfers.add(issued.filePath);
        let transfer: Awaited<ReturnType<ReturnType<typeof supabase.storage.from>["uploadToSignedUrl"]>>;
        try {
          transfer = await supabase.storage
            .from("receipts")
            .uploadToSignedUrl(issued.filePath, issued.token, preparedFile, {
              contentType: preparedFile.type,
            });
        } finally {
          inFlightTransfers.delete(issued.filePath);
        }
        if (uploadGeneration !== generation) {
          await cleanupSettledTransfer(issued.filePath, uploadGeneration);
          return { error: UPLOAD_SESSION_CANCELED_ERROR };
        }
        retainedPaths.delete(issued.filePath);
        if (transfer.error) {
          await cleanup(uploadGeneration);
          if (uploadGeneration !== generation) return { error: UPLOAD_SESSION_CANCELED_ERROR };
          return fail(storageErrorMessage(transfer.error));
        }

        const completed = await completeReceiptUploadAction({ filePath: issued.filePath });
        if (uploadGeneration !== generation) {
          await cleanup(uploadGeneration);
          return { error: UPLOAD_SESSION_CANCELED_ERROR };
        }
        if ("error" in completed) {
          await cleanup(uploadGeneration);
          if (uploadGeneration !== generation) return { error: UPLOAD_SESSION_CANCELED_ERROR };
          return fail(completed.error ?? "書類のアップロードに失敗しました");
        }
        if (!completed.filePath || completed.filePath !== issued.filePath) {
          await cleanup(uploadGeneration);
          if (uploadGeneration !== generation) return { error: UPLOAD_SESSION_CANCELED_ERROR };
          return fail("書類のアップロードに失敗しました");
        }

        update({ ...state, status: "done", error: null });
        if (uploadGeneration !== generation) {
          await cleanup(uploadGeneration);
          if (uploadGeneration !== generation) return { error: UPLOAD_SESSION_CANCELED_ERROR };
          return { error: UPLOAD_SESSION_CANCELED_ERROR };
        }
        return { filePath: completed.filePath };
      } catch (error) {
        if (uploadGeneration !== generation) {
          if (transferAttempted && activePath) {
            await cleanupSettledTransfer(activePath, uploadGeneration);
          } else {
            await cleanup(uploadGeneration);
          }
          return { error: UPLOAD_SESSION_CANCELED_ERROR };
        }
        if (transferAttempted && activePath) retainedPaths.delete(activePath);
        if (activePath) {
          await cleanup(uploadGeneration);
          if (uploadGeneration !== generation) return { error: UPLOAD_SESSION_CANCELED_ERROR };
        }
        const message = stage === "preparing"
          ? getReceiptFileErrorMessage(error, "書類の準備中にエラーが発生しました")
          : storageErrorMessage(error);
        return fail(message);
      }
    },
  };
}
