import { describe, expect, it } from "vitest";
import { buildMemberOptions } from "@/lib/member-options";

const ACCOUNTING_ID = "acct-1";

describe("buildMemberOptions", () => {
  it("moves the accounting user to the front when it is in the middle of the list", () => {
    const members = [
      { id: "u1", name: "山田" },
      { id: ACCOUNTING_ID, name: "会計" },
      { id: "u2", name: "佐藤" },
    ];

    const options = buildMemberOptions(members, ACCOUNTING_ID);

    expect(options).toEqual([
      { value: ACCOUNTING_ID, label: "会計" },
      { value: "u1", label: "山田" },
      { value: "u2", label: "佐藤" },
    ]);
  });

  it("adds the accounting user first when it is missing from the list", () => {
    const options = buildMemberOptions([{ id: "u1", name: "山田" }], ACCOUNTING_ID);

    expect(options).toEqual([
      { value: ACCOUNTING_ID, label: "会計" },
      { value: "u1", label: "山田" },
    ]);
  });

  it("never lists the accounting user twice", () => {
    const members = [
      { id: ACCOUNTING_ID, name: "会計" },
      { id: ACCOUNTING_ID, name: "会計(重複)" },
    ];

    const options = buildMemberOptions(members, ACCOUNTING_ID);

    expect(options.filter((o) => o.value === ACCOUNTING_ID)).toHaveLength(1);
    expect(options).toHaveLength(1);
  });

  it("labels the accounting user as 会計 even when its profile has another name", () => {
    const options = buildMemberOptions([{ id: ACCOUNTING_ID, name: "system" }], ACCOUNTING_ID);

    expect(options[0]).toEqual({ value: ACCOUNTING_ID, label: "会計" });
  });

  it("returns only the accounting user for an empty list", () => {
    expect(buildMemberOptions([], ACCOUNTING_ID)).toEqual([
      { value: ACCOUNTING_ID, label: "会計" },
    ]);
  });

  it("keeps the order of the other members and does not mutate the input", () => {
    const members = [
      { id: "u3", name: "C" },
      { id: "u1", name: "A" },
      { id: "u2", name: "B" },
    ];
    const snapshot = structuredClone(members);

    const options = buildMemberOptions(members, ACCOUNTING_ID);

    expect(options.slice(1).map((o) => o.value)).toEqual(["u3", "u1", "u2"]);
    expect(members).toEqual(snapshot);
  });
});
