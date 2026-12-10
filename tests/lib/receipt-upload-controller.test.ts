import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  completeReceiptUploadAction,
  createReceiptUploadUrlAction,
} from "@/app/receipt-upload-actions";
import { discardReceiptUpload } from "@/app/actions";
import { prepareReceiptFile, ReceiptFileError } from "@/lib/image";
import { createReceiptUploadController, type ReceiptUploadStatus } from "@/lib/receipt-upload-controller";
import { selectReceiptFile } from "@/lib/receipt-file-selection";
import { MAX_RECEIPT_FILE_SIZE_BYTES, RECEIPT_TYPE_ERROR_MESSAGE } from "@/lib/receipt-upload";

const { uploadToSignedUrl, createBrowserClient } = vi.hoisted(() => ({
  uploadToSignedUrl: vi.fn(),
  createBrowserClient: vi.fn(),
}));

vi.mock("@/app/receipt-upload-actions", () => ({
  createReceiptUploadUrlAction: vi.fn(),
  completeReceiptUploadAction: vi.fn(),
}));
vi.mock("@/app/actions", () => ({ discardReceiptUpload: vi.fn() }));
vi.mock("@/utils/supabase/client", () => ({ createClient: createBrowserClient }));
vi.mock("@/lib/image", async (importOriginal) => ({
  ...await importOriginal<typeof import("@/lib/image")>(),
  prepareReceiptFile: vi.fn(),
}));

const pdf = (): File => new File(["receipt"], "receipt.pdf", { type: "application/pdf" });
const FILE_PATH = "member/receipt.pdf";

beforeEach(() => {
  vi.resetAllMocks();
  createBrowserClient.mockImplementation(() => ({
    storage: { from: () => ({ uploadToSignedUrl }) },
  }));
  vi.mocked(discardReceiptUpload).mockResolvedValue({ success: true });
  vi.mocked(prepareReceiptFile).mockImplementation(async (file) => file);
  vi.mocked(createReceiptUploadUrlAction).mockResolvedValue({
    success: true,
    filePath: FILE_PATH,
    token: "opaque-upload-token",
  });
  vi.mocked(completeReceiptUploadAction).mockResolvedValue({ success: true, filePath: FILE_PATH });
  uploadToSignedUrl.mockResolvedValue({ data: { path: FILE_PATH }, error: null });
});

describe("receipt upload controller", () => {
  it("prepares, issues, transfers, and completes in order using only descriptors in Server Actions", async () => {
    const events: string[] = [];
    const controller = createReceiptUploadController();
    const statuses: ReceiptUploadStatus[] = [controller.getSnapshot().status];
    controller.subscribe(() => statuses.push(controller.getSnapshot().status));
    const prepared = new File(["prepared bytes"], "prepared.pdf", { type: "application/pdf" });
    vi.mocked(prepareReceiptFile).mockImplementation(async () => { events.push("prepare"); return prepared; });
    vi.mocked(createReceiptUploadUrlAction).mockImplementation(async (input) => {
      events.push("issue");
      expect(input).toEqual({ size: prepared.size, mimeType: prepared.type });
      return { success: true, filePath: FILE_PATH, token: "opaque-upload-token" };
    });
    uploadToSignedUrl.mockImplementation(async (...args: unknown[]) => {
      events.push("transfer");
      expect(args).toEqual([FILE_PATH, "opaque-upload-token", prepared, { contentType: prepared.type }]);
      return { data: { path: FILE_PATH }, error: null };
    });
    vi.mocked(completeReceiptUploadAction).mockImplementation(async (input) => {
      events.push("complete");
      expect(input).toEqual({ filePath: FILE_PATH });
      return { success: true, filePath: FILE_PATH };
    });

    controller.setFile(pdf());
    expect(await controller.upload()).toEqual({ filePath: FILE_PATH });

    expect(events).toEqual(["prepare", "issue", "transfer", "complete"]);
    expect(statuses).toEqual(["idle", "idle", "preparing", "uploading", "done"]);
    expect(createReceiptUploadUrlAction).toHaveBeenCalledOnce();
    expect(completeReceiptUploadAction).toHaveBeenCalledOnce();
    expect(createBrowserClient).toHaveBeenCalledOnce();
    expect(JSON.stringify(vi.mocked(createReceiptUploadUrlAction).mock.calls)).not.toContain(prepared.name);
    expect(JSON.stringify(vi.mocked(createReceiptUploadUrlAction).mock.calls)).not.toContain("prepared bytes");
    expect(JSON.stringify(vi.mocked(completeReceiptUploadAction).mock.calls)).not.toContain("prepared bytes");
  });

  it("clears the selected file and errors with the remove action", async () => {
    const controller = createReceiptUploadController();
    controller.setFile(pdf());
    vi.mocked(createReceiptUploadUrlAction).mockResolvedValueOnce({ error: "送信に失敗しました" });
    await controller.upload();

    controller.setFile(null);

    expect(controller.getSnapshot()).toEqual({ file: null, status: "idle", error: null });
    expect(await controller.upload()).toEqual({ error: "ファイルを選択してください" });
    expect(createReceiptUploadUrlAction).toHaveBeenCalledTimes(1);
  });

  it("replaces a selected file without uploading", () => {
    const controller = createReceiptUploadController();
    controller.setFile(pdf());
    const replacement = pdf();
    controller.setFile(replacement);
    expect(controller.getSnapshot().file).toBe(replacement);
    expect(createReceiptUploadUrlAction).not.toHaveBeenCalled();
  });

  it("rejects invalid input before preparation and retains the previous file", () => {
    const controller = createReceiptUploadController();
    const previous = pdf();
    controller.setFile(previous);
    controller.setFile(new File(["bad"], "bad.html", { type: "text/html" }));
    expect(controller.getSnapshot()).toEqual({ file: previous, status: "error", error: RECEIPT_TYPE_ERROR_MESSAGE });
    expect(prepareReceiptFile).not.toHaveBeenCalled();
  });

  it("shows preparation errors inline and never issues a URL", async () => {
    const controller = createReceiptUploadController();
    controller.setFile(pdf());
    vi.mocked(prepareReceiptFile).mockRejectedValue(new ReceiptFileError("画像を読み込めませんでした"));
    expect(await controller.upload()).toEqual({ error: "画像を読み込めませんでした" });
    expect(controller.getSnapshot().status).toBe("error");
    expect(createReceiptUploadUrlAction).not.toHaveBeenCalled();
  });

  it("validates prepared output before requesting an upload URL", async () => {
    const controller = createReceiptUploadController();
    controller.setFile(pdf());
    vi.mocked(prepareReceiptFile).mockResolvedValue(new File(["bad"], "bad.svg", { type: "image/svg+xml" }));
    expect(await controller.upload()).toEqual({ error: RECEIPT_TYPE_ERROR_MESSAGE });
    expect(createReceiptUploadUrlAction).not.toHaveBeenCalled();
  });

  it("allows an empty HEIC MIME through preparation and issues the converted MIME", async () => {
    const heic = new File(["raw heic"], "receipt.heic", { type: "" });
    const converted = new File(["jpeg"], "receipt.jpg", { type: "image/jpeg" });
    const controller = createReceiptUploadController();
    vi.mocked(prepareReceiptFile).mockResolvedValue(converted);
    controller.setFile(heic);

    expect(await controller.upload()).toEqual({ filePath: FILE_PATH });
    expect(prepareReceiptFile).toHaveBeenCalledWith(heic);
    expect(createReceiptUploadUrlAction).toHaveBeenCalledWith({ size: converted.size, mimeType: "image/jpeg" });
  });

  it("rejects a second upload and file replacement while preparing or transferring", async () => {
    const controller = createReceiptUploadController();
    const selected = pdf();
    const replacement = new File(["next"], "next.pdf", { type: "application/pdf" });
    let finishPreparation!: (file: File) => void;
    let finishTransfer!: (result: { data: { path: string }; error: null }) => void;
    vi.mocked(prepareReceiptFile).mockImplementation(() => new Promise((resolve) => { finishPreparation = resolve; }));
    uploadToSignedUrl.mockImplementation(() => new Promise((resolve) => { finishTransfer = resolve; }));
    controller.setFile(selected);

    const pending = controller.upload();
    expect(controller.getSnapshot().status).toBe("preparing");
    controller.setFile(replacement);
    expect(controller.getSnapshot().file).toBe(selected);
    expect(await controller.upload()).toEqual({ error: "アップロード中です。しばらくお待ちください。" });

    finishPreparation(selected);
    await vi.waitFor(() => expect(uploadToSignedUrl).toHaveBeenCalledOnce());
    expect(controller.getSnapshot().status).toBe("uploading");
    controller.setFile(replacement);
    expect(controller.getSnapshot().file).toBe(selected);
    expect(await controller.upload()).toEqual({ error: "アップロード中です。しばらくお待ちください。" });

    finishTransfer({ data: { path: FILE_PATH }, error: null });
    expect(await pending).toEqual({ filePath: FILE_PATH });
    expect(createReceiptUploadUrlAction).toHaveBeenCalledOnce();
  });

  it("returns issuance errors and allows a retry", async () => {
    const controller = createReceiptUploadController();
    controller.setFile(pdf());
    vi.mocked(createReceiptUploadUrlAction).mockResolvedValueOnce({ error: "アップロード回数の上限です" });
    expect(await controller.upload()).toEqual({ error: "アップロード回数の上限です" });
    expect(controller.getSnapshot().error).toBe("アップロード回数の上限です");
    expect(await controller.upload()).toEqual({ filePath: FILE_PATH });
    expect(controller.getSnapshot()).toMatchObject({ status: "done", error: null });
    expect(createReceiptUploadUrlAction).toHaveBeenCalledTimes(2);
  });

  it("does not discard B's path when cancelled upload A finishes after B receives its path", async () => {
    const pathA = "member/aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa.pdf";
    const pathB = "member/bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb.pdf";
    const fileA = pdf();
    const fileB = new File(["second receipt"], "second.pdf", { type: "application/pdf" });
    const finishTransfers = new Map<string, (result: { data: { path: string }; error: null }) => void>();
    vi.mocked(createReceiptUploadUrlAction)
      .mockResolvedValueOnce({ success: true, filePath: pathA, token: "token-a" })
      .mockResolvedValueOnce({ success: true, filePath: pathB, token: "token-b" });
    vi.mocked(completeReceiptUploadAction).mockImplementation(async (input) => ({
      success: true,
      filePath: (input as { filePath: string }).filePath,
    }));
    uploadToSignedUrl.mockImplementation((path: string) => new Promise((resolve) => {
      finishTransfers.set(path, resolve as (result: { data: { path: string }; error: null }) => void);
    }));

    const controller = createReceiptUploadController();
    controller.setFile(fileA);
    const uploadA = controller.upload();
    await vi.waitFor(() => expect(finishTransfers.has(pathA)).toBe(true));

    controller.cancel();
    controller.setFile(fileB);
    const uploadB = controller.upload();
    await vi.waitFor(() => expect(finishTransfers.has(pathB)).toBe(true));

    finishTransfers.get(pathA)?.({ data: { path: pathA }, error: null });
    expect(await uploadA).toHaveProperty("error");
    expect(discardReceiptUpload).toHaveBeenCalledWith(pathA);
    expect(discardReceiptUpload).not.toHaveBeenCalledWith(pathB);
    expect(controller.getSnapshot()).toMatchObject({ file: fileB, status: "uploading", error: null });

    finishTransfers.get(pathB)?.({ data: { path: pathB }, error: null });
    expect(await uploadB).toEqual({ filePath: pathB });
    expect(completeReceiptUploadAction).toHaveBeenCalledWith({ filePath: pathB });
    expect(controller.getSnapshot()).toMatchObject({ file: fileB, status: "done", error: null });
    expect(discardReceiptUpload).not.toHaveBeenCalledWith(pathB);
  });

  it.each(["transfer error", "completion error", "completion path mismatch", "completion exception"] as const)(
    "preserves a newly selected file when a late %s finishes cleanup",
    async (failureStage) => {
      let finishDiscard!: (result: { success: true }) => void;
      vi.mocked(discardReceiptUpload).mockImplementation(() => new Promise((resolve) => {
        finishDiscard = resolve as (result: { success: true }) => void;
      }));
      if (failureStage === "transfer error") {
        uploadToSignedUrl.mockResolvedValueOnce({ data: null, error: { message: "transfer failed" } });
      } else if (failureStage === "completion error") {
        vi.mocked(completeReceiptUploadAction).mockResolvedValueOnce({ error: "completion failed" });
      } else if (failureStage === "completion path mismatch") {
        vi.mocked(completeReceiptUploadAction).mockResolvedValueOnce({ success: true, filePath: "member/different.pdf" });
      } else {
        vi.mocked(completeReceiptUploadAction).mockRejectedValueOnce(new Error("completion unavailable"));
      }

      const controller = createReceiptUploadController();
      const fileA = pdf();
      const fileB = new File(["new selection"], "new.pdf", { type: "application/pdf" });
      controller.setFile(fileA);
      const uploadA = controller.upload();
      await vi.waitFor(() => expect(discardReceiptUpload).toHaveBeenCalledWith(FILE_PATH));

      controller.cancel();
      controller.setFile(fileB);
      finishDiscard({ success: true });

      expect(await uploadA).toHaveProperty("error");
      expect(controller.getSnapshot()).toEqual({ file: fileB, status: "idle", error: null });
    },
  );

  it("cleans an issued path when cancellation happens while the issuance action is pending", async () => {
    const controller = createReceiptUploadController();
    controller.setFile(pdf());
    let finishIssue!: (result: { success: true; filePath: string; token: string }) => void;
    vi.mocked(createReceiptUploadUrlAction).mockImplementation(() => new Promise((resolve) => { finishIssue = resolve; }));
    const pending = controller.upload();
    await vi.waitFor(() => expect(createReceiptUploadUrlAction).toHaveBeenCalled());
    controller.cancel();
    finishIssue({ success: true, filePath: FILE_PATH, token: "opaque-upload-token" });
    expect(await pending).toHaveProperty("error");
    await vi.waitFor(() => expect(discardReceiptUpload).toHaveBeenCalledWith(FILE_PATH));
    expect(uploadToSignedUrl).not.toHaveBeenCalled();
  });

  it("ignores an issuance failure returned after cancellation", async () => {
    const controller = createReceiptUploadController();
    controller.setFile(pdf());
    let finishIssue!: (result: { error: string }) => void;
    vi.mocked(createReceiptUploadUrlAction).mockImplementation(() => new Promise((resolve) => { finishIssue = resolve; }));
    const pending = controller.upload();
    await vi.waitFor(() => expect(createReceiptUploadUrlAction).toHaveBeenCalled());
    controller.cancel();
    finishIssue({ error: "late failure" });

    expect(await pending).toHaveProperty("error");
    expect(controller.getSnapshot()).toEqual({ file: null, status: "idle", error: null });
    expect(discardReceiptUpload).not.toHaveBeenCalled();
  });

  it("does not issue an upload URL when preparation finishes after cancellation", async () => {
    const controller = createReceiptUploadController();
    controller.setFile(pdf());
    let finishPreparation!: (file: File) => void;
    vi.mocked(prepareReceiptFile).mockImplementation(() => new Promise((resolve) => { finishPreparation = resolve; }));
    const pending = controller.upload();
    controller.cancel();
    finishPreparation(pdf());
    expect(await pending).toHaveProperty("error");
    expect(createReceiptUploadUrlAction).not.toHaveBeenCalled();
  });

  it("discards the object again after a cancelled transfer settles", async () => {
    const objects = new Set<string>();
    const discardObservations: Array<{ objectPresent: boolean; transferSettled: boolean }> = [];
    let transferSettled = false;
    vi.mocked(discardReceiptUpload).mockImplementation(async (path) => {
      discardObservations.push({ objectPresent: objects.has(path), transferSettled });
      objects.delete(path);
      return { success: true };
    });
    const controller = createReceiptUploadController();
    controller.setFile(pdf());
    let finishTransfer!: (result: { data: { path: string }; error: null }) => void;
    uploadToSignedUrl.mockImplementation((path: string) => new Promise((resolve) => {
      finishTransfer = (result) => {
        objects.add(path);
        transferSettled = true;
        resolve(result);
      };
    }));
    const pending = controller.upload();
    await vi.waitFor(() => expect(uploadToSignedUrl).toHaveBeenCalled());
    controller.setFile(null);
    await vi.waitFor(() => expect(discardReceiptUpload).toHaveBeenCalledOnce());
    expect(objects.has(FILE_PATH)).toBe(false);
    expect(discardObservations).toEqual([{ objectPresent: false, transferSettled: false }]);

    finishTransfer({ data: { path: FILE_PATH }, error: null });
    expect(await pending).toHaveProperty("error");
    expect(objects.has(FILE_PATH)).toBe(false);
    expect(discardObservations).toEqual([
      { objectPresent: false, transferSettled: false },
      { objectPresent: true, transferSettled: true },
    ]);
    expect(completeReceiptUploadAction).not.toHaveBeenCalled();
  });

  it("does not discard a path retained while its transfer is in flight", async () => {
    const controller = createReceiptUploadController();
    controller.setFile(pdf());
    let finishTransfer!: (result: { data: { path: string }; error: null }) => void;
    uploadToSignedUrl.mockImplementation(() => new Promise((resolve) => { finishTransfer = resolve; }));
    const pending = controller.upload();
    await vi.waitFor(() => expect(uploadToSignedUrl).toHaveBeenCalled());

    controller.retain(FILE_PATH);
    controller.cancel();
    finishTransfer({ data: { path: FILE_PATH }, error: null });

    expect(await pending).toHaveProperty("error");
    expect(discardReceiptUpload).not.toHaveBeenCalled();
    expect(completeReceiptUploadAction).not.toHaveBeenCalled();
  });

  it("discards a cancelled transfer's object after an uncertain transfer rejection", async () => {
    const objects = new Set<string>();
    const discardObservations: Array<{ objectPresent: boolean; transferSettled: boolean }> = [];
    let transferSettled = false;
    vi.mocked(discardReceiptUpload).mockImplementation(async (path) => {
      discardObservations.push({ objectPresent: objects.has(path), transferSettled });
      objects.delete(path);
      return { success: true };
    });
    const controller = createReceiptUploadController();
    controller.setFile(pdf());
    let failTransfer!: (error: Error) => void;
    uploadToSignedUrl.mockImplementation((path: string) => new Promise((_, reject) => {
      failTransfer = (error) => {
        objects.add(path);
        transferSettled = true;
        reject(error);
      };
    }));
    const pending = controller.upload();
    await vi.waitFor(() => expect(uploadToSignedUrl).toHaveBeenCalled());
    controller.cancel();
    await vi.waitFor(() => expect(discardReceiptUpload).toHaveBeenCalledOnce());
    expect(discardObservations).toEqual([{ objectPresent: false, transferSettled: false }]);

    failTransfer(new TypeError("connection lost after upload"));
    expect(await pending).toHaveProperty("error");
    expect(objects.has(FILE_PATH)).toBe(false);
    expect(discardObservations).toEqual([
      { objectPresent: false, transferSettled: false },
      { objectPresent: true, transferSettled: true },
    ]);
    expect(completeReceiptUploadAction).not.toHaveBeenCalled();
  });

  it("cleans a completed upload returned after cancellation", async () => {
    const controller = createReceiptUploadController();
    controller.setFile(pdf());
    let finishComplete!: (result: { success: true; filePath: string }) => void;
    vi.mocked(completeReceiptUploadAction).mockImplementation(() => new Promise((resolve) => { finishComplete = resolve; }));
    const pending = controller.upload();
    await vi.waitFor(() => expect(completeReceiptUploadAction).toHaveBeenCalled());
    controller.cancel();
    finishComplete({ success: true, filePath: FILE_PATH });
    expect(await pending).toHaveProperty("error");
    await vi.waitFor(() => expect(discardReceiptUpload).toHaveBeenCalledWith(FILE_PATH));
  });

  it("maps Storage payload, MIME, and network errors to clear Japanese messages", async () => {
    const controller = createReceiptUploadController();
    controller.setFile(pdf());
    uploadToSignedUrl.mockResolvedValueOnce({ data: null, error: { statusCode: "413", message: "Payload too large" } });
    expect(await controller.upload()).toEqual({ error: "ファイルサイズが大きすぎます（最大10MB）" });

    vi.mocked(discardReceiptUpload).mockClear();
    vi.mocked(completeReceiptUploadAction).mockClear();
    uploadToSignedUrl.mockResolvedValueOnce({ data: null, error: { statusCode: "415", message: "mime type is not supported" } });
    expect(await controller.upload()).toEqual({ error: RECEIPT_TYPE_ERROR_MESSAGE });
    expect(completeReceiptUploadAction).not.toHaveBeenCalled();

    uploadToSignedUrl.mockRejectedValueOnce(new TypeError("Failed to fetch"));
    expect(await controller.upload()).toEqual({ error: "通信に失敗しました。ネットワークを確認して再試行してください" });
  });

  it("checks size after image compression and sends the prepared descriptor", async () => {
    const largeImage = new File(
      [new Uint8Array(MAX_RECEIPT_FILE_SIZE_BYTES + 1)],
      "large.jpg",
      { type: "image/jpeg" },
    );
    const compressedImage = new File(["small"], "large.webp", { type: "image/webp" });
    expect(selectReceiptFile([largeImage])).toEqual({ file: largeImage, error: null });

    const controller = createReceiptUploadController();
    vi.mocked(prepareReceiptFile).mockResolvedValue(compressedImage);
    controller.setFile(largeImage);

    expect(await controller.upload()).toEqual({ filePath: FILE_PATH });
    expect(prepareReceiptFile).toHaveBeenCalledWith(largeImage);
    expect(createReceiptUploadUrlAction).toHaveBeenCalledWith({ size: compressedImage.size, mimeType: "image/webp" });
  });

  it("defers cleanup until the in-flight save finishes", async () => {
    const controller = createReceiptUploadController();
    controller.setFile(pdf());
    let finishSave!: () => void;
    const saving = controller.withSubmission(async () => {
      await controller.upload();
      await new Promise<void>((resolve) => { finishSave = resolve; });
    });
    await vi.waitFor(() => expect(controller.getSnapshot().status).toBe("done"));
    controller.cancel();
    expect(discardReceiptUpload).not.toHaveBeenCalled();
    finishSave();
    await saving;
    expect(discardReceiptUpload).toHaveBeenCalledWith(FILE_PATH);
  });

  it("cleans a completed upload when the save action rejects", async () => {
    const controller = createReceiptUploadController();
    controller.setFile(pdf());
    await expect(controller.withSubmission(async () => {
      expect(await controller.upload()).toEqual({ filePath: FILE_PATH });
      throw new Error("save failed");
    })).rejects.toThrow("save failed");
    expect(discardReceiptUpload).toHaveBeenCalledWith(FILE_PATH);
  });

  it("unsubscribes store listeners on cleanup", () => {
    const controller = createReceiptUploadController();
    const listener = vi.fn();
    const unsubscribe = controller.subscribe(listener);
    unsubscribe();
    controller.setFile(pdf());
    expect(listener).not.toHaveBeenCalled();
  });
});
