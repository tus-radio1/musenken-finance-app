import { describe, expect, it } from "vitest";
import { classifyReceipts, collectReferences, intentState } from "@/lib/receipt-orphan-report.mjs";

const OWNER = "11111111-1111-4111-8111-111111111111";
const NOW = new Date("2026-12-16T12:00:00.000Z");
const hoursAgo = (hours: number) => new Date(NOW.getTime() - hours * 3_600_000).toISOString();
const file = (name: string) => ({ name, size: 10, created_at: hoursAgo(48) });
const p = (name: string) => `${OWNER}/${name}`;

const emptyRows = { transactions: [], subsidyItems: [], filings: [] };
const base = { auditReferences: new Set<string>(), claims: new Set<string>(), intents: [], now: NOW };

describe("collectReferences", () => {
  it("reads transactions, subsidy items, filing receipt_paths, and filing snapshots", () => {
    const references = collectReferences({
      transactions: [{ id: "t1", receipt_url: p("a.pdf") }, { id: "t2", receipt_url: null }],
      subsidyItems: [{ id: "s1", receipt_url: p("b.pdf"), evidence_url: p("c.pdf") }],
      filings: [{
        id: "f1", receipt_paths: [p("d.pdf")],
        snapshot: { purchases: [{ receipt_url: `https://host/storage/v1/object/public/receipts/${p("e.pdf")}` }] },
      }],
    });

    expect(references.map((r) => [r.name, r.source, r.id])).toEqual([
      [p("a.pdf"), "transactions.receipt_url", "t1"],
      [p("b.pdf"), "subsidy_items.receipt_url", "s1"],
      [p("c.pdf"), "subsidy_items.evidence_url", "s1"],
      [p("d.pdf"), "subsidy_item_filings.receipt_paths", "f1"],
      [p("e.pdf"), "subsidy_item_filings.snapshot", "f1"],
    ]);
  });

  it("tolerates a filing without paths or snapshot", () => {
    expect(collectReferences({ ...emptyRows, filings: [{ id: "f", receipt_paths: null }] })).toEqual([]);
  });
});

describe("classifyReceipts", () => {
  it("does not report a file that only a filing references as an orphan", () => {
    const references = collectReferences({ ...emptyRows, filings: [{ id: "f1", receipt_paths: [p("filed.pdf")] }] });

    const { orphans, referenced } = classifyReceipts({ ...base, files: [file(p("filed.pdf")), file(p("loose.pdf"))], references });

    expect(orphans.map((o) => o.name)).toEqual([p("loose.pdf")]);
    expect(referenced.has(p("filed.pdf"))).toBe(true);
  });

  it("classifies orphans by audit trail, cleanup claim, and intent state", () => {
    const intents = [
      { path: p("pending.png"), created_at: hoursAgo(2), verified_at: null, deleted_at: null },
      { path: p("verified.png"), created_at: hoursAgo(30), verified_at: hoursAgo(29), deleted_at: null },
      { path: p("never.png"), created_at: hoursAgo(30), verified_at: null, deleted_at: null },
      { path: p("gone.png"), created_at: hoursAgo(30), verified_at: null, deleted_at: hoursAgo(1) },
    ];

    const { orphans } = classifyReceipts({
      ...base, intents, references: [],
      files: ["pending.png", "verified.png", "never.png", "gone.png", "legacy.png"].map((n) => file(p(n))),
      claims: new Set([p("gone.png")]),
      auditReferences: new Set([p("legacy.png")]),
    });

    const byName = Object.fromEntries(orphans.map((o) => [o.name.split("/")[1], o]));
    expect(byName["pending.png"]).toMatchObject({ intentState: "pending_within_24h", claim: "unclaimed", audit: "never_referenced" });
    expect(byName["verified.png"].intentState).toBe("verified_unattached");
    expect(byName["never.png"].intentState).toBe("never_verified");
    expect(byName["gone.png"]).toMatchObject({ intentState: "intent_deleted", claim: "claimed" });
    expect(byName["legacy.png"]).toMatchObject({ intentState: "legacy_no_intent", audit: "in_audit_log" });
  });

  it("lists references whose object does not exist as dangling, including filing references", () => {
    const references = collectReferences({
      transactions: [{ id: "t1", receipt_url: p("exists.pdf") }, { id: "t2", receipt_url: p("missing.pdf") }],
      subsidyItems: [],
      filings: [{ id: "f1", receipt_paths: [p("missing-filed.pdf")] }],
    });

    const { dangling } = classifyReceipts({ ...base, files: [file(p("exists.pdf"))], references });

    expect(dangling.map((d) => [d.source, d.id, d.name])).toEqual([
      ["transactions.receipt_url", "t2", p("missing.pdf")],
      ["subsidy_item_filings.receipt_paths", "f1", p("missing-filed.pdf")],
    ]);
  });
});

describe("intentState", () => {
  it("uses exactly the 24 hour boundary and treats a null verified_at as never verified", () => {
    const at = (hours: number) => ({ path: "x", created_at: hoursAgo(hours), verified_at: null, deleted_at: null });
    expect(intentState(at(23.9), NOW.getTime())).toBe("pending_within_24h");
    expect(intentState(at(24), NOW.getTime())).toBe("never_verified");
  });
});
