import { beforeEach, expect, it, vi } from "vitest";
import { createReceiptUploadController } from "@/lib/receipt-upload-controller";
import { uploadReceiptAction, discardReceiptUpload } from "@/app/actions";
vi.mock("@/app/actions", () => ({ uploadReceiptAction: vi.fn(), discardReceiptUpload: vi.fn() }));
vi.mock("@/lib/image", () => ({ prepareReceiptFile: async (file: File) => file, getReceiptFileErrorMessage: () => "error" }));
beforeEach(() => {
  vi.resetAllMocks();
  vi.mocked(uploadReceiptAction).mockResolvedValue({ success: true, filePath: "actor/purchase.pdf" });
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
  expect(uploadReceiptAction).toHaveBeenCalledOnce();
  expect(discardReceiptUpload).not.toHaveBeenCalled();
});
