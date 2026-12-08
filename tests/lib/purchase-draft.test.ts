import { expect, it } from "vitest";
import { canClosePurchaseDraft } from "@/lib/purchase-draft";

it("keeps a draft with an uncertain purchase outcome open until explicit discard", () => {
  expect(canClosePurchaseDraft(false, false)).toBe(true);
  expect(canClosePurchaseDraft(true, false)).toBe(false);
  expect(canClosePurchaseDraft(true, true)).toBe(true);
});
