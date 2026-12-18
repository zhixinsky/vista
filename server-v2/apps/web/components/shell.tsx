"use client";
import Link from "next/link";
import { usePathname, useRouter, useSearchParams } from "next/navigation";
import {
  createContext,
  ReactNode,
  Suspense,
  useContext,
  useEffect,
  useState,
} from "react";
import {
  Activity,
  ArrowUpRight,
  Box,
  ChevronRight,
  CircleCheck,
  CircleAlert,
  FolderTree,
  Image,
  LayoutDashboard,
  LogOut,
  Menu,
  Moon,
  PanelLeftClose,
  PanelLeftOpen,
  Settings2,
  ShieldCheck,
  Smartphone,
  Sparkles,
  Sun,
  Users,
  X,
} from "lucide-react";
import { api } from "../lib/api";
import { Badge, Button, Dialog } from "./ui";
const groups = [
  {
    label: "工作空间",
    items: [{ href: "/overview", label: "数据概览", icon: LayoutDashboard }],
  },
  {
    label: "图库管理",
    items: [
      { href: "/categories", label: "图库分类", icon: FolderTree },
    ],
  },
  {
    label: "用户与应用",
    items: [
      { href: "/users", label: "用户分析", icon: Users },
      { href: "/works", label: "用户作品", icon: Box },
      { href: "/releases", label: "App 版本", icon: Smartphone },
      { href: "/diagnostics", label: "诊断中心", icon: Activity },
    ],
  },
  {
    label: "管理",
    items: [{ href: "/settings", label: "系统设置", icon: Settings2 }],
  },
];
type Toast = { id: number; message: string; tone: "ok" | "bad" };
const ToastContext = createContext<
  (message: string, tone?: "ok" | "bad") => void
>(() => undefined);
const ConfirmContext = createContext<(message: string) => Promise<boolean>>(
  async () => false,
);
export function useConfirm() {
  return useContext(ConfirmContext);
}
export function useToast() {
  return useContext(ToastContext);
}
export function Shell({ children }: { children: ReactNode }) {
  return <Suspense fallback={<main className="grid min-h-screen place-items-center text-sm text-[var(--muted)]">正在加载…</main>}><ShellContent>{children}</ShellContent></Suspense>;
}
function ShellContent({ children }: { children: ReactNode }) {
  const [confirmation, setConfirmation] = useState<{
    message: string;
    resolve: (answer: boolean) => void;
  } | null>(null);
  function confirmAction(message: string) {
    return new Promise<boolean>((resolve) =>
      setConfirmation({ message, resolve }),
    );
  }
  function finishConfirmation(answer: boolean) {
    confirmation?.resolve(answer);
    setConfirmation(null);
  }
  const pathname = usePathname(),
    searchParams = useSearchParams(),
    router = useRouter();
  const [categories, setCategories] = useState<Array<{ id: string; title: string; kind: string; published: number; parent_id: string | null }>>([]);
  const [categoryError, setCategoryError] = useState(false);
  const collection = searchParams.get("collection") || "builtin";
  const [ready, setReady] = useState(false),
    [user, setUser] = useState(""),
    [collapsed, setCollapsed] = useState(false),
    [mobileOpen, setMobileOpen] = useState(false),
    [dark, setDark] = useState(false),
    [toasts, setToasts] = useState<Toast[]>([]);
  const selectedCategory = pathname === "/gallery" ? categories.find((item) => item.id === collection) : pathname === "/shares" ? categories.find((item) => item.kind === "share") : undefined;
  const current = groups
    .flatMap((g) => g.items)
    .find((i) => pathname === i.href || pathname.startsWith(i.href + "/"));
  useEffect(() => {
    setDark(document.documentElement.classList.contains("dark"));
    setCollapsed(localStorage.getItem("carvista_nav") === "collapsed");
    void api<{ admin: boolean; user?: string; csrf?: string }>(
      "/api/admin/session",
    )
      .then((s) => {
        if (!s.admin) {
          window.location.replace("/login");
          return;
        }
        if (s.csrf) sessionStorage.setItem("carvista_csrf", s.csrf);
        setUser(s.user || "");
        setReady(true);
      })
      .catch(() => window.location.replace("/login"));
  }, []);
  useEffect(() => {
    if (!ready) return;
    let alive = true;
    const refresh = () => {
      void api<{ items: typeof categories }>("/api/admin/categories")
        .then((result) => { if (alive) { setCategories(result.items.filter((item) => item.published === 1 && !item.parent_id)); setCategoryError(false); } })
        .catch(() => { if (alive) setCategoryError(true); });
    };
    refresh();
    window.addEventListener("carvista:categories-changed", refresh);
    window.addEventListener("focus", refresh);
    return () => { alive = false; window.removeEventListener("carvista:categories-changed", refresh); window.removeEventListener("focus", refresh); };
  }, [ready]);
  useEffect(() => {
    if (!mobileOpen) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") setMobileOpen(false);
    };
    document.addEventListener("keydown", onKey);
    return () => document.removeEventListener("keydown", onKey);
  }, [mobileOpen]);
  function notify(message: string, tone: "ok" | "bad" = "ok") {
    const id = Date.now() + Math.random();
    setToasts((v) => [...v, { id, message, tone }]);
    window.setTimeout(
      () => setToasts((v) => v.filter((t) => t.id !== id)),
      tone === "bad" ? 8000 : 4000,
    );
  }
  function theme() {
    const next = !dark;
    setDark(next);
    document.documentElement.classList.toggle("dark", next);
    localStorage.setItem("carvista_theme", next ? "dark" : "light");
  }
  async function logout() {
    try {
      await api("/api/admin/logout", { method: "POST" });
      sessionStorage.removeItem("carvista_csrf");
      router.replace("/login");
    } catch (e) {
      notify(e instanceof Error ? e.message : "退出失败", "bad");
    }
  }
  const compact = collapsed && !mobileOpen;
  const nav = (
    <>
      <div className="flex h-20 shrink-0 items-center gap-3 px-5">
        <div className="flex h-9 w-9 shrink-0 items-center justify-center rounded-xl bg-[var(--accent)] text-[var(--accent-ink)]">
          <Image size={20} />
        </div>
        {!compact && (
          <div>
            <div className="text-base font-bold tracking-tight">CarVista</div>
            <div className="mt-0.5 text-[10px] tracking-widest text-[var(--muted)]">
              ADMIN CONSOLE
            </div>
          </div>
        )}
      </div>
      <nav className="flex-1 space-y-6 overflow-y-auto px-3 py-3">
        {groups.map((g) => (
          <div key={g.label}>
            {!compact && (
              <p className="mb-2 px-3 text-[10px] font-semibold tracking-wider text-[var(--muted)]">
                {g.label}
              </p>
            )}
            <div className="space-y-1">
              {g.items.map((item) => {
                const active =
                  pathname === item.href ||
                  pathname.startsWith(item.href + "/");
                return (
                  <Link
                    key={item.href}
                    href={item.href}
                    title={compact ? item.label : undefined}
                    aria-label={item.label}
                    aria-current={active ? "page" : undefined}
                    onClick={() => setMobileOpen(false)}
                    className={`flex items-center gap-3 rounded-lg px-3 py-2.5 text-[13px] font-medium transition-colors ${active ? "bg-[var(--soft)] text-[var(--accent)]" : "text-[var(--muted)] hover:bg-[var(--hover)] hover:text-[var(--ink)]"}`}
                  >
                    <item.icon size={18} />
                    {!compact && (
                      <>
                        <span className="flex-1">{item.label}</span>
                        {active && <ChevronRight size={14} />}
                      </>
                    )}
                  </Link>
                );
              })}
              {g.label === "图库管理" && categories.map((category) => {
                const share = category.kind === "share";
                const supported = ["catalog", "buick", "test", "stock", "series", "builtin"].includes(category.kind);
                if (!share && !supported) return null;
                const href = share ? "/shares" : `/gallery?collection=${encodeURIComponent(category.id)}`;
                const active = share ? pathname === "/shares" : pathname === "/gallery" && collection === category.id;
                const Icon = share ? Sparkles : Image;
                return <Link key={category.id} href={href} title={compact ? category.title : undefined}
                  aria-label={category.title} aria-current={active ? "page" : undefined} onClick={() => setMobileOpen(false)}
                  className={`flex items-center gap-3 rounded-lg px-3 py-2.5 text-[13px] font-medium transition-colors ${active ? "bg-[var(--soft)] text-[var(--accent)]" : "text-[var(--muted)] hover:bg-[var(--hover)] hover:text-[var(--ink)]"}`}>
                  <Icon size={18} />{!compact && <><span className="flex-1 truncate">{category.title}</span>{active && <ChevronRight size={14} />}</>}
                </Link>;
              })}
              {g.label === "图库管理" && categoryError && !compact && <p className="px-3 py-1 text-xs text-[var(--muted)]">分类加载失败，请刷新页面</p>}
            </div>
          </div>
        ))}
      </nav>
      {!compact && (
        <div className="mx-4 mb-4 rounded-xl border border-[var(--line)] bg-[var(--panel)] p-3">
          <div className="flex items-center gap-2 text-xs font-medium">
            <ShieldCheck size={15} className="text-[var(--ok)]" />
            CarVista V2
          </div>
          <p className="mt-1.5 text-[11px] text-[var(--muted)]">
            内容、设备与应用，尽在掌握。
          </p>
        </div>
      )}
    </>
  );
  if (!ready)
    return (
      <main className="grid min-h-screen place-items-center text-sm text-[var(--muted)]">
        正在连接工作空间…
      </main>
    );
  return (
    <ToastContext.Provider value={notify}>
      <ConfirmContext.Provider value={confirmAction}>
        <div className="min-h-screen">
          <aside
            className={`fixed inset-y-0 z-20 hidden flex-col border-r border-[var(--line)] bg-[var(--sidebar)] md:flex ${collapsed ? "w-[76px]" : "w-[232px]"}`}
          >
            {nav}
          </aside>
          {mobileOpen && (
            <div
              className="fixed inset-0 z-30 bg-black/40 md:hidden"
              onClick={() => setMobileOpen(false)}
            >
              <aside
                aria-label="导航菜单"
                className="flex h-full w-[260px] flex-col bg-[var(--sidebar)]"
                onClick={(e) => e.stopPropagation()}
              >
                <Button
                  className="absolute left-[220px] top-5"
                  aria-label="关闭菜单"
                  tone="ghost"
                  onClick={() => setMobileOpen(false)}
                >
                  <X />
                </Button>
                {nav}
              </aside>
            </div>
          )}
          <div className={collapsed ? "md:pl-[76px]" : "md:pl-[232px]"}>
            <header className="sticky top-0 z-10 flex h-16 items-center justify-between gap-3 border-b border-[var(--line)] bg-[var(--panel)]/95 px-4 backdrop-blur md:px-8">
              <div className="flex items-center gap-3">
                <Button
                  className="md:hidden"
                  tone="ghost"
                  aria-label="打开菜单"
                  onClick={() => setMobileOpen(true)}
                >
                  <Menu />
                </Button>
                <Button
                  className="hidden md:inline-flex"
                  tone="ghost"
                  aria-label={collapsed ? "展开导航" : "收起导航"}
                  onClick={() =>
                    setCollapsed((v) => {
                      localStorage.setItem(
                        "carvista_nav",
                        v ? "expanded" : "collapsed",
                      );
                      return !v;
                    })
                  }
                >
                  {collapsed ? <PanelLeftOpen /> : <PanelLeftClose />}
                </Button>
                <span className="hidden text-xs text-[var(--muted)] sm:inline">
                  工作空间
                </span>
                <ChevronRight
                  size={13}
                  className="hidden text-[var(--muted)] sm:inline"
                />
                <span className="text-xs font-medium">
                  {selectedCategory?.title || current?.label || "详情"}
                </span>
              </div>
              <div className="flex items-center gap-3">
                <span className="hidden lg:block">
                  <Badge>V2 Console</Badge>
                </span>
                <Button
                  tone="ghost"
                  aria-label={dark ? "切换浅色模式" : "切换深色模式"}
                  title={dark ? "浅色模式" : "深色模式"}
                  onClick={theme}
                >
                  {dark ? <Sun /> : <Moon />}
                </Button>
                <details className="relative">
                  <summary className="flex list-none items-center gap-2 rounded-lg px-2 py-1.5">
                    <span className="flex h-7 w-7 items-center justify-center rounded-full bg-[var(--soft)] text-xs font-semibold text-[var(--accent)]">
                      {user.slice(0, 1).toUpperCase()}
                    </span>
                    <span className="hidden text-xs sm:block">{user}</span>
                  </summary>
                  <div className="absolute right-0 mt-3 w-40 rounded-xl border border-[var(--line)] bg-[var(--panel)] p-2 shadow-[var(--shadow)]">
                    <Button
                      className="w-full justify-start"
                      tone="ghost"
                      onClick={() => void logout()}
                    >
                      <LogOut />
                      退出登录
                    </Button>
                  </div>
                </details>
              </div>
            </header>
            <main className="console-content">{children}</main>
          </div>
          <div
            className="fixed bottom-5 right-5 z-50 flex w-[min(360px,calc(100vw-40px))] flex-col gap-2"
            aria-live="polite"
          >
            {toasts.map((t) => (
              <div
                key={t.id}
                role={t.tone === "bad" ? "alert" : "status"}
                className="flex items-start gap-3 rounded-xl border border-[var(--line)] bg-[var(--panel)] p-4 text-sm shadow-[var(--shadow)]"
              >
                {t.tone === "ok" ? (
                  <CircleCheck
                    size={18}
                    className="shrink-0 text-[var(--ok)]"
                  />
                ) : (
                  <CircleAlert
                    size={18}
                    className="shrink-0 text-[var(--danger)]"
                  />
                )}
                <p className="flex-1">{t.message}</p>
                <button
                  aria-label="关闭通知"
                  onClick={() =>
                    setToasts((v) => v.filter((x) => x.id !== t.id))
                  }
                >
                  <X size={14} />
                </button>
              </div>
            ))}
          </div>
        </div>
        {confirmation && (
          <Dialog title="确认删除" onClose={() => finishConfirmation(false)}>
            <p className="text-sm leading-relaxed text-[var(--muted)]">
              {confirmation.message} 此操作无法撤销。
            </p>
            <div className="mt-6 flex justify-end gap-2">
              <Button onClick={() => finishConfirmation(false)}>取消</Button>
              <Button tone="danger" onClick={() => finishConfirmation(true)}>
                确认删除
              </Button>
            </div>
          </Dialog>
        )}
      </ConfirmContext.Provider>
    </ToastContext.Provider>
  );
}
