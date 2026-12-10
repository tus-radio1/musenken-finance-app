import { describe, expect, it } from "vitest";
import { parseFilterParams } from "@/lib/filter-params";
import {
  filterMembers,
  hasActiveMemberFilter,
  memberFilterParamsSchema,
  memberGradeLabel,
  memberSortState,
  nextMemberSortPatch,
  sortMembers,
  type MemberFilterParams,
} from "@/lib/member-filters";

type Row = {
  name: string;
  student_number: string | null;
  grade: number | null;
  roles: string[];
};

const MEMBERS: Row[] = [
  { name: "山田太郎", student_number: "1A001", grade: 2, roles: ["部長"] },
  { name: "佐藤花子", student_number: "1A002", grade: 3, roles: ["会計", "部員"] },
  { name: "鈴木一郎", student_number: null, grade: 0, roles: ["部員"] },
  { name: "高橋次郎", student_number: "2B010", grade: null, roles: [] },
];
const rolesOf = (row: Row) => row.roles;

function parse(query: string): MemberFilterParams {
  return parseFilterParams(memberFilterParamsSchema, new URLSearchParams(query));
}

describe("memberFilterParamsSchema", () => {
  it("defaults to no filter", () => {
    const filters = parse("");
    expect(filters).toEqual({
      q: "",
      number: "",
      grade: "all",
      roles: [],
      active: false,
      sort: undefined,
      dir: "asc",
    });
    expect(hasActiveMemberFilter(filters)).toBe(false);
  });

  it("reads every dimension from the URL", () => {
    const filters = parse("q=山&number=1A&grade=2&roles=部長,会計&active=1&sort=grade&dir=desc");
    expect(filters).toMatchObject({
      q: "山",
      number: "1A",
      grade: "2",
      roles: ["部長", "会計"],
      active: true,
      sort: "grade",
      dir: "desc",
    });
    expect(hasActiveMemberFilter(filters)).toBe(true);
  });

  it("ignores invalid grade, sort and direction", () => {
    const filters = parse("grade=abc&sort=password&dir=sideways");
    expect(filters.grade).toBe("all");
    expect(filters.sort).toBeUndefined();
    expect(filters.dir).toBe("asc");
  });
});

describe("filterMembers", () => {
  it("returns everything when no filter is set", () => {
    expect(filterMembers(MEMBERS, parse(""), rolesOf)).toHaveLength(4);
  });

  it("filters by name substring", () => {
    const rows = filterMembers(MEMBERS, parse("q=田"), rolesOf);
    expect(rows.map((row) => row.name)).toEqual(["山田太郎"]);
  });

  it("filters by student number and treats a missing number as empty", () => {
    expect(
      filterMembers(MEMBERS, parse("number=1A"), rolesOf).map((row) => row.name),
    ).toEqual(["山田太郎", "佐藤花子"]);
  });

  it("filters by grade", () => {
    expect(
      filterMembers(MEMBERS, parse("grade=3"), rolesOf).map((row) => row.name),
    ).toEqual(["佐藤花子"]);
    expect(filterMembers(MEMBERS, parse("grade=0"), rolesOf)).toHaveLength(1);
  });

  it("matches any of the selected roles", () => {
    expect(
      filterMembers(MEMBERS, parse("roles=部長,会計"), rolesOf).map((row) => row.name),
    ).toEqual(["山田太郎", "佐藤花子"]);
  });

  it("excludes grade 0 when active only is on", () => {
    const names = filterMembers(MEMBERS, parse("active=1"), rolesOf).map((row) => row.name);
    expect(names).not.toContain("鈴木一郎");
    expect(names).toHaveLength(3);
  });

  it("combines every condition", () => {
    expect(filterMembers(MEMBERS, parse("q=花&roles=会計&grade=3&active=1"), rolesOf)).toHaveLength(1);
    expect(filterMembers(MEMBERS, parse("q=花&grade=2"), rolesOf)).toHaveLength(0);
  });
});

describe("sortMembers", () => {
  it("keeps the order when there is no sort", () => {
    expect(sortMembers(MEMBERS, null).map((row) => row.name)).toEqual(
      MEMBERS.map((row) => row.name),
    );
  });

  it("sorts by grade, treating a missing grade as 0", () => {
    const asc = sortMembers(MEMBERS, memberSortState(parse("sort=grade")));
    expect(asc.map((row) => row.grade)).toEqual([0, null, 2, 3]);
    const desc = sortMembers(MEMBERS, memberSortState(parse("sort=grade&dir=desc")));
    expect(desc[0].grade).toBe(3);
  });

  it("sorts text with Japanese collation and does not mutate the input", () => {
    const snapshot = MEMBERS.map((row) => row.name);
    const sorted = sortMembers(MEMBERS, { key: "student_number", direction: "asc" });
    expect(sorted[0].student_number).toBeNull();
    expect(MEMBERS.map((row) => row.name)).toEqual(snapshot);
  });
});

describe("nextMemberSortPatch", () => {
  it("walks asc, desc, then clears the sort", () => {
    expect(nextMemberSortPatch(parse(""), "name")).toEqual({ sort: "name", dir: "asc" });
    expect(nextMemberSortPatch(parse("sort=name"), "name")).toEqual({ sort: "name", dir: "desc" });
    expect(nextMemberSortPatch(parse("sort=name&dir=desc"), "name")).toEqual({
      sort: undefined,
      dir: "asc",
    });
  });
});

describe("memberGradeLabel", () => {
  it("labels grade 0 as OB・OG", () => {
    expect(memberGradeLabel(0)).toBe("OB・OG");
    expect(memberGradeLabel(3)).toBe("3年");
  });
});
