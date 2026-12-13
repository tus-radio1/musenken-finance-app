"use server";

import { revalidatePath } from "next/cache";
import { createAdminClient } from "@/utils/supabase/server";

import {
  createUserSchema,
  deriveEmail,
  deriveInitialPassword,
  generateSecurePassword,
  planLoginEmailSync,
} from "@/lib/account";
import { resolveAuthContext, resolveAuthWithRoles } from "@/lib/auth/context";
import { verifyAdmin, verifyManageMembersPermission } from "@/lib/auth/permissions";
import { isDelegableRole, planRoleSync } from "@/lib/roles/assignment";
import { ROLE_NAMES_JA } from "@/lib/roles/constants";
import { toRoleAssignment } from "@/lib/roles/parse";
import { isAdmin } from "@/lib/roles/permissions";
import type { RoleAssignment } from "@/lib/roles/types";
import { passwordResetRateLimiter } from "@/lib/rate-limit";
import {
  INITIAL_PASSWORD_VALID_DAYS,
  REISSUED_PASSWORD_VALID_DAYS,
  buildTempPasswordFlags,
} from "@/lib/password-policy";
import { getClientIp } from "@/lib/client-ip";
import {
  addMemberSchema,
  updateMemberSchema,
  memberIdSchema,
  validateInput,
} from "@/lib/validations";
import { captureError, reportError } from "@/lib/report-error";

// GoTrue (Supabase Auth) may reject supplementary Unicode characters (U+10000+)
// in user_metadata. Preserve the original name only in the profiles table.
function sanitizeForGoTrue(name: string): string {
  return [...name]
    .map((ch) => {
      const cp = ch.codePointAt(0)!;
      return cp > 0xffff ? `[U+${cp.toString(16).toUpperCase()}]` : ch;
    })
    .join("");
}

type AdminClient = ReturnType<typeof createAdminClient>;

const PROTECTED_ROLE_ERROR = "このロールの変更には管理者権限が必要です";
const PROTECTED_TARGET_ERROR = "この部員の操作には管理者権限が必要です";
const ROLE_LOOKUP_ERROR = "操作に失敗しました。しばらくしてから再試行してください。";
const MEMBER_NOT_FOUND_ERROR = "対象の部員が見つからないか、更新できませんでした";
const PROFILE_CREATE_ERROR = "プロフィール作成に失敗しました";
const ROLE_ASSIGNMENT_ERROR = "ロールの付与に失敗しました";
const ROLE_UPDATE_ERROR = "ロールの更新に失敗しました";
const STUDENT_NUMBER_TAKEN_ERROR = "この学籍番号はすでに登録されています";
const LOGIN_EMAIL_UPDATE_ERROR =
  "ログイン情報の更新に失敗したため、部員情報は変更していません。学籍番号が他のアカウントで使われていないか確認し、時間をおいて再試行してください";
const LOGIN_EMAIL_REVERT_ERROR =
  "部員情報は変更されていませんが、ログイン情報を元に戻せませんでした。編集画面を開き直し、そのまま保存して同期してください";

async function rollbackCreatedUser(admin: AdminClient, userId: string): Promise<void> {
  try {
    const { error } = await admin.auth.admin.deleteUser(userId);
    if (error) {
      console.error("[addMember] rollback failed", { userId, error });
      captureError(error, "addMember rollback failed");
    }
  } catch (error: unknown) {
    console.error("[addMember] rollback failed", { userId, error });
    captureError(error, "addMember rollback failed");
  }
}

// Role ids currently assigned to the user, read with the service-role client so
// the result does not depend on the caller's RLS visibility.
async function fetchAssignedRoleIds(
  admin: AdminClient,
  userId: string,
): Promise<string[] | null> {
  const { data, error } = await admin
    .from("user_roles")
    .select("role_id")
    .eq("user_id", userId);
  if (error) {
    reportError(error, "members Role assignment fetch error");
    return null;
  }
  return (data ?? []).map((row) => row.role_id);
}

async function fetchRolesById(
  admin: AdminClient,
  roleIds: readonly string[],
): Promise<Record<string, RoleAssignment> | null> {
  if (roleIds.length === 0) return {};
  const { data, error } = await admin
    .from("roles")
    .select("id, name, type, accounting_group_id")
    .in("id", [...roleIds]);
  if (error) {
    reportError(error, "members Role fetch error");
    return null;
  }
  return Object.fromEntries(
    (data ?? []).map((role) => [role.id, toRoleAssignment(role)]),
  );
}

// The user's role ids (one snapshot) and whether a non-admin manager may
// retire/delete the user: only when every role is delegable. Callers must act
// on this same snapshot, never on a later read. Fail closed: null when roles
// cannot be read.
async function inspectTargetRoles(
  admin: AdminClient,
  userId: string,
): Promise<{ roleIds: string[]; manageableByNonAdmin: boolean } | null> {
  const roleIds = await fetchAssignedRoleIds(admin, userId);
  if (roleIds === null) return null;
  const rolesById = await fetchRolesById(admin, roleIds);
  if (rolesById === null) return null;
  return {
    roleIds,
    manageableByNonAdmin: roleIds.every((id) => isDelegableRole(rolesById[id])),
  };
}

type CheckResult = { ok: true } | { ok: false; error: string };

// Read-only pre-checks for updateMember, run before any write: the target
// profile is live and no other profile (soft-deleted rows included) already
// holds the new student number. GoTrue answers a duplicate email on admin
// update with an opaque 500, so collisions must be caught here.
async function checkUpdateTarget(
  admin: AdminClient,
  userId: string,
  studentNumber: string,
): Promise<CheckResult> {
  const { data: target, error: targetError } = await admin
    .from("profiles")
    .select("id, deleted_at")
    .eq("id", userId)
    .maybeSingle();
  if (targetError) {
    reportError(targetError, "updateMember Target profile lookup error");
    return { ok: false, error: ROLE_LOOKUP_ERROR };
  }
  if (!target || target.deleted_at !== null) {
    return { ok: false, error: MEMBER_NOT_FOUND_ERROR };
  }

  const { data: holders, error: holderError } = await admin
    .from("profiles")
    .select("id")
    .eq("student_number", studentNumber)
    .neq("id", userId)
    .limit(1);
  if (holderError) {
    reportError(holderError, "updateMember Student number lookup error");
    return { ok: false, error: ROLE_LOOKUP_ERROR };
  }
  if ((holders ?? []).length > 0) {
    return { ok: false, error: STUDENT_NUMBER_TAKEN_ERROR };
  }
  return { ok: true };
}

// Current Auth login email of the user (null when the user has none).
async function fetchAuthEmail(
  admin: AdminClient,
  userId: string,
): Promise<{ ok: true; email: string | null } | { ok: false }> {
  try {
    const { data, error } = await admin.auth.admin.getUserById(userId);
    if (error || !data?.user) {
      reportError(error, "updateMember Auth user lookup error", { userId });
      return { ok: false };
    }
    return { ok: true, email: data.user.email ?? null };
  } catch (error: unknown) {
    reportError(error, "updateMember Auth user lookup error", { userId });
    return { ok: false };
  }
}

// Writes the Auth login email. `email_confirm: true` applies the change at once
// without a mail and keeps the identity marked as verified. Returns the error
// (a thrown value included) or null on success.
async function setLoginEmail(
  admin: AdminClient,
  userId: string,
  email: string,
): Promise<{ error: unknown } | null> {
  try {
    const { error } = await admin.auth.admin.updateUserById(userId, {
      email,
      email_confirm: true,
    });
    return error ? { error } : null;
  } catch (error: unknown) {
    return { error };
  }
}

function mapUpdateMemberRpcError(error: { code?: string } | null): string {
  if (error?.code === "P0002") return MEMBER_NOT_FOUND_ERROR;
  if (error?.code === "42501") return PROTECTED_ROLE_ERROR;
  if (error?.code === "23505") return STUDENT_NUMBER_TAKEN_ERROR;
  return ROLE_UPDATE_ERROR;
}

// --- 部員追加 ---
export async function addMember(raw: {
  name: string;
  student_number: string;
  grade: number;
}) {
  const memberValidation = validateInput(addMemberSchema, raw);
  if (!memberValidation.success) {
    return { error: "入力データが不正です" } as const;
  }

  const authResult = await resolveAuthContext();
  if (!authResult.ok) return { error: authResult.error } as const;

  const auth = authResult.context;
  const perm = await verifyManageMembersPermission(auth);
  if (!perm.ok) return { error: perm.error } as const;

  const parsed = createUserSchema.safeParse({ ...raw, useCampusEmail: true });
  if (!parsed.success) {
    return { error: "入力データが不正です" } as const;
  }
  const input = parsed.data;
  const admin = createAdminClient();

  const email = deriveEmail(input.student_number, true);
  const password = deriveInitialPassword(input.student_number);
  // 初期パスワードは学籍番号から計算できるため、初回ログイン時の変更を強制し期限を設ける
  const passwordFlags = buildTempPasswordFlags(
    new Date(),
    INITIAL_PASSWORD_VALID_DAYS,
  );

  // 1) Auth user creation - requires admin client for auth.admin.*
  const { data: created, error: createErr } = await admin.auth.admin.createUser(
    {
      email,
      password,
      email_confirm: true,
      app_metadata: {
        ...passwordFlags,
        audit_member_provisioning: {
          actor_id: auth.userId,
          name: input.name,
          student_number: input.student_number,
          grade: input.grade,
        },
      },
      user_metadata: {
        name: sanitizeForGoTrue(input.name),
        student_number: input.student_number,
        grade: input.grade,
      },
    },
  );
  if (createErr || !created.user) {
    console.error(createErr);
    // Duplicate email = the derived email ({student_number}@...) is already
    // registered. Surface a specific message so the operator can correct the
    // student number instead of seeing a generic failure.
    if (createErr?.code === "email_exists") {
      return { error: STUDENT_NUMBER_TAKEN_ERROR } as const;
    }
    captureError(createErr ?? new Error("createUser returned no user"), "addMember createUser");
    return { error: "ユーザー作成に失敗しました" } as const;
  }

  const userId = created.user.id;

  // 2) The operator JWT performs profile creation and provisional assignment atomically.
  const { data: initializedUserId, error: initializeError } = await auth.supabase.rpc(
    "initialize_member",
    {
      p_user_id: userId,
      p_name: input.name,
      p_student_number: input.student_number,
      p_grade: input.grade,
    },
  );
  if (initializeError || initializedUserId !== userId) {
    console.error("[addMember] Member initialization error:", initializeError);
    // P0002 (provisional role missing) is mapped to a user-facing message below.
    if (initializeError?.code !== "P0002") {
      captureError(
        initializeError ?? new Error("initialize_member returned an unexpected user id"),
        "addMember Member initialization error",
      );
    }
    await rollbackCreatedUser(admin, userId);
    return {
      error: initializeError?.code === "P0002"
        ? ROLE_ASSIGNMENT_ERROR
        : PROFILE_CREATE_ERROR,
    } as const;
  }

  revalidatePath("/members/manage");
  revalidatePath("/members");
  return {
    success: true,
    userId,
    initialPassword: password,
    passwordExpiresAt: passwordFlags.temp_password_expires_at,
  } as const;
}

// --- 部員情報更新 ---
export async function updateMember(
  userId: string,
  data: {
    name: string;
    student_number: string;
    grade: number;
    role_ids: string[];
  },
) {
  const memberValidation = validateInput(updateMemberSchema, { userId, data });
  if (!memberValidation.success) {
    return { error: "入力データが不正です" } as const;
  }
  const input = memberValidation.data.data;

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error } as const;

  const auth = authResult.context;
  const access = authResult.access;
  const perm = await verifyManageMembersPermission(auth, access);
  if (!perm.ok) return { error: perm.error } as const;

  const admin = createAdminClient();

  // 0) Preserve the existing operator-facing role validation. The RPC repeats
  //    this check under database locks before changing any rows.
  //    非管理者は権限に影響するロール（管理者・会計・部長・副部長・グループロール等）を
  //    付与・解除できない（lib/roles/assignment.ts 参照）。
  const currentRoleIds = await fetchAssignedRoleIds(admin, userId);
  if (currentRoleIds === null) {
    return { error: "ロールの更新に失敗しました" } as const;
  }
  const roleById = await fetchRolesById(admin, [
    ...new Set([...currentRoleIds, ...input.role_ids]),
  ]);
  if (roleById === null) {
    return { error: "ロールの更新に失敗しました" } as const;
  }
  const rolePlan = planRoleSync({
    actorIsAdmin: isAdmin(access),
    currentRoleIds,
    requestedRoleIds: input.role_ids,
    roleById,
  });
  if (!rolePlan.ok) {
    if (rolePlan.reason === "protected_role") {
      return { error: PROTECTED_ROLE_ERROR } as const;
    }
    return { error: "入力データが不正です" } as const;
  }

  // 1) Read-only pre-checks: nothing has been written if any of them fails.
  const targetCheck = await checkUpdateTarget(admin, userId, input.student_number);
  if (!targetCheck.ok) return { error: targetCheck.error } as const;

  const authEmail = await fetchAuthEmail(admin, userId);
  if (!authEmail.ok) return { error: ROLE_LOOKUP_ERROR } as const;
  const emailSync = planLoginEmailSync(authEmail.email, input.student_number);

  // 2) The login email is derived from the student number, so it must follow the
  //    number. Write it before the RPC: if the RPC then fails the old email is
  //    restored, which needs no operator permission and leaves no audit rows.
  if (emailSync.change) {
    const emailResult = await setLoginEmail(admin, userId, emailSync.email);
    if (emailResult) {
      console.error("[updateMember] Auth email update error:", {
        userId,
        error: emailResult.error,
      });
      const code = (emailResult.error as { code?: unknown } | null)?.code;
      if (code !== "email_exists") {
        captureError(emailResult.error, "updateMember Auth email update error");
      }
      return {
        error: code === "email_exists"
          ? STUDENT_NUMBER_TAKEN_ERROR
          : LOGIN_EMAIL_UPDATE_ERROR,
      } as const;
    }
  }

  // 3) Commit profile and role changes in a single operator-attributed RPC.
  const { data: updatedUserId, error: updateError } = await auth.supabase.rpc(
    "update_member",
    {
      p_user_id: userId,
      p_name: input.name,
      p_student_number: input.student_number,
      p_grade: input.grade,
      p_role_ids: input.role_ids,
    },
  );
  if (updateError || updatedUserId !== userId) {
    // Log only identifying fields: a 23505 `details` carries the student number.
    console.error("[updateMember] RPC error:", {
      userId,
      code: updateError?.code,
      message: updateError?.message,
    });
    const mappedError = mapUpdateMemberRpcError(updateError);
    if (mappedError === ROLE_UPDATE_ERROR) {
      captureError(
        updateError ?? new Error("update_member returned an unexpected user id"),
        "updateMember RPC error",
      );
    }
    if (!emailSync.change || authEmail.email === null) {
      return { error: mappedError } as const;
    }
    const revertResult = await setLoginEmail(admin, userId, authEmail.email);
    if (revertResult) {
      console.error("[updateMember] Auth email revert failed", {
        userId,
        error: revertResult.error,
      });
      captureError(revertResult.error, "updateMember Auth email revert failed");
      return { error: LOGIN_EMAIL_REVERT_ERROR } as const;
    }
    return { error: mappedError } as const;
  }

  // 4) Auth metadata is a separate system; a failure does not undo the DB commit.
  const { error: authErr } = await admin.auth.admin.updateUserById(userId, {
    user_metadata: {
      name: sanitizeForGoTrue(input.name),
      student_number: input.student_number,
      grade: input.grade,
    },
  });
  if (authErr) {
    reportError(authErr, "updateMember Auth metadata update error");
    return {
      error: "部員情報は保存されましたが、Auth のユーザー情報同期に失敗しました。もう一度同じ内容を保存して同期してください",
    } as const;
  }

  revalidatePath("/members/manage");
  revalidatePath("/members");
  return { success: true } as const;
}

// --- 退部処理 ---
export async function retireMember(userId: string) {
  const idValidation = validateInput(memberIdSchema, { userId });
  if (!idValidation.success) {
    return { error: "入力データが不正です" } as const;
  }

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error } as const;

  const auth = authResult.context;
  const access = authResult.access;
  const perm = await verifyManageMembersPermission(auth, access);
  if (!perm.ok) return { error: perm.error } as const;

  const admin = createAdminClient();

  // 非管理者は権限ロール保持者（管理者・会計・部長・副部長・グループロール等）を
  // 操作できない（ロール剥奪・アカウント削除による権限奪取の防止）
  const actorIsAdmin = isAdmin(access);
  const targetRoles = await inspectTargetRoles(admin, userId);
  if (targetRoles === null) {
    return { error: ROLE_LOOKUP_ERROR } as const;
  }
  if (!actorIsAdmin && !targetRoles.manageableByNonAdmin) {
    return { error: PROTECTED_TARGET_ERROR } as const;
  }

  // 0) OB・OG ロールと現在のロールを書き込み前に確認する
  const { data: obRole, error: obRoleFetchErr } = await admin
    .from("roles")
    .select("id, name, type, accounting_group_id")
    .eq("name", ROLE_NAMES_JA.ALUMNI)
    .maybeSingle();
  if (obRoleFetchErr || !obRole) {
    reportError(obRoleFetchErr, "retireMember OB role fetch error");
    return { error: ROLE_LOOKUP_ERROR } as const;
  }
  if (!actorIsAdmin && !isDelegableRole(toRoleAssignment(obRole))) {
    return { error: PROTECTED_ROLE_ERROR } as const;
  }
  // 1) Grade and role changes commit atomically under the operator JWT.
  const { data: retiredUserId, error: retireError } = await auth.supabase.rpc(
    "retire_member",
    { p_user_id: userId },
  );
  if (retireError || retiredUserId !== userId) {
    console.error("[retireMember] RPC error:", retireError);
    if (retireError?.code === "P0002") return { error: MEMBER_NOT_FOUND_ERROR } as const;
    if (retireError?.code === "42501") return { error: PROTECTED_ROLE_ERROR } as const;
    captureError(retireError ?? new Error("retire_member returned an unexpected user id"), "retireMember RPC error");
    return { error: "プロフィール更新に失敗しました" } as const;
  }

  // 2) Auth metadata update remains a separate admin API operation.
  const { error: authErr } = await admin.auth.admin.updateUserById(userId, {
    user_metadata: { grade: 0 },
  });
  if (authErr) {
    reportError(authErr, "retireMember Auth metadata update error");
    return { error: "ユーザー情報の更新に失敗しました" } as const;
  }

  revalidatePath("/members/manage");
  revalidatePath("/members");
  return { success: true } as const;
}

// --- 部員削除（ソフトデリート） ---
export async function deleteMember(userId: string) {
  const idValidation = validateInput(memberIdSchema, { userId });
  if (!idValidation.success) {
    return { error: "入力データが不正です" } as const;
  }

  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error } as const;

  const auth = authResult.context;
  const access = authResult.access;
  const perm = await verifyManageMembersPermission(auth, access);
  if (!perm.ok) return { error: perm.error } as const;

  if (userId === auth.userId) {
    return { error: "自分自身は削除できません" } as const;
  }
  const admin = createAdminClient();
  if (!isAdmin(access)) {
    const targetRoles = await inspectTargetRoles(admin, userId);
    if (targetRoles === null) return { error: ROLE_LOOKUP_ERROR } as const;
    if (!targetRoles.manageableByNonAdmin) return { error: PROTECTED_TARGET_ERROR } as const;
  }

  // The caller's JWT is mandatory: the RPC independently authorizes the actor
  // and atomically removes roles, marks the profile and writes the audit row.
  const { data: deletedId, error } = await auth.supabase.rpc("soft_delete_member", { p_user_id: userId });
  if (error || deletedId !== userId) {
    reportError(error, "deleteMember Soft delete RPC failed");
    return { error: "部員の論理削除に失敗しました。再読み込みして確認してください" } as const;
  }

  // Never delete Auth users: that would cascade into profiles and destroy history.
  // Repeating the RPC is a no-op for the original operator/admin, so ban failures
  // can be retried from the still-open confirmation dialog.
  try {
    const { error: banError } = await admin.auth.admin.updateUserById(userId, { ban_duration: "876000h" });
    if (banError) throw banError;
  } catch (error) {
    reportError(error, "deleteMember Auth ban failed after soft delete");
    return { error: "部員は論理削除済みですがログインの停止に失敗しました。この画面からもう一度削除を実行してください" } as const;
  }

  revalidatePath("/members/manage");
  revalidatePath("/members");
  return { success: true } as const;
}

// --- パスワードリセット ---
export async function resetPasswordMember(userId: string) {
  const idValidation = validateInput(memberIdSchema, { userId });
  if (!idValidation.success) {
    return { error: "入力データが不正です" } as const;
  }

  // Rate limiting: 3 attempts per 15 minutes per IP
  const ip = await getClientIp();
  const rateLimitResult = await passwordResetRateLimiter.check(ip);
  if (!rateLimitResult.success) {
    const retryMinutes = Math.ceil(
      (rateLimitResult.resetAt - Date.now()) / 1000 / 60,
    );
    return {
      error: `パスワードリセットの試行回数上限に達しました。${retryMinutes}分後に再試行してください。`,
    } as const;
  }

  // Adminのみリセット可能
  const authResult = await resolveAuthContext();
  if (!authResult.ok) return { error: authResult.error } as const;

  const auth = authResult.context;
  const adminCheck = await verifyAdmin(auth);
  if (!adminCheck.ok) return { error: adminCheck.error } as const;

  // 自分をリセットすると自分のセッションも失効し、新しいパスワードを表示する前に
  // ログアウトされてしまう。自分のパスワードは設定画面から変更する。
  if (userId === auth.userId) {
    return { error: "自分のパスワードは設定画面から変更してください" } as const;
  }

  const { error: auditError } = await auth.supabase.rpc(
    "audit_member_password_reset_request",
    { p_user_id: userId },
  );
  if (auditError) {
    return {
      error: "パスワードリセットの監査記録に失敗しました。時間をおいて再試行してください",
    } as const;
  }

  const newPassword = generateSecurePassword();
  const passwordFlags = buildTempPasswordFlags(
    new Date(),
    REISSUED_PASSWORD_VALID_DAYS,
  );

  // パスワードと変更強制フラグを 1 回の更新で設定する。管理 API でパスワードを
  // 変更すると Auth (GoTrue) が対象ユーザーの全セッション・リフレッシュトークンを
  // 削除するため、既存のログイン状態はここで無効になる。
  const admin = createAdminClient();
  const { error: resetErr } = await admin.auth.admin.updateUserById(userId, {
    password: newPassword,
    app_metadata: passwordFlags,
  });

  if (resetErr) {
    reportError(resetErr, "resetPasswordMember");
    return { error: "パスワードリセットに失敗しました" } as const;
  }

  revalidatePath("/members/manage");
  return {
    success: true,
    newPassword,
    passwordExpiresAt: passwordFlags.temp_password_expires_at,
  } as const;
}
