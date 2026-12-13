import { beforeEach, describe, expect, it, vi } from "vitest";
import { MAX_RECEIPT_FILE_SIZE_BYTES } from "@/lib/receipt-upload";

const USER_ID = "11111111-1111-4111-8111-111111111111";
const OWNED_PDF = `${USER_ID}/aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa.pdf`;

const state: {
  auth: { ok: true; context: { userId: string }; access: object } | { ok: false; error: string };
  tier7: boolean;
  rateLimit: { success: boolean; resetAt: number };
} = {
  auth: { ok: true, context: { userId: USER_ID }, access: {} },
  tier7: false,
  rateLimit: { success: true, resetAt: 0 },
};

const createSignedUploadUrl = vi.fn();
const info = vi.fn();
const remove = vi.fn();
const checkRateLimit = vi.fn();
const createAdminClient = vi.fn(() => ({ storage: { from: () => ({ createSignedUploadUrl, info, remove }) } }));
const removeUnreferencedReceipt = vi.fn();
const reportError = vi.fn();

vi.mock("@/utils/supabase/server", () => ({
  createAdminClient,
}));
vi.mock("@/lib/receipt-storage", () => ({ removeUnreferencedReceipt }));
vi.mock("@/lib/report-error", () => ({ reportError }));
vi.mock("@/lib/auth/context", () => ({
  resolveAuthWithRoles: () => Promise.resolve(state.auth),
}));
vi.mock("@/lib/roles/permissions", () => ({ isTier7: () => state.tier7 }));
vi.mock("@/lib/rate-limit", () => ({ uploadRateLimiter: { check: checkRateLimit } }));

const { createReceiptUploadUrlAction, completeReceiptUploadAction } =
  await import("@/app/receipt-upload-actions");

beforeEach(() => {
  vi.clearAllMocks();
  state.auth = { ok: true, context: { userId: USER_ID }, access: {} };
  state.tier7 = false;
  state.rateLimit = { success: true, resetAt: 0 };
  checkRateLimit.mockImplementation(async () => state.rateLimit);
  createSignedUploadUrl.mockResolvedValue({ data: { token: "opaque-token" }, error: null });
  info.mockResolvedValue({ data: { size: 128, contentType: "application/pdf" }, error: null });
  remove.mockResolvedValue({ data: [], error: null });
  removeUnreferencedReceipt.mockResolvedValue(false);
});

describe("createReceiptUploadUrlAction", () => {
  it("requires authentication and keeps the Tier 7 denial", async () => {
    state.auth = { ok: false, error: "ログインしてください" };
    expect(await createReceiptUploadUrlAction({ size: 1, mimeType: "application/pdf" })).toHaveProperty("error");
    expect(checkRateLimit).not.toHaveBeenCalled();
    expect(createSignedUploadUrl).not.toHaveBeenCalled();
    expect(createAdminClient).not.toHaveBeenCalled();

    state.auth = { ok: true, context: { userId: USER_ID }, access: {} };
    state.tier7 = true;
    expect(await createReceiptUploadUrlAction({ size: 1, mimeType: "application/pdf" })).toEqual({ error: "申請の作成権限がありません" });
    expect(checkRateLimit).not.toHaveBeenCalled();
    expect(createAdminClient).not.toHaveBeenCalled();
  });

  it("rejects missing or malformed descriptors and extra client fields before signing", async () => {
    for (const input of [
      undefined,
      {},
      { size: 1 },
      { mimeType: "application/pdf" },
      { size: "1", mimeType: "application/pdf" },
      { size: 1.5, mimeType: "application/pdf" },
      { size: 0, mimeType: "application/pdf" },
      { size: -1, mimeType: "application/pdf" },
      { size: MAX_RECEIPT_FILE_SIZE_BYTES + 1, mimeType: "application/pdf" },
      { size: Number.MAX_SAFE_INTEGER + 1, mimeType: "application/pdf" },
      { size: 1, mimeType: "text/html" },
      { size: 1, mimeType: "application/pdf", filePath: OWNED_PDF },
      { size: 1, mimeType: "application/pdf", bucket: "receipts" },
    ]) {
      expect(await createReceiptUploadUrlAction(input)).toHaveProperty("error");
    }
    expect(checkRateLimit).not.toHaveBeenCalled();
    expect(createSignedUploadUrl).not.toHaveBeenCalled();
    expect(createAdminClient).not.toHaveBeenCalled();
    expect(remove).not.toHaveBeenCalled();
  });

  it("accepts exactly the limit and signs a server-generated path with upsert disabled", async () => {
    const result = await createReceiptUploadUrlAction({
      size: MAX_RECEIPT_FILE_SIZE_BYTES,
      mimeType: "application/pdf",
    });

    expect(result).toMatchObject({ success: true, token: "opaque-token" });
    const filePath = (result as { filePath: string }).filePath;
    expect(filePath).toMatch(new RegExp(`^${USER_ID}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\.pdf$`));
    expect(createSignedUploadUrl).toHaveBeenCalledWith(filePath, { upsert: false });
    expect(checkRateLimit).toHaveBeenCalledOnce();
  });

  it("preserves the rate-limit denial message and spends one quota check per issuance", async () => {
    state.rateLimit = { success: false, resetAt: Date.now() + 120_000 };
    const result = await createReceiptUploadUrlAction({ size: 1, mimeType: "image/png" });
    expect(result).toEqual({ error: "アップロード回数の上限に達しました。2分後に再試行してください。" });
    expect(checkRateLimit).toHaveBeenCalledOnce();
    expect(createSignedUploadUrl).not.toHaveBeenCalled();
    expect(createAdminClient).not.toHaveBeenCalled();
  });

  it("returns a bounded error when signing fails", async () => {
    createSignedUploadUrl.mockResolvedValue({ data: null, error: { message: "private storage detail" } });
    const result = await createReceiptUploadUrlAction({ size: 1, mimeType: "application/pdf" });
    expect(result).toEqual({ error: "アップロードに失敗しました" });
    expect(JSON.stringify(result)).not.toContain("private storage detail");
  });

  it("returns a bounded error when the signing promise rejects", async () => {
    createSignedUploadUrl.mockRejectedValue(new Error("private signing detail"));
    const result = await createReceiptUploadUrlAction({ size: 1, mimeType: "application/pdf" });
    expect(result).toEqual({ error: "アップロードに失敗しました" });
    expect(JSON.stringify(result)).not.toContain("private signing detail");
  });

  it("reports signing failures, a missing token and rejections to Sentry without changing the result", async () => {
    createSignedUploadUrl.mockResolvedValueOnce({ data: null, error: { message: "storage down" } });
    await createReceiptUploadUrlAction({ size: 1, mimeType: "application/pdf" });
    createSignedUploadUrl.mockResolvedValueOnce({ data: {}, error: null });
    await createReceiptUploadUrlAction({ size: 1, mimeType: "application/pdf" });
    createSignedUploadUrl.mockRejectedValueOnce(new Error("network"));
    await createReceiptUploadUrlAction({ size: 1, mimeType: "application/pdf" });

    expect(reportError).toHaveBeenCalledTimes(3);
    expect(reportError).toHaveBeenNthCalledWith(1, { message: "storage down" }, "createReceiptUploadUrl");
    expect(reportError).toHaveBeenNthCalledWith(2, expect.any(Error), "createReceiptUploadUrl");
  });

  it("does not report a rate-limit denial", async () => {
    state.rateLimit = { success: false, resetAt: Date.now() + 60_000 };
    await createReceiptUploadUrlAction({ size: 1, mimeType: "application/pdf" });

    expect(reportError).not.toHaveBeenCalled();
  });
});

describe("completeReceiptUploadAction", () => {
  it("checks ownership, reads the object metadata, and does not spend upload quota", async () => {
    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual({ success: true, filePath: OWNED_PDF });
    expect(info).toHaveBeenCalledWith(OWNED_PDF);
    expect(checkRateLimit).not.toHaveBeenCalled();
  });

  it("requires authentication and denies Tier 7", async () => {
    state.auth = { ok: false, error: "ログインしてください" };
    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toHaveProperty("error");
    expect(info).not.toHaveBeenCalled();

    state.auth = { ok: true, context: { userId: USER_ID }, access: {} };
    state.tier7 = true;
    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual({ error: "申請の変更権限がありません" });
    expect(info).not.toHaveBeenCalled();
  });

  it("rejects foreign paths and traversal before Storage access", async () => {
    expect(await completeReceiptUploadAction({ filePath: `22222222-2222-4222-8222-222222222222/${OWNED_PDF}` })).toHaveProperty("error");
    expect(await completeReceiptUploadAction({ filePath: `${USER_ID}/../other/receipt.pdf` })).toHaveProperty("error");
    expect(await completeReceiptUploadAction({ filePath: `${USER_ID}/aaaaaaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa.pdf` })).toHaveProperty("error");
    expect(await completeReceiptUploadAction({ filePath: `${USER_ID}/folder/aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa.pdf` })).toHaveProperty("error");
    expect(info).not.toHaveBeenCalled();
  });

  it("fails closed when the object is missing or Storage metadata cannot be read", async () => {
    info.mockResolvedValueOnce({ data: null, error: { message: "missing" } });
    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual({ error: "アップロードした書類を確認できませんでした" });
    info.mockRejectedValueOnce(new Error("network details"));
    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual({ error: "アップロードした書類を確認できませんでした" });
    expect(remove).not.toHaveBeenCalled();
  });

  it("reports unexpected Storage failures but not a missing object (404)", async () => {
    info.mockResolvedValueOnce({ data: null, error: { message: "Object not found", statusCode: "404" } });
    await completeReceiptUploadAction({ filePath: OWNED_PDF });
    expect(reportError).not.toHaveBeenCalled();

    info.mockResolvedValueOnce({ data: null, error: { message: "storage down", statusCode: "500" } });
    await completeReceiptUploadAction({ filePath: OWNED_PDF });
    info.mockRejectedValueOnce(new Error("network details"));
    await completeReceiptUploadAction({ filePath: OWNED_PDF });

    expect(reportError).toHaveBeenCalledTimes(2);
    expect(reportError).toHaveBeenCalledWith(expect.anything(), "completeReceiptUpload");
  });

  it("fails closed on malformed metadata including absent, zero, fractional, or string sizes and missing MIME", async () => {
    const malformedMetadata = [
      { contentType: "application/pdf" },
      { size: 0, contentType: "application/pdf" },
      { size: 1.5, contentType: "application/pdf" },
      { size: "128", contentType: "application/pdf" },
      { size: 128 },
      { size: MAX_RECEIPT_FILE_SIZE_BYTES + 1, contentType: "application/pdf" },
      { size: 128, contentType: "text/html" },
    ];

    for (const data of malformedMetadata) {
      info.mockResolvedValueOnce({ data, error: null });
      expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual({ error: "書類の形式またはサイズが正しくありません" });
    }
    expect(removeUnreferencedReceipt).toHaveBeenCalledTimes(malformedMetadata.length);
    expect(remove).not.toHaveBeenCalled();
  });

  it("keeps a referenced mismatched object and returns the verification error", async () => {
    info.mockResolvedValueOnce({ data: { size: 128, contentType: "image/png" }, error: null });
    removeUnreferencedReceipt.mockResolvedValueOnce(false);

    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual({ error: "書類の形式またはサイズが正しくありません" });
    expect(removeUnreferencedReceipt).toHaveBeenCalledWith(OWNED_PDF, USER_ID);
    expect(remove).not.toHaveBeenCalled();
  });

  it("cleans an unreferenced mismatched object but still returns the verification error", async () => {
    info.mockResolvedValueOnce({ data: { size: 128, contentType: "image/png" }, error: null });
    removeUnreferencedReceipt.mockResolvedValueOnce(true);

    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual({ error: "書類の形式またはサイズが正しくありません" });
    expect(removeUnreferencedReceipt).toHaveBeenCalledWith(OWNED_PDF, USER_ID);
    expect(remove).not.toHaveBeenCalled();
  });

  it("returns the metadata error even if protected cleanup unexpectedly rejects", async () => {
    info.mockResolvedValueOnce({ data: { size: 128, contentType: "image/png" }, error: null });
    removeUnreferencedReceipt.mockRejectedValueOnce(new Error("cleanup detail"));

    expect(await completeReceiptUploadAction({ filePath: OWNED_PDF })).toEqual({ error: "書類の形式またはサイズが正しくありません" });
    expect(remove).not.toHaveBeenCalled();
  });

  it("rejects a path with an unsupported extension", async () => {
    expect(await completeReceiptUploadAction({ filePath: `${USER_ID}/aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa.txt` })).toHaveProperty("error");
    expect(info).not.toHaveBeenCalled();
  });
});
