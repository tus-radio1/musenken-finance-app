import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";
import type { LinkedItemDetail as Detail, ItemFiling } from "@/lib/subsidy-filing-data";
import type { SubsidyLinkedEvidence } from "@/lib/subsidy-status";

vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh: vi.fn() }) }));
vi.mock("@/app/(authenticated)/subsidies/purchase-actions", () => ({ correctLinkedPurchaseAllocation: vi.fn() }));
vi.mock("@/app/(authenticated)/subsidies/correction-actions", () => ({ fetchCorrectionCandidates: vi.fn() }));

const { LinkedStatusPreview, uncheckablePurchaseCount } = await import("@/app/(authenticated)/subsidies/manage/_components/linked-status-preview");
const { LinkedItemDetail, partialPurchaseLabel } = await import("@/app/(authenticated)/subsidies/manage/_components/linked-item-detail");
const { FiledBadge, isFiledLinkedItem } = await import("@/components/subsidy/filed-badge");

const evidence: SubsidyLinkedEvidence = {
  purchase_link_count: 2, confirmed_count: 1, confirmed_total: 9000, pending_count: 1, invalid_count: 0,
  rejected_count: 0, requested_amount: 12000, approved_amount: 10000, partial_purchase: true,
  partial_acknowledgement_required: true, grant_link_count: 0, filing_count: 1, next_filing_no: 2,
};
const preview = (props: Partial<Parameters<typeof LinkedStatusPreview>[0]>) => renderToStaticMarkup(createElement(LinkedStatusPreview, {
  evidence, to: "receipt_submitted", filingLockedBefore: false, filingSnapshot: "none", ...props,
}));

describe("linked status preview", () => {
  it("shows the evidence panel with confirmed, pending, requested and approved amounts", () => {
    const html = preview({});
    for (const text of ["確認済み購入額", "9,000", "1件", "未承認の購入", "申請額", "12,000", "算定額", "10,000"]) expect(html).toContain(text);
  });

  it("shows the filing consequence only when a snapshot will be created", () => {
    expect(preview({ filingSnapshot: "created" })).toContain("提出すると、この品目の購入内容は変更できなくなります");
    expect(preview({ filingSnapshot: "created" })).toContain("第2回");
    expect(preview({ filingSnapshot: "none" })).not.toContain("提出すると");
  });

  it("does not report pending purchases as uncheckable (review F1)", () => {
    // invalid_count includes the pending purchase, which is already listed as 未承認.
    expect(uncheckablePurchaseCount({ invalid_count: 1, pending_count: 1 })).toBe(0);
    expect(preview({ evidence: { ...evidence, invalid_count: 1, pending_count: 1 } })).not.toContain("確認できない購入");
    expect(uncheckablePurchaseCount({ invalid_count: 3, pending_count: 1 })).toBe(2);
    const html = preview({ evidence: { ...evidence, invalid_count: 3, pending_count: 1 } });
    expect(html).toContain("確認できない購入");
    expect(html).toContain("2件（領収書・金額を確認してください）");
    expect(uncheckablePurchaseCount({ invalid_count: 0, pending_count: 2 })).toBe(0);
  });

  it("explains 未執行 and the retained lock", () => {
    expect(preview({ to: "unexecuted" })).toContain("購入は班の支出として残ります");
    expect(preview({ to: "approved", filingLockedBefore: true })).toContain("変更ロックは解除されません");
    expect(preview({ to: "receipt_submitted", filingLockedBefore: true })).not.toContain("変更ロックは解除されません");
  });
});

const link = { role: "purchase" as const, items: [{ id: "item", name: "測定器", status: "approved", version: 3, allocated_amount: 12000 }] };
const detail: Detail = {
  purchaseLinkCount: 2, grantLinkCount: 0,
  purchases: [
    { transactionId: "tx", allocatedAmount: 12000, visible: true, version: 4, date: "2026-11-20", amount: 15000, description: "測定器購入", approvalStatus: "refunded", confirmed: true, link },
    { transactionId: "hidden", allocatedAmount: 500, visible: false, version: null, date: null, amount: null, description: null, approvalStatus: null, confirmed: false, link: null },
  ],
};
const filing: ItemFiling = {
  id: "f1", filingNo: 1, filedAt: "2026-12-08T03:00:00Z", filedByName: "会計担当", fromStatus: "receipt_received", reason: null,
  totals: { confirmedPurchaseTotal: 12000, requestedAmount: 15000, approvedAmount: 10000, partialPurchase: true, partialPurchaseConfirmed: true },
  purchases: [{ transactionId: "tx", date: "2026-11-20", amount: 15000, description: "測定器購入", allocatedAmount: 12000, approvalStatus: "refunded", receiptUrl: "actor/r.pdf" }],
};
const detailHtml = (props: Partial<Parameters<typeof LinkedItemDetail>[0]>) => renderToStaticMarkup(createElement(LinkedItemDetail, {
  itemName: "測定器", detail, filings: [filing], canCorrect: false, ...props,
}));

describe("linked item detail", () => {
  it("lists purchases, hidden purchases and the filing history with receipts through the receipt route", () => {
    const html = detailHtml({});
    for (const text of ["測定器購入", "閲覧できないか削除された購入", "第1回", "会計担当", "/api/receipts?path=actor%2Fr.pdf"]) expect(html).toContain(text);
    expect(html).not.toContain("紐付けを訂正");
  });

  it("offers the correction only to admins on refunded purchases", () => {
    expect(detailHtml({ canCorrect: true })).toContain("紐付けを訂正");
    const pendingDetail = { ...detail, purchases: [{ ...detail.purchases[0], approvalStatus: "approved" }] };
    expect(detailHtml({ canCorrect: true, detail: pendingDetail })).not.toContain("紐付けを訂正");
  });

  it("labels a partial purchase as confirmed only from the acknowledgement flag (review N6)", () => {
    expect(partialPurchaseLabel({ partialPurchase: true, partialPurchaseConfirmed: true })).toBe(" / 一部購入（確認済み）");
    expect(partialPurchaseLabel({ partialPurchase: true, partialPurchaseConfirmed: false })).toBe(" / 一部購入");
    expect(partialPurchaseLabel({ partialPurchase: false, partialPurchaseConfirmed: false })).toBe("");
    const unconfirmed = { ...filing, totals: { ...filing.totals, partialPurchaseConfirmed: false } };
    const html = detailHtml({ filings: [unconfirmed] });
    expect(html).toContain("一部購入");
    expect(html).not.toContain("一部購入（確認済み）");
    expect(detailHtml({})).toContain("一部購入（確認済み）");
  });

  it("does not label a full purchase as partial even when the acknowledgement flag is set (review N1)", () => {
    expect(partialPurchaseLabel({ partialPurchase: false, partialPurchaseConfirmed: true })).toBe("");
    const full = { ...filing, totals: { ...filing.totals, partialPurchase: false, partialPurchaseConfirmed: true } };
    const html = detailHtml({ filings: [full] });
    expect(html).not.toContain("一部購入");
  });

  it("shows read failures as errors, never as empty lists", () => {
    const html = detailHtml({ detail: null, filings: null });
    expect(html).toContain("購入を取得できませんでした");
    expect(html).toContain("提出記録を取得できませんでした");
    expect(html).not.toContain("提出記録はありません");
  });
});

describe("applicant filed badge", () => {
  it("marks only filing-locked linked items", () => {
    expect(isFiledLinkedItem({ ledger_mode: "linked", filing_locked: true })).toBe(true);
    expect(isFiledLinkedItem({ ledger_mode: "legacy_virtual", filing_locked: true })).toBe(false);
    expect(isFiledLinkedItem({ ledger_mode: "linked", filing_locked: false })).toBe(false);
    expect(renderToStaticMarkup(createElement(FiledBadge))).toContain("提出済");
  });
});
