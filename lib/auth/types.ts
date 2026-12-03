import type { User, SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@/lib/database.types";

export type SupabaseServerClient = SupabaseClient<Database>;

export type AuthContext = {
  supabase: SupabaseServerClient;
  user: User;
  userId: string;
  profileId: string;
  studentNumber: string | null;
};

export const AUTH_REQUIRED_ERROR = "認証が必要です";
export const PASSWORD_CHANGE_REQUIRED_ERROR =
  "パスワードの変更が必要です。設定画面でパスワードを変更してください";

export type AuthContextError =
  | typeof AUTH_REQUIRED_ERROR
  | typeof PASSWORD_CHANGE_REQUIRED_ERROR;

export type AuthContextResult =
  | { ok: true; context: AuthContext }
  | { ok: false; error: AuthContextError };
