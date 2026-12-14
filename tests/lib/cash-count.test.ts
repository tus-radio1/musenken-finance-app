import { describe, expect, it } from "vitest";
import {
  CASH_CURRENCIES,
  JPY_DENOMINATIONS,
  MAX_CASH_QUANTITY,
  MAX_FOREIGN_ITEMS,
  cashCountInputSchema,
  currencyLabel,
  describeCashDifference,
  emptyYen,
  foreignItemTotalText,
  foreignTotalsByCurrency,
  jpyBreakdown,
  jpyTotal,
  parseForeignItems,
  type ForeignItem,
} from "@/lib/cash-count";
import { formatCurrency } from "@/lib/format";

function validInput(overrides: Record<string, unknown> = {}) {
  return {
    countedOn: "2026-12-14",
    yen: emptyYen(),
    foreignItems: [],
    note: null,
    ...overrides,
  };
}

const usd = (denomination: number, quantity: number): ForeignItem => ({
  currency: "USD",
  denomination,
  quantity,
});

describe("JPY totals", () => {
  it("lists bills and coins largest first with the decided face values", () => {
    expect(JPY_DENOMINATIONS.map((d) => d.value)).toEqual([
      10000, 5000, 2000, 1000, 500, 100, 50, 10, 5, 1,
    ]);
    expect(JPY_DENOMINATIONS.filter((d) => d.kind === "bill")).toHaveLength(4);
    expect(JPY_DENOMINATIONS.filter((d) => d.kind === "coin")).toHaveLength(6);
  });

  it("is 0 for an empty count", () => {
    expect(jpyTotal(emptyYen())).toBe(0);
  });

  it("multiplies each denomination by its quantity and sums them", () => {
    const yen = { ...emptyYen(), yen_10000: 2, yen_2000: 1, yen_500: 3, yen_1: 7 };
    expect(jpyTotal(yen)).toBe(23_507);
    expect(jpyBreakdown(yen).find((row) => row.key === "yen_500")).toMatchObject({
      quantity: 3,
      subtotal: 1500,
    });
  });

  it("handles the largest allowed count of every denomination", () => {
    const yen = Object.fromEntries(
      JPY_DENOMINATIONS.map((d) => [d.key, MAX_CASH_QUANTITY]),
    ) as ReturnType<typeof emptyYen>;
    expect(jpyTotal(yen)).toBe(MAX_CASH_QUANTITY * 18_666);
  });
});

describe("foreign currency totals", () => {
  it("formats a row total with the currency code", () => {
    expect(foreignItemTotalText(usd(0.25, 50))).toBe("USD 12.50");
  });

  it("does not accumulate float error", () => {
    // 0.1 + 0.2 = 0.30000000000000004 in floating point
    const [group] = foreignTotalsByCurrency([usd(0.1, 1), usd(0.2, 1)]);
    expect(group?.totalText).toBe("USD 0.30");
  });

  it("groups by currency in list order, keeping the row order inside a group", () => {
    const eur: ForeignItem = { currency: "EUR", denomination: 5, quantity: 2 };
    const groups = foreignTotalsByCurrency([eur, usd(1, 3), usd(0.5, 1)]);
    expect(groups.map((g) => g.currency)).toEqual(["USD", "EUR"]);
    expect(groups[0]?.totalText).toBe("USD 3.50");
    expect(groups[0]?.items).toEqual([usd(1, 3), usd(0.5, 1)]);
    expect(groups[1]?.totalText).toBe("EUR 10.00");
  });

  it("puts codes outside the list last, alphabetically", () => {
    const groups = foreignTotalsByCurrency([
      { currency: "ZZZ" as never, denomination: 1, quantity: 1 },
      { currency: "AAA" as never, denomination: 1, quantity: 1 },
      usd(1, 1),
    ]);
    expect(groups.map((g) => g.currency)).toEqual(["USD", "AAA", "ZZZ"]);
  });

  it("is empty without foreign rows", () => {
    expect(foreignTotalsByCurrency([])).toEqual([]);
  });

  it("stays exact beyond the safe integer range and groups thousands", () => {
    const text = foreignItemTotalText({
      currency: "KRW",
      denomination: 999_999_999.99,
      quantity: MAX_CASH_QUANTITY,
    });
    expect(text).toBe("KRW 99,999,999,999,000.00");
  });

  it("labels known currencies in Japanese and leaves unknown codes as they are", () => {
    expect(currencyLabel("USD")).toBe("米ドル");
    expect(currencyLabel("XYZ")).toBe("XYZ");
    expect(CASH_CURRENCIES).toHaveLength(12);
  });
});

describe("difference wording", () => {
  it("says 一致 when the totals match", () => {
    expect(describeCashDifference(10_000, 10_000)).toEqual({ amount: 0, tone: "match", label: "一致" });
  });

  it("says the physical cash is more when counted exceeds the ledger", () => {
    expect(describeCashDifference(11_500, 10_000)).toEqual({
      amount: 1500,
      tone: "over",
      label: `実物が ${formatCurrency(1500)} 多い`,
    });
  });

  it("says the physical cash is less when counted falls short, without a minus sign", () => {
    expect(describeCashDifference(9_000, 10_000)).toEqual({
      amount: -1000,
      tone: "short",
      label: `実物が ${formatCurrency(1000)} 少ない`,
    });
  });

  it("handles a negative ledger balance", () => {
    expect(describeCashDifference(0, -500).label).toBe(`実物が ${formatCurrency(500)} 多い`);
  });
});

describe("cashCountInputSchema", () => {
  it("accepts the minimum: all zero, no foreign rows, no note", () => {
    const parsed = cashCountInputSchema.safeParse(validInput());
    expect(parsed.success).toBe(true);
  });

  it("accepts the maximum quantity and rejects one above it", () => {
    expect(
      cashCountInputSchema.safeParse(
        validInput({ yen: { ...emptyYen(), yen_1: MAX_CASH_QUANTITY } }),
      ).success,
    ).toBe(true);
    expect(
      cashCountInputSchema.safeParse(
        validInput({ yen: { ...emptyYen(), yen_1: MAX_CASH_QUANTITY + 1 } }),
      ).success,
    ).toBe(false);
  });

  it.each([-1, 1.5, Number.NaN, "3"])("rejects the yen quantity %j", (value) => {
    expect(
      cashCountInputSchema.safeParse(validInput({ yen: { ...emptyYen(), yen_500: value } })).success,
    ).toBe(false);
  });

  it("rejects a missing denomination key", () => {
    const rest = Object.fromEntries(Object.entries(emptyYen()).filter(([key]) => key !== "yen_1"));
    expect(cashCountInputSchema.safeParse(validInput({ yen: rest })).success).toBe(false);
  });

  it.each(["", "2026-13-01", "2026-02-30", "12/14/2026", "2026-12-14T00:00:00Z"])(
    "rejects the date %j",
    (countedOn) => {
      expect(cashCountInputSchema.safeParse(validInput({ countedOn })).success).toBe(false);
    },
  );

  it("accepts a foreign row with a decimal denomination", () => {
    const parsed = cashCountInputSchema.safeParse(
      validInput({ foreignItems: [usd(0.25, 4)] }),
    );
    expect(parsed.success).toBe(true);
  });

  it.each([
    ["zero denomination", usd(0, 1)],
    ["negative denomination", usd(-1, 1)],
    ["three decimals", usd(0.125, 1)],
    ["denomination at the limit", usd(1_000_000_000, 1)],
    ["zero quantity", usd(1, 0)],
    ["fractional quantity", usd(1, 1.5)],
    ["quantity above the maximum", usd(1, MAX_CASH_QUANTITY + 1)],
    ["unknown currency", { currency: "XXX", denomination: 1, quantity: 1 }],
    ["lowercase currency", { currency: "usd", denomination: 1, quantity: 1 }],
    ["blank currency", { currency: "", denomination: 1, quantity: 1 }],
    ["NaN denomination", usd(Number.NaN, 1)],
  ])("rejects a foreign row with %s", (_label, row) => {
    expect(cashCountInputSchema.safeParse(validInput({ foreignItems: [row] })).success).toBe(false);
  });

  it("accepts the largest denomination below the limit", () => {
    expect(
      cashCountInputSchema.safeParse(
        validInput({ foreignItems: [usd(999_999_999.99, 1)] }),
      ).success,
    ).toBe(true);
  });

  it("allows 50 foreign rows and rejects 51", () => {
    const rows = (count: number) => Array.from({ length: count }, () => usd(1, 1));
    expect(
      cashCountInputSchema.safeParse(validInput({ foreignItems: rows(MAX_FOREIGN_ITEMS) })).success,
    ).toBe(true);
    expect(
      cashCountInputSchema.safeParse(validInput({ foreignItems: rows(MAX_FOREIGN_ITEMS + 1) })).success,
    ).toBe(false);
  });

  it("accepts every selectable currency", () => {
    for (const { code } of CASH_CURRENCIES) {
      expect(
        cashCountInputSchema.safeParse(
          validInput({ foreignItems: [{ currency: code, denomination: 1, quantity: 1 }] }),
        ).success,
      ).toBe(true);
    }
  });

  it("trims the note and turns a blank note into null", () => {
    expect(cashCountInputSchema.parse(validInput({ note: "  月末の確認  " })).note).toBe("月末の確認");
    expect(cashCountInputSchema.parse(validInput({ note: "   " })).note).toBeNull();
    expect(cashCountInputSchema.parse(validInput({ note: undefined })).note).toBeNull();
  });

  it("allows a 500-character note and rejects 501", () => {
    expect(cashCountInputSchema.safeParse(validInput({ note: "あ".repeat(500) })).success).toBe(true);
    expect(cashCountInputSchema.safeParse(validInput({ note: "あ".repeat(501) })).success).toBe(false);
  });
});

describe("parseForeignItems", () => {
  it("keeps valid rows and drops malformed ones", () => {
    expect(
      parseForeignItems([
        { currency: "USD", denomination: 0.25, quantity: 4 },
        { currency: "usd", denomination: 1, quantity: 1 },
        "nonsense",
        null,
      ]),
    ).toEqual([{ currency: "USD", denomination: 0.25, quantity: 4 }]);
  });

  it("returns an empty list for a non-array value", () => {
    expect(parseForeignItems(null)).toEqual([]);
    expect(parseForeignItems({ currency: "USD" })).toEqual([]);
  });
});
