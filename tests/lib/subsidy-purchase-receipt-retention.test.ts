import { beforeEach, expect, it, vi } from "vitest";
import { createReceiptUploadController } from "@/lib/receipt-upload-controller";
import { completeReceiptUploadAction, createReceiptUploadUrlAction } from "@/app/receipt-upload-actions";
import { discardReceiptUpload } from "@/app/actions";
vi.mock("@/app/receipt-upload-actions", () => ({ createReceiptUploadUrlAction: vi.fn(), completeReceiptUploadAction: vi.fn() }));
vi.mock("@/app/actions", () => ({ discardReceiptUpload: vi.fn() }));
vi.mock("@/utils/supabase/client", () => ({ createClient: () => ({ storage: { from: () => ({ uploadToSignedUrl: async () => ({ data: {}, error: null }) }) } }) }));
vi.mock("@/lib/image", () => ({ prepareReceiptFile: async (file: File) => file, getReceiptFileErrorMessage: () => "error" }));
beforeEach(() => {
  vi.resetAllMocks();
  vi.mocked(createReceiptUploadUrlAction).mockResolvedValue({ success: true, filePath: "actor/purchase.pdf", token: "test-token" });
  vi.mocked(completeReceiptUploadAction).mockResolvedValue({ success: true, filePath: "actor/purchase.pdf" });
  vi.mocked(discardReceiptUpload).mockResolvedValue({ success: true });
});
it("retains an uploaded receipt across uncertain purchase submission and dialog disposal", async () => {
  const controller = createReceiptUploadController();
  controller.setFile(new File(["receipt"], "receipt.pdf", { type: "application/pdf" }));
  await controller.withSubmission(async () => {
    const result = await controller.upload();
    if (result.filePath) controller.retain(result.filePath);
    // A request may have committed even though no response was received.
    return { uncertain: true };
  });
  controller.cancel();
  await Promise.resolve();
  expect(createReceiptUploadUrlAction).toHaveBeenCalledOnce();
  expect(discardReceiptUpload).not.toHaveBeenCalled();
});
