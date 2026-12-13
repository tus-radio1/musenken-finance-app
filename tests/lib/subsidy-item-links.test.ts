import { describe, expect, it } from "vitest";
import {
  APPLICANT_ITEM_GROUP_LOCKED_MESSAGE,
  ITEM_DELETE_BLOCKED_BY_LINKS_MESSAGE,
  isItemLinksForeignKeyViolation,
} from "@/lib/subsidy-item-links";

describe("subsidy item link messages (issue #215)", () => {
  it("states what the applicant can do about a linked item", () => {
    expect(APPLICANT_ITEM_GROUP_LOCKED_MESSAGE).toBe("購入が紐付いている申請の会計グループは変更できません");
    expect(ITEM_DELETE_BLOCKED_BY_LINKS_MESSAGE).toBe("経費申請が紐付いているため削除できません。経費申請の内訳から外すか、経費申請を取り下げてください");
  });

  it("recognises the FK violation of the links table only", () => {
    const fk = { code: "23503", message: 'update or delete on table "subsidy_items" violates foreign key constraint "subsidy_item_links_subsidy_item_id_fkey" on table "subsidy_item_links"' };
    expect(isItemLinksForeignKeyViolation(fk)).toBe(true);
    expect(isItemLinksForeignKeyViolation({ ...fk, message: 'violates foreign key constraint "transactions_x_fkey"' })).toBe(false);
    expect(isItemLinksForeignKeyViolation({ ...fk, code: "42501" })).toBe(false);
    expect(isItemLinksForeignKeyViolation(null)).toBe(false);
    expect(isItemLinksForeignKeyViolation("subsidy_item_links")).toBe(false);
  });
});
