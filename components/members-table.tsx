"use client";

import { useMemo } from "react";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { Badge } from "@/components/ui/badge";
import { EmptyState } from "@/components/feedback/empty-state";
import { SortableHeader } from "@/components/filters/sortable-header";
import { MemberFilterBar } from "@/components/members/member-filter-bar";
import { useMemberList } from "@/components/members/use-member-list";

export type MemberRow = {
  id: string;
  name: string;
  student_number: string | null;
  grade: number | null;
  roles: string;
};

const ROLE_SEPARATOR = "、";

function splitRoles(roles: string): string[] {
  return roles.split(ROLE_SEPARATOR).map((role) => role.trim());
}

function roleNamesOf(member: MemberRow): string[] {
  return splitRoles(member.roles);
}

export function MembersTable({ members }: { members: MemberRow[] }) {
  const {
    filters,
    rows,
    hasActiveFilter,
    sort,
    setFilters,
    clearFilters,
    toggleSort,
  } = useMemberList(members, roleNamesOf);

  const grades = useMemo(() => {
    const set = new Set(
      members.map((m) => m.grade).filter((g): g is number => g !== null),
    );
    return Array.from(set).sort((a, b) => a - b);
  }, [members]);

  const roleOptions = useMemo(() => {
    const set = new Set<string>();
    members.forEach((m) => splitRoles(m.roles).forEach((r) => set.add(r)));
    return Array.from(set).sort((a, b) => a.localeCompare(b, "ja"));
  }, [members]);

  return (
    <div className="space-y-4">
      <MemberFilterBar
        idPrefix="members-filter"
        filters={filters}
        onChange={setFilters}
        onClear={clearFilters}
        hasActiveFilter={hasActiveFilter}
        grades={grades}
        roleOptions={roleOptions}
        resultCount={{ shown: rows.length, total: members.length }}
      />

      {rows.length === 0 ? (
        <EmptyState
          message="該当する部員が見つかりません"
          className="flex h-24 items-center justify-center rounded-md border py-0"
        />
      ) : (
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>
                <SortableHeader
                  label="氏名"
                  sortKey="name"
                  current={sort}
                  onToggle={toggleSort}
                />
              </TableHead>
              <TableHead>
                <SortableHeader
                  label="学籍番号"
                  sortKey="student_number"
                  current={sort}
                  onToggle={toggleSort}
                />
              </TableHead>
              <TableHead>
                <SortableHeader
                  label="学年"
                  sortKey="grade"
                  current={sort}
                  onToggle={toggleSort}
                />
              </TableHead>
              <TableHead>役職</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {rows.map((member) => (
              <TableRow key={member.id}>
                <TableCell className="font-medium">{member.name}</TableCell>
                <TableCell className="tabular-nums">
                  {member.student_number}
                </TableCell>
                <TableCell>
                  {member.grade === 0 ? (
                    <span className="text-muted-foreground">-</span>
                  ) : (
                    member.grade
                  )}
                </TableCell>
                <TableCell>
                  <div className="flex flex-wrap gap-1">
                    {splitRoles(member.roles).map((role) => (
                      <Badge key={role} variant="outline" className="text-xs font-normal">
                        {role}
                      </Badge>
                    ))}
                  </div>
                </TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
      )}
    </div>
  );
}
