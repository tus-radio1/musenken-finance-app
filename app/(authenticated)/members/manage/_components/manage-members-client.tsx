"use client";

import { useState, useMemo } from "react";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { Button } from "@/components/ui/button";
import { Badge } from "@/components/ui/badge";
import { EmptyState } from "@/components/feedback/empty-state";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { DIALOG_WIDTH_CLASS } from "@/components/layout/page-shell";
import { toast } from "sonner";
import { Loader2, LogOut, Trash2, KeyRound } from "lucide-react";
import { SortableHeader } from "@/components/filters/sortable-header";
import { MemberFilterBar } from "@/components/members/member-filter-bar";
import { useMemberList } from "@/components/members/use-member-list";
import { AddMemberDialog } from "./add-member-dialog";
import { EditMemberDialog, type RoleOption } from "./edit-member-dialog";
import {
  PasswordRevealDialog,
  type RevealedPassword,
} from "./password-reveal-dialog";
import { formatTempPasswordExpiry } from "@/lib/password-policy";
import { retireMember, deleteMember, resetPasswordMember } from "../actions";

export type MemberManageRow = {
  id: string;
  name: string;
  student_number: string | null;
  grade: number;
  role_names: string[];
  role_ids: string[];
  /** パスワード未変更（初期・再発行のまま）のときだけ設定される */
  pending_password_change?: {
    expiresAt: string | null;
    expired: boolean;
  } | null;
};

type ManageMembersClientProps = {
  members: MemberManageRow[];
  allRoles: RoleOption[];
  isAdmin?: boolean;
  /** ログイン中のユーザー（自分自身の PWリセットは出さない） */
  currentUserId?: string;
  /** パスワード未変更の状態を取得できなかったとき true（バッジが出ない理由を示す） */
  passwordStatusUnavailable?: boolean;
};

function roleNamesOf(member: MemberManageRow): string[] {
  return member.role_names;
}

function PendingPasswordBadge({
  pending,
}: {
  pending: NonNullable<MemberManageRow["pending_password_change"]>;
}) {
  const expiry = formatTempPasswordExpiry(pending.expiresAt);
  const detail = pending.expired
    ? "期限切れ"
    : expiry
      ? `期限 ${expiry}`
      : "";
  return (
    <Badge
      variant={pending.expired ? "danger" : "warning"}
      title={
        pending.expired
          ? "一時パスワードの有効期限が切れています。ログインするにはパスワードの再発行が必要です"
          : "初期パスワード（または再発行されたパスワード）から変更されていません"
      }
    >
      パスワード未変更{detail ? `（${detail}）` : ""}
    </Badge>
  );
}

export function ManageMembersClient({
  members,
  allRoles,
  isAdmin = false,
  currentUserId,
  passwordStatusUnavailable = false,
}: ManageMembersClientProps) {
  const [retireTarget, setRetireTarget] = useState<MemberManageRow | null>(
    null,
  );
  const [deleteTarget, setDeleteTarget] = useState<MemberManageRow | null>(
    null,
  );
  const [resetTarget, setResetTarget] = useState<MemberManageRow | null>(null);
  const [retireLoading, setRetireLoading] = useState(false);
  const [deleteLoading, setDeleteLoading] = useState(false);
  const [resetLoading, setResetLoading] = useState(false);
  const [revealedPassword, setRevealedPassword] =
    useState<RevealedPassword | null>(null);

  const {
    filters,
    rows,
    hasActiveFilter,
    sort,
    setFilters,
    clearFilters,
    toggleSort,
  } = useMemberList(members, roleNamesOf);

  const handleRetire = async () => {
    if (!retireTarget) return;
    setRetireLoading(true);
    try {
      const res = await retireMember(retireTarget.id);
      if ("error" in res && res.error) {
        toast.error(res.error);
      } else {
        toast.success(`${retireTarget.name} さんを退部処理しました`);
        setRetireTarget(null);
      }
    } catch {
      toast.error("退部処理に失敗しました");
    } finally {
      setRetireLoading(false);
    }
  };

  const handleDelete = async () => {
    if (!deleteTarget) return;
    setDeleteLoading(true);
    try {
      const res = await deleteMember(deleteTarget.id);
      if ("error" in res && res.error) {
        toast.error(res.error);
      } else {
        toast.success(`${deleteTarget.name} さんのアカウントを削除しました`);
        setDeleteTarget(null);
      }
    } catch {
      toast.error("削除に失敗しました");
    } finally {
      setDeleteLoading(false);
    }
  };

  const isOBOG = (member: MemberManageRow) => member.grade === 0;

  const handleResetPassword = async () => {
    if (!resetTarget) return;
    setResetLoading(true);
    try {
      const res = await resetPasswordMember(resetTarget.id);
      if ("error" in res && res.error) {
        toast.error(res.error);
      } else if (res.success) {
        setRevealedPassword({
          title: "パスワードをリセットしました",
          description: `${resetTarget.name} さん（${resetTarget.student_number ?? ""}）の新しいパスワードです。これまでのログイン状態は無効になりました。`,
          password: res.newPassword,
          expiresAt: res.passwordExpiresAt,
        });
        setResetTarget(null);
      }
    } catch {
      toast.error("パスワードリセットに失敗しました");
    } finally {
      setResetLoading(false);
    }
  };

  const grades = useMemo(() => {
    const set = new Set(members.map((m) => m.grade));
    return Array.from(set).sort((a, b) => a - b);
  }, [members]);

  const roleOptions = useMemo(
    () => allRoles.map((role) => role.name),
    [allRoles],
  );

  return (
    <div className="space-y-4">
      <MemberFilterBar
        idPrefix="manage-filter"
        filters={filters}
        onChange={setFilters}
        onClear={clearFilters}
        hasActiveFilter={hasActiveFilter}
        grades={grades}
        roleOptions={roleOptions}
        resultCount={{ shown: rows.length, total: members.length }}
        actions={<AddMemberDialog />}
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
              <TableHead className="text-right">操作</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {rows.map((member) => (
              <TableRow
                key={member.id}
                className={isOBOG(member) ? "opacity-60" : ""}
              >
                <TableCell className="font-medium">
                  <div className="flex flex-wrap items-center gap-1.5">
                    <span>{member.name}</span>
                    {member.pending_password_change && (
                      <PendingPasswordBadge
                        pending={member.pending_password_change}
                      />
                    )}
                  </div>
                </TableCell>
                <TableCell className="tabular-nums">
                  {member.student_number}
                </TableCell>
                <TableCell>
                  {member.grade === 0 ? (
                    <span className="text-muted-foreground">-</span>
                  ) : (
                    `${member.grade}年`
                  )}
                </TableCell>
                <TableCell>
                  <div className="flex flex-wrap gap-1">
                    {member.role_names.length === 0 ? (
                      <span className="text-muted-foreground text-sm">-</span>
                    ) : (
                      member.role_names.map((name) => (
                        <span
                          key={name}
                          className="inline-block rounded bg-muted px-2 py-0.5 text-xs"
                        >
                          {name}
                        </span>
                      ))
                    )}
                  </div>
                </TableCell>
                <TableCell className="text-right">
                  <div className="flex justify-end gap-1">
                    <EditMemberDialog
                      member={{
                        id: member.id,
                        name: member.name,
                        student_number: member.student_number ?? "",
                        grade: member.grade,
                        role_ids: member.role_ids,
                      }}
                      allRoles={allRoles}
                    />
                    {isAdmin && member.id !== currentUserId && (
                      <Button
                        variant="ghost"
                        size="sm"
                        className="gap-1 text-primary hover:text-primary hover:bg-accent"
                        onClick={() => setResetTarget(member)}
                      >
                        <KeyRound className="h-3.5 w-3.5" aria-hidden="true" />
                        PWリセット
                      </Button>
                    )}
                    {!isOBOG(member) && (
                      <Button
                        variant="ghost"
                        size="sm"
                        className="gap-1 text-destructive hover:text-destructive hover:bg-destructive/10"
                        onClick={() => setRetireTarget(member)}
                      >
                        <LogOut className="h-3.5 w-3.5" aria-hidden="true" />
                        退部
                      </Button>
                    )}
                    <Button
                      variant="ghost"
                      size="sm"
                      className="gap-1 text-destructive hover:text-destructive hover:bg-destructive/10"
                      onClick={() => setDeleteTarget(member)}
                    >
                      <Trash2 className="h-3.5 w-3.5" aria-hidden="true" />
                      削除
                    </Button>
                  </div>
                </TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
      )}

      {passwordStatusUnavailable && (
        <p role="status" className="text-xs text-destructive">
          パスワードの変更状況を取得できませんでした。「パスワード未変更」の表示は正確ではありません。再読み込みしてください。
        </p>
      )}

      {/* 退部確認ダイアログ */}
      <Dialog
        open={!!retireTarget}
        onOpenChange={(open) => !open && setRetireTarget(null)}
      >
        <DialogContent className={DIALOG_WIDTH_CLASS.confirm}>
          <DialogHeader>
            <DialogTitle>退部処理の確認</DialogTitle>
            <DialogDescription>
              <strong>{retireTarget?.name}</strong>{" "}
              さんを退部処理します。学年は「-」に変更され、役職は「OB・OG」に変更されます。この操作は元に戻せません。
            </DialogDescription>
          </DialogHeader>
          <DialogFooter>
            <Button
              variant="outline"
              onClick={() => setRetireTarget(null)}
              disabled={retireLoading}
            >
              キャンセル
            </Button>
            <Button
              variant="destructive"
              onClick={handleRetire}
              disabled={retireLoading}
            >
              {retireLoading && (
                <Loader2 className="mr-2 h-4 w-4 animate-spin" aria-hidden="true" />
              )}
              退部処理を実行
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      {/* 削除確認ダイアログ */}
      <Dialog
        open={!!deleteTarget}
        onOpenChange={(open) => !open && setDeleteTarget(null)}
      >
        <DialogContent className={DIALOG_WIDTH_CLASS.confirm}>
          <DialogHeader>
            <DialogTitle>アカウント削除の確認</DialogTitle>
            <DialogDescription>
              <strong>{deleteTarget?.name}</strong>（
              {deleteTarget?.student_number}
              ）のアカウントを停止し、部員一覧から非表示にします。取引・変更履歴と氏名は保持されます。
            </DialogDescription>
          </DialogHeader>
          <DialogFooter>
            <Button
              variant="outline"
              onClick={() => setDeleteTarget(null)}
              disabled={deleteLoading}
            >
              キャンセル
            </Button>
            <Button
              variant="destructive"
              onClick={handleDelete}
              disabled={deleteLoading}
            >
              {deleteLoading && (
                <Loader2 className="mr-2 h-4 w-4 animate-spin" aria-hidden="true" />
              )}
              削除してログインを停止
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      {/* 新しいパスワードの表示（閉じるまで表示し続ける） */}
      <PasswordRevealDialog
        revealed={revealedPassword}
        onClose={() => setRevealedPassword(null)}
      />

      {/* パスワードリセット確認ダイアログ */}
      <Dialog
        open={!!resetTarget}
        onOpenChange={(open) => !open && setResetTarget(null)}
      >
        <DialogContent className={DIALOG_WIDTH_CLASS.confirm}>
          <DialogHeader>
            <DialogTitle>パスワードリセットの確認</DialogTitle>
            <DialogDescription>
              <strong>{resetTarget?.name}</strong>（
              {resetTarget?.student_number}
              ）のパスワードをリセットします。新しいパスワードが自動生成されます。
            </DialogDescription>
          </DialogHeader>
          <DialogFooter>
            <Button
              variant="outline"
              onClick={() => setResetTarget(null)}
              disabled={resetLoading}
            >
              キャンセル
            </Button>
            <Button
              variant="default"
              onClick={handleResetPassword}
              disabled={resetLoading}
            >
              {resetLoading && (
                <Loader2 className="mr-2 h-4 w-4 animate-spin" aria-hidden="true" />
              )}
              リセットする
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </div>
  );
}
