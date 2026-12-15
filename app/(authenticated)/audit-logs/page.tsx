import Link from "next/link";
import { redirect } from "next/navigation";
import { getCurrentRoles, getCurrentUser } from "@/lib/auth/context";
import { canViewAuditLogs } from "@/lib/roles/permissions";
import {
  AUDIT_ACTION_LABELS, AUDIT_APPROVAL_FIELD_LABELS, AUDIT_BREAK_GLASS_MARKER, AUDIT_FLAG_LABELS,
  AUDIT_PAGE_SIZE, AUDIT_TABLE_LABELS,
  auditActorDisplay, auditApprovalChanges, auditChangedFields, auditDateBounds, auditLogParamsSchema,
  auditFieldLabel, auditFieldValueText, auditPageHref, auditRecordSummary, auditValueText, formatAuditTimestamp,
  isBreakGlassAuditLog, isLegacyIntentAuditLog,
} from "@/lib/audit-log-display";
import { getStatusDisplay } from "@/lib/status-display";
import type { Json } from "@/lib/database.types";
import { PageShell } from "@/components/layout/page-shell";
import { PageHeader } from "@/components/layout/page-header";
import { buildMemberOptions } from "@/lib/member-options";
import { getAccountingUserId } from "@/lib/system-config";
import { AccessDenied } from "@/components/feedback/access-denied";
import { EmptyState } from "@/components/feedback/empty-state";
import { ErrorState } from "@/components/feedback/error-state";
import { Button } from "@/components/ui/button";
import { Badge } from "@/components/ui/badge";
import { FilterForm } from "@/components/filters/filter-bar";
import { ComboboxFilter } from "@/components/filters/combobox-filter";
import { DateFilter } from "@/components/filters/date-filter";
import { NativeSelectFilter } from "@/components/filters/native-select-filter";
import { reportError } from "@/lib/report-error";

/** Display text of one approval-field value in the break-glass summary. */
function approvalValueText(key: string, value: Json | undefined, actors: Map<string, string>): string {
  if (value === null) return "（なし）";
  if (key === "approval_status" && typeof value === "string") return getStatusDisplay("transaction", value).label;
  if ((key === "created_by" || key === "approved_by") && typeof value === "string") {
    return actors.get(value) ?? auditValueText(value);
  }
  return auditValueText(value);
}

type Props = { searchParams: Promise<Record<string, string | string[] | undefined>> };

export default async function AuditLogsPage({ searchParams }: Props) {
  const auth = await getCurrentUser();
  if (!auth) redirect("/login");
  const access = await getCurrentRoles();
  if (!canViewAuditLogs(access)) {
    return <PageShell><AccessDenied description="変更履歴は管理者と会計のみ閲覧できます。" /></PageShell>;
  }

  const parsed = auditLogParamsSchema.safeParse(await searchParams);
  if (!parsed.success) {
    return <PageShell>
      <PageHeader title="変更履歴" />
      <ErrorState title="検索条件が不正です" description="日付の範囲やページ番号を確認してください。" />
      <Button asChild variant="outline"><Link href="/audit-logs">検索条件をリセット</Link></Button>
    </PageShell>;
  }
  const params = parsed.data;
  const bounds = auditDateBounds(params);
  let query = auth.supabase.from("audit_logs")
    .select(
      "id, table_name, record_id, action, old_data, new_data, changed_by, changed_at, source, actor_kind, actor_label",
      { count: "exact" },
    );
  if (params.table) query = query.eq("table_name", params.table);
  if (params.action) query = query.eq("action", params.action);
  if (params.actor) query = query.eq("changed_by", params.actor);
  if (params.flag === "break_glass") query = query.eq("new_data->>break_glass", AUDIT_BREAK_GLASS_MARKER);
  if (bounds.from) query = query.gte("changed_at", bounds.from);
  if (bounds.until) query = query.lt("changed_at", bounds.until);
  const offset = (params.page - 1) * AUDIT_PAGE_SIZE;
  // The user's client applies RLS. Profiles deliberately include soft-deleted actors.
  const [logs, profiles] = await Promise.all([
    query.order("changed_at", { ascending: false }).order("id", { ascending: false })
      .range(offset, offset + AUDIT_PAGE_SIZE - 1),
    auth.supabase.from("profiles").select("id, name, deleted_at").order("name"),
  ]);
  if (logs.error || profiles.error) {
    reportError(logs.error ?? profiles.error, "audit-logs Read failed");
    return <PageShell><PageHeader title="変更履歴" />
      <ErrorState description="変更履歴を取得できませんでした。時間をおいて再度お試しください。" />
    </PageShell>;
  }
  const actors = new Map((profiles.data ?? []).map((profile) => [profile.id, profile.name]));
  // 台帳と同じく DB の system_config を優先した会計ユーザー ID を使う
  const accountingUserId = await getAccountingUserId();
  // 変更者の候補: 会計、部員の順 (削除済みの部員も履歴には現れる)。「すべて」は ComboboxFilter が先頭に足す
  const actorOptions = buildMemberOptions(
    (profiles.data ?? []).map((profile) => ({
      id: profile.id,
      name: `${profile.name || "不明"}${profile.deleted_at ? "（削除済み）" : ""}`,
    })),
    accountingUserId,
  );
  const tableOptions = Object.entries(AUDIT_TABLE_LABELS).map(([value, label]) => ({ value, label }));
  const actionOptions = Object.entries(AUDIT_ACTION_LABELS).map(([value, label]) => ({ value, label }));
  const total = logs.count ?? 0;
  const totalPages = Math.max(1, Math.ceil(total / AUDIT_PAGE_SIZE));

  return <PageShell>
    <PageHeader title="変更履歴" description="登録・更新・削除の履歴を確認できます。日時は日本時間（JST）です。パスワードリセット要求は実行前に記録され、成功を保証するものではありません。管理者が自分の取引の承認内容を変えた履歴は「確認対象」で絞り込めます。" />
    {/* リセットなどの遷移で URL の条件に合わせて入力欄を作り直すため、条件を key にする */}
    <FilterForm action="/audit-logs" key={JSON.stringify([params.table, params.action, params.flag, params.actor, params.from, params.to])}>
      <NativeSelectFilter id="audit-table" name="table" label="対象" defaultValue={params.table ?? ""} options={tableOptions} />
      <NativeSelectFilter id="audit-action" name="action" label="操作" defaultValue={params.action ?? ""} options={actionOptions} />
      <NativeSelectFilter id="audit-flag" name="flag" label="確認対象" defaultValue={params.flag ?? ""}
        options={[{ value: "break_glass", label: AUDIT_FLAG_LABELS.break_glass }]} />
      <ComboboxFilter id="audit-actor" name="actor" label="変更者" options={actorOptions} defaultValue={params.actor ?? ""} />
      <DateFilter id="audit-from" name="from" label="開始日" defaultValue={params.from} />
      <DateFilter id="audit-to" name="to" label="終了日" defaultValue={params.to} />
      <div className="ml-auto flex items-center gap-2">
        <Button type="submit">絞り込む</Button>
        <Button variant="outline" asChild><Link href="/audit-logs">リセット</Link></Button>
      </div>
    </FilterForm>

    <p className="text-sm text-muted-foreground">全 {total} 件・{params.page} / {totalPages} ページ（1ページ {AUDIT_PAGE_SIZE} 件）</p>
    {logs.data.length === 0 ? <EmptyState message="条件に一致する変更履歴がありません" /> : (
      <ol className="space-y-3" aria-label="変更履歴一覧">
        {logs.data.map((log) => {
          const changes = auditChangedFields(log.old_data, log.new_data);
          const breakGlass = isBreakGlassAuditLog(log.new_data);
          const approvalChanges = breakGlass ? auditApprovalChanges(log.old_data, log.new_data) : [];
          return <li key={log.id}
            className={`rounded-lg border p-4 ${breakGlass ? "border-warning-foreground/40 bg-warning/30" : "bg-card"}`}
            data-audit-id={log.id} data-break-glass={breakGlass ? "true" : undefined}>
            <div className="flex flex-wrap items-center gap-2 text-sm">
              <time dateTime={log.changed_at}>{formatAuditTimestamp(log.changed_at)}</time>
              <span>
                {auditActorDisplay(log.actor_kind, log.actor_label, log.changed_by ? actors.get(log.changed_by) : undefined)}
              </span>
              <Badge variant="secondary">{AUDIT_TABLE_LABELS[log.table_name as keyof typeof AUDIT_TABLE_LABELS] ?? log.table_name}</Badge>
              <Badge variant="outline">{AUDIT_ACTION_LABELS[log.action as keyof typeof AUDIT_ACTION_LABELS] ?? log.action}</Badge>
              {log.source === "legacy" && <Badge variant="outline" className="text-xs">legacy</Badge>}
              {breakGlass && <Badge variant="warning">要確認：管理者の自己修正</Badge>}
              {breakGlass && isLegacyIntentAuditLog(log.new_data) && <Badge variant="outline" className="text-xs">実行前の記録</Badge>}
            </div>
            <p className="mt-2 break-words text-sm">{auditRecordSummary(log.table_name, log.old_data, log.new_data, log.record_id)}</p>
            {breakGlass && <div className="mt-2">
              <p className="text-sm font-medium">管理者が自分の取引の承認内容または申請者を変更しました。内容に問題がないか、他の管理者・会計が確認してください。</p>
              {approvalChanges.length > 0 && <ul className="mt-1 space-y-1 text-sm" aria-label="承認内容の変更">
                {approvalChanges.map((change) => <li key={change.key} className="break-words">
                  {`${AUDIT_APPROVAL_FIELD_LABELS[change.key]}: ${approvalValueText(change.key, change.before, actors)} → ${approvalValueText(change.key, change.after, actors)}`}
                </li>)}
              </ul>}
            </div>}
            <details className="mt-3 text-sm">
              <summary className="cursor-pointer text-muted-foreground">変更内容（{changes.length} 項目）</summary>
              <p className="mt-2 break-all text-xs text-muted-foreground">レコードID: {log.record_id}</p>
              {changes.length === 0 ? <p className="mt-2">変更された項目はありません</p> : (
                <dl className="mt-2 space-y-2">
                  {changes.map((change) => <div key={change.key} className="rounded bg-muted p-2">
                    <dt className="font-medium break-all">{auditFieldLabel(log.table_name, change.key)}</dt>
                    <dd className="mt-1 whitespace-pre-wrap break-all">
                      <span>{auditFieldValueText(log.table_name, change.key, change.before)}</span>{" → "}<span>{auditFieldValueText(log.table_name, change.key, change.after)}</span>
                    </dd>
                  </div>)}
                </dl>
              )}
            </details>
          </li>;
        })}
      </ol>
    )}
    <nav aria-label="変更履歴のページ切替" className="flex items-center gap-3">
      {params.page > 1 && <Button variant="outline" asChild><Link href={auditPageHref(params, params.page - 1)}>前へ</Link></Button>}
      {params.page < totalPages && <Button variant="outline" asChild><Link href={auditPageHref(params, params.page + 1)}>次へ</Link></Button>}
    </nav>
  </PageShell>;
}
