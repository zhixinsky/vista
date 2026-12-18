"use client";
import { ReactNode, useEffect, useId, useRef, useState } from "react";
import {
  AlertCircle,
  CheckCircle2,
  Inbox,
  X,
  ChevronLeft,
  ChevronRight,
  LoaderCircle,
} from "lucide-react";

export function Button({
  children,
  tone = "default",
  className = "",
  pending = false,
  ...props
}: React.ButtonHTMLAttributes<HTMLButtonElement> & {
  tone?: "default" | "primary" | "danger" | "ghost";
  pending?: boolean;
}) {
  return (
    <button
      type="button"
      {...props}
      disabled={props.disabled || pending}
      aria-busy={pending || undefined}
      className={`cv-button cv-button-${tone} ${className}`}
    >
      {pending && <LoaderCircle className="animate-spin" />}
      {children}
    </button>
  );
}
export function Field({
  label,
  children,
  detail,
}: {
  label: string;
  children: ReactNode;
  detail?: string;
}) {
  return (
    <label className="block text-sm">
      <span className="font-medium">{label}</span>
      <div className="mt-2">{children}</div>
      {detail && (
        <span className="mt-1.5 block text-xs leading-relaxed text-[var(--muted)]">
          {detail}
        </span>
      )}
    </label>
  );
}
export const controlClass = "cv-control";
export function Banner({
  children,
  tone = "bad",
}: {
  children: ReactNode;
  tone?: "bad" | "ok";
}) {
  const Icon = tone === "ok" ? CheckCircle2 : AlertCircle;
  return (
    <div
      role={tone === "bad" ? "alert" : "status"}
      className={`flex items-start gap-2 rounded-lg border px-4 py-3 text-sm ${tone === "ok" ? "border-emerald-500/15 bg-emerald-500/5 text-[var(--ok)]" : "border-red-500/15 bg-red-500/5 text-[var(--danger)]"}`}
    >
      <Icon size={17} className="mt-0.5 shrink-0" />
      <div>{children}</div>
    </div>
  );
}
export function Empty({
  title,
  detail,
  action,
}: {
  title: string;
  detail?: string;
  action?: ReactNode;
}) {
  return (
    <div className="flex flex-col items-center rounded-xl border border-dashed border-[var(--line)] px-6 py-12 text-center">
      <Inbox size={28} className="mb-3 text-[var(--muted)]" />
      <p className="font-medium">{title}</p>
      {detail && (
        <p className="mt-2 max-w-md text-sm leading-relaxed text-[var(--muted)]">
          {detail}
        </p>
      )}
      {action && <div className="mt-4">{action}</div>}
    </div>
  );
}
export function Skeleton({ className = "" }: { className?: string }) {
  return (
    <div
      role="status"
      aria-label="正在加载"
      className={`animate-pulse rounded-lg bg-[var(--line)] ${className}`}
    />
  );
}
export function Panel({
  children,
  className = "",
}: {
  children: ReactNode;
  className?: string;
}) {
  return <section className={`cv-panel ${className}`}>{children}</section>;
}
export function Badge({
  children,
  tone = "default",
}: {
  children: ReactNode;
  tone?: "default" | "ok" | "bad" | "accent";
}) {
  return <span className={`cv-badge cv-badge-${tone}`}>{children}</span>;
}
export function PageHeader({
  title,
  description,
  actions,
  eyebrow,
}: {
  title: string;
  description?: string;
  actions?: ReactNode;
  eyebrow?: string;
}) {
  return (
    <div className="mb-6 flex flex-wrap items-center justify-between gap-4">
      <div>
        {eyebrow && (
          <p className="mb-1.5 text-[11px] font-semibold tracking-[.16em] text-[var(--muted)]">
            {eyebrow}
          </p>
        )}
        <h1>{title}</h1>
        {description && (
          <p className="mt-2 text-sm leading-relaxed text-[var(--muted)]">
            {description}
          </p>
        )}
      </div>
      {actions && (
        <div className="flex flex-wrap items-center gap-2">{actions}</div>
      )}
    </div>
  );
}
export function StatCard({
  label,
  value,
  detail,
  icon,
}: {
  label: string;
  value: ReactNode;
  detail?: string;
  icon?: ReactNode;
}) {
  return (
    <Panel className="p-5">
      <div className="flex items-center justify-between text-xs font-medium text-[var(--muted)]">
        <span>{label}</span>
        <span className="rounded-lg bg-[var(--hover)] p-2 text-[var(--accent)]">
          {icon}
        </span>
      </div>
      <div className="cv-stat-number mt-2">{value}</div>
      {detail && <p className="mt-2 text-xs text-[var(--muted)]">{detail}</p>}
    </Panel>
  );
}
function Overlay({
  title,
  children,
  onClose,
  drawer = false,
}: {
  title: string;
  children: ReactNode;
  onClose: () => void;
  drawer?: boolean;
}) {
  const [dirty, setDirty] = useState(false),
    [discard, setDiscard] = useState(false);
  const attemptClose = () => {
    if (dirty) setDiscard(true);
    else onClose();
  };
  const ref = useRef<HTMLDivElement>(null),
    close = useRef(attemptClose),
    id = useId();
  close.current = attemptClose;
  useEffect(() => {
    const previous = document.activeElement as HTMLElement | null;
    const old = document.body.style.overflow;
    document.body.style.overflow = "hidden";
    const el = ref.current!;
    el.focus();
    function key(e: KeyboardEvent) {
      if (e.key === "Escape") {
        e.preventDefault();
        close.current();
      }
      if (e.key !== "Tab") return;
      const nodes = [
        ...el.querySelectorAll<HTMLElement>(
          'button:not(:disabled),a[href],input:not(:disabled),select:not(:disabled),textarea:not(:disabled),[tabindex="0"]',
        ),
      ].filter((n) => n.getClientRects().length);
      if (!nodes.length) {
        e.preventDefault();
        el.focus();
        return;
      }
      const first = nodes[0],
        last = nodes[nodes.length - 1];
      if (
        e.shiftKey &&
        (document.activeElement === first || document.activeElement === el)
      ) {
        e.preventDefault();
        last.focus();
      } else if (
        !e.shiftKey &&
        (document.activeElement === last || document.activeElement === el)
      ) {
        e.preventDefault();
        first.focus();
      }
    }
    el.addEventListener("keydown", key);
    return () => {
      el.removeEventListener("keydown", key);
      document.body.style.overflow = old;
      previous?.focus();
    };
  }, []);
  return (
    <div
      className={`fixed inset-0 z-40 bg-black/35 backdrop-blur-[2px] ${drawer ? "flex justify-end" : "grid place-items-center p-4"}`}
      onMouseDown={attemptClose}
    >
      <div
        ref={ref}
        role="dialog"
        aria-modal="true"
        aria-labelledby={id}
        tabIndex={-1}
        className={
          drawer
            ? "h-full w-full max-w-xl overflow-y-auto border-l border-[var(--line)] bg-[var(--panel)] p-6 shadow-[var(--shadow)] outline-none"
            : "max-h-[90dvh] w-full max-w-lg overflow-y-auto rounded-2xl border border-[var(--line)] bg-[var(--panel)] p-6 shadow-[var(--shadow)] outline-none"
        }
        onChangeCapture={() => setDirty(true)}
        onMouseDown={(e) => e.stopPropagation()}
      >
        <div className="mb-6 flex items-center justify-between gap-4">
          <h2 id={id} className="text-lg font-semibold">
            {title}
          </h2>
          <Button tone="ghost" aria-label="关闭" onClick={attemptClose}>
            <X />
          </Button>
        </div>
        {discard && (
          <div className="mb-5">
            <Banner>有尚未保存的修改。</Banner>
            <div className="mt-3 flex justify-end gap-2">
              <Button onClick={() => setDiscard(false)}>继续编辑</Button>
              <Button tone="danger" onClick={onClose}>
                放弃修改
              </Button>
            </div>
          </div>
        )}
        {children}
      </div>
    </div>
  );
}
export function Dialog(props: {
  title: string;
  children: ReactNode;
  onClose: () => void;
}) {
  return <Overlay {...props} />;
}
export function Drawer(props: {
  title: string;
  children: ReactNode;
  onClose: () => void;
}) {
  return <Overlay {...props} drawer />;
}
export function Pager({
  page,
  total,
  pageSize,
  onPage,
}: {
  page: number;
  total: number;
  pageSize: number;
  onPage: (page: number) => void;
}) {
  const pages = Math.max(1, Math.ceil(total / pageSize));
  return (
    <div className="flex flex-wrap items-center justify-between gap-3 py-2 text-xs text-[var(--muted)]">
      <span>
        共{" "}
        <strong className="text-[var(--ink)]">{total.toLocaleString()}</strong>{" "}
        条记录
      </span>
      <div className="flex items-center gap-2">
        <Button
          aria-label="上一页"
          disabled={page <= 1}
          onClick={() => onPage(page - 1)}
        >
          <ChevronLeft />
        </Button>
        <span className="px-2 tabular-nums">
          {page} / {pages}
        </span>
        <Button
          aria-label="下一页"
          disabled={page >= pages}
          onClick={() => onPage(page + 1)}
        >
          <ChevronRight />
        </Button>
      </div>
    </div>
  );
}
