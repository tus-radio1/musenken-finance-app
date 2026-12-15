import { describe, expect, it } from "vitest";
import { receiptAttachmentErrorMessage } from "@/lib/receipt-attachment-errors";

describe("receiptAttachmentErrorMessage", () => {
  it.each([
    ["receipt_not_owned", "自分でアップロードした書類だけ添付できます"],
    ["receipt_object_missing", "添付する書類が見つかりません。もう一度アップロードしてください"],
    ["receipt_object_invalid", "書類の形式またはサイズが正しくありません"],
    ["receipt_upload_unverified", "書類のアップロードが完了していません。もう一度アップロードしてください"],
  ])("maps %s to its Japanese message", (message, expected) => {
    expect(receiptAttachmentErrorMessage({ code: "23514", message })).toBe(expected);
  });

  it.each([
    null,
    undefined,
    "receipt_not_owned",
    {},
    { message: 42 },
    { message: "db down" },
    { message: "receipt_not_owned: extra detail" },
    { message: "toString" },
  ])("returns null for %j", (error) => {
    expect(receiptAttachmentErrorMessage(error)).toBeNull();
  });
});
