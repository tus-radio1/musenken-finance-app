"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import { Menu } from "lucide-react";
import { Button } from "@/components/ui/button";
import {
  Sheet,
  SheetContent,
  SheetHeader,
  SheetTitle,
  SheetDescription,
} from "@/components/ui/sheet";
import { useSidebarDataContext } from "@/components/sidebar-data-provider";
import {
  PendingSubsidyList,
  SidebarAccount,
  SidebarNavList,
} from "@/components/sidebar/sidebar-sections";

export function MobileSidebar() {
  const [open, setOpen] = useState(false);
  const {
    pathname,
    roleNames,
    userProfile,
    isLoadingRoles,
    pendingSubsidies,
    navItems,
  } = useSidebarDataContext();

  // --- スワイプ検出 ---
  const touchStartX = useRef<number | null>(null);
  const touchStartY = useRef<number | null>(null);

  const handleTouchStart = useCallback((e: TouchEvent) => {
    const touch = e.touches[0];
    touchStartX.current = touch.clientX;
    touchStartY.current = touch.clientY;
  }, []);

  const handleTouchEnd = useCallback(
    (e: TouchEvent) => {
      if (touchStartX.current === null || touchStartY.current === null) return;

      const touch = e.changedTouches[0];
      const deltaX = touch.clientX - touchStartX.current;
      const deltaY = Math.abs(touch.clientY - touchStartY.current);

      // 左端30px以内から右に80px以上スワイプ（縦方向の移動が横方向より小さい場合のみ）
      if (!open && touchStartX.current < 30 && deltaX > 80 && deltaY < deltaX) {
        setOpen(true);
      }

      touchStartX.current = null;
      touchStartY.current = null;
    },
    [open],
  );

  useEffect(() => {
    // md (768px) 未満の場合のみスワイプを有効化
    const mq = window.matchMedia("(max-width: 767px)");
    const update = () => {
      if (mq.matches) {
        document.addEventListener("touchstart", handleTouchStart, {
          passive: true,
        });
        document.addEventListener("touchend", handleTouchEnd, {
          passive: true,
        });
      } else {
        document.removeEventListener("touchstart", handleTouchStart);
        document.removeEventListener("touchend", handleTouchEnd);
      }
    };

    update();
    mq.addEventListener("change", update);

    return () => {
      mq.removeEventListener("change", update);
      document.removeEventListener("touchstart", handleTouchStart);
      document.removeEventListener("touchend", handleTouchEnd);
    };
  }, [handleTouchStart, handleTouchEnd]);

  return (
    <>
      {/* ハンバーガーメニューボタン */}
      <div className="fixed top-3 left-3 z-40 md:hidden">
        <Button
          variant="ghost"
          size="icon"
          onClick={() => setOpen(true)}
          className="h-10 w-10 rounded-full bg-background/80 backdrop-blur shadow-sm border text-foreground"
          aria-label="メニューを開く"
        >
          <Menu className="h-5 w-5" aria-hidden="true" />
        </Button>
      </div>

      {/* ドロワー */}
      <Sheet open={open} onOpenChange={setOpen}>
        <SheetContent side="left" className="w-[280px] p-0 flex flex-col">
          <SheetHeader className="border-b px-4 py-4">
            <SheetTitle className="text-lg font-bold">無線研会計班</SheetTitle>
            <SheetDescription className="sr-only">
              ナビゲーションメニュー
            </SheetDescription>
          </SheetHeader>

          <SidebarNavList
            items={navItems}
            pathname={pathname}
            onNavigate={() => setOpen(false)}
            className="overflow-y-auto py-3"
          />
          <PendingSubsidyList subsidies={pendingSubsidies} />
          <SidebarAccount
            roleNames={roleNames}
            isLoadingRoles={isLoadingRoles}
            userProfile={userProfile}
          />
        </SheetContent>
      </Sheet>
    </>
  );
}
