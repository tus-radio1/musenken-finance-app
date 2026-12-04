"use client";

import { useState, useSyncExternalStore } from "react";
import { useRouter } from "next/navigation";
import { useTheme } from "next-themes";
import { TriangleAlert } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Card,
  CardContent,
  CardDescription,
  CardFooter,
  CardHeader,
  CardTitle,
} from "@/components/ui/card";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { formatTempPasswordExpiry } from "@/lib/password-policy";
import { updateUserPassword } from "./actions";

// Hydration-safe "mounted" detection without set-state-in-effect (E-3)
const noop = () => () => {};
const getTrue = () => true;
const getFalse = () => false;

// パスワード要件（サーバー側 updateUserPasswordSchema と同一条件）
const PASSWORD_MIN_LENGTH = 8;
const PASSWORD_PATTERN = /^(?=.*[a-z])(?=.*[A-Z])(?=.*\d)/;

type SettingsClientProps = {
  fullName: string;
  passwordChangeRequired?: boolean;
  temporaryPasswordExpiresAt?: string | null;
};

export function SettingsClient({
  fullName,
  passwordChangeRequired = false,
  temporaryPasswordExpiresAt = null,
}: SettingsClientProps) {
  const mounted = useSyncExternalStore(noop, getTrue, getFalse);
  const { theme, setTheme } = useTheme();
  const router = useRouter();

  const [password, setPassword] = useState("");
  const [confirmPassword, setConfirmPassword] = useState("");
  const [isUpdating, setIsUpdating] = useState(false);

  const handlePasswordUpdate = async () => {
    if (!password || !confirmPassword) {
      toast.error("パスワードを入力してください");
      return;
    }

    if (password !== confirmPassword) {
      toast.error("パスワードが一致しません");
      return;
    }

    if (password.length < PASSWORD_MIN_LENGTH) {
      toast.error("パスワードは8文字以上で入力してください");
      return;
    }

    if (!PASSWORD_PATTERN.test(password)) {
      toast.error(
        "パスワードには大文字・小文字・数字をそれぞれ1文字以上含めてください",
      );
      return;
    }

    setIsUpdating(true);
    const result = await updateUserPassword(password);
    setIsUpdating(false);

    if (result.success) {
      toast.success(
        result.requiresLogin
          ? "パスワードを更新しました。新しいパスワードでログインし直してください。"
          : "パスワードを更新しました",
      );
      setPassword("");
      setConfirmPassword("");
      if (result.requiresLogin) {
        router.push("/login");
        router.refresh();
        return;
      }
      // 変更強制が解除されたので、他の画面へ移動できるようにする
      if (passwordChangeRequired) {
        router.push("/");
        router.refresh();
      }
    } else {
      toast.error(`パスワードの更新に失敗しました: ${result.error}`);
    }
  };

  return (
    <div className="space-y-6">
      {passwordChangeRequired && (
        <div
          role="alert"
          className="flex gap-3 rounded-lg border border-destructive/50 bg-destructive/10 p-4 text-sm"
        >
          <TriangleAlert
            className="mt-0.5 h-4 w-4 shrink-0 text-destructive"
            aria-hidden="true"
          />
          <div className="space-y-1">
            <p className="font-medium text-destructive">
              パスワードの変更が必要です
            </p>
            <p className="text-muted-foreground">
              初期パスワード（または再発行されたパスワード）のままです。下の「パスワードの変更」から新しいパスワードを設定するまで、他の画面は利用できません。
              {temporaryPasswordExpiresAt
                ? `現在のパスワードの有効期限は ${formatTempPasswordExpiry(temporaryPasswordExpiresAt)} までです。`
                : ""}
            </p>
          </div>
        </div>
      )}

      {/* アカウント情報 */}
      {fullName && (
        <Card>
          <CardHeader>
            <CardTitle>アカウント情報</CardTitle>
            <CardDescription>
              ログイン中のアカウント情報です。
            </CardDescription>
          </CardHeader>
          <CardContent>
            <div className="space-y-1">
              <p className="text-sm text-muted-foreground">氏名</p>
              <p className="text-sm font-medium">{fullName}</p>
            </div>
          </CardContent>
        </Card>
      )}

      {/* パスワード設定 */}
      <Card>
        <CardHeader>
          <CardTitle>パスワードの変更</CardTitle>
          <CardDescription>
            アカウントのセキュリティを保つために、定期的な変更をお勧めします。
          </CardDescription>
        </CardHeader>
        <CardContent className="space-y-4">
          <div className="space-y-2">
            <Label htmlFor="new-password">新しいパスワード</Label>
            <Input
              id="new-password"
              type="password"
              value={password}
              onChange={(e) => setPassword(e.target.value)}
            />
            <p className="text-xs text-muted-foreground">
              8文字以上、大文字・小文字・数字をそれぞれ1文字以上含めてください。
            </p>
          </div>
          <div className="space-y-2">
            <Label htmlFor="confirm-password">新しいパスワード（確認）</Label>
            <Input
              id="confirm-password"
              type="password"
              value={confirmPassword}
              onChange={(e) => setConfirmPassword(e.target.value)}
            />
          </div>
        </CardContent>
        <CardFooter>
          <Button onClick={handlePasswordUpdate} disabled={isUpdating}>
            {isUpdating ? "更新中..." : "パスワードを更新"}
          </Button>
        </CardFooter>
      </Card>

      {/* 外観設定 */}
      <Card>
        <CardHeader>
          <CardTitle>外観設定</CardTitle>
          <CardDescription>
            アプリケーションのテーマ（ダークモード）を設定します。
          </CardDescription>
        </CardHeader>
        <CardContent>
          <div className="space-y-2 max-w-[200px]">
            <Label htmlFor="theme">テーマ</Label>
            {mounted ? (
              <Select value={theme} onValueChange={setTheme}>
                <SelectTrigger id="theme">
                  <SelectValue placeholder="テーマを選択" />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="light">ライト</SelectItem>
                  <SelectItem value="dark">ダーク</SelectItem>
                  <SelectItem value="system">システム</SelectItem>
                </SelectContent>
              </Select>
            ) : (
              <Select disabled>
                <SelectTrigger id="theme-loading">
                  <SelectValue placeholder="読み込み中..." />
                </SelectTrigger>
              </Select>
            )}
          </div>
        </CardContent>
      </Card>
    </div>
  );
}
