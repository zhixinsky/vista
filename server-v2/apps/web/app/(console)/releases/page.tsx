"use client";
import { FormEvent, useEffect, useRef, useState } from "react";
import {
  ArrowDownToLine,
  CheckCircle2,
  Copy,
  FileArchive,
  Package,
  Pencil,
  Plus,
  RefreshCw,
  Rocket,
  Smartphone,
  Trash2,
  UploadCloud,
} from "lucide-react";
import { useToast } from "../../../components/shell";
import {
  Badge,
  Banner,
  Button,
  controlClass,
  Dialog,
  Drawer,
  Empty,
  Field,
  PageHeader,
  Panel,
  Skeleton,
  StatCard,
} from "../../../components/ui";
import { api } from "../../../lib/api";
import { formatBytes, formatTime } from "../../../lib/format";
type Release = {
  id: string;
  version: string;
  build: string;
  bundle_id: string;
  min_ios: string;
  channel: string;
  notes: string;
  status: string;
  min_build: string;
  api_version: number;
  bytes: number;
  sha256: string;
  created_at: string;
  published_at: string | null;
  downloads: number;
};
const statusName: Record<string, string> = {
  draft: "草稿",
  published: "已发布",
  withdrawn: "已下架",
};
export default function ReleasesPage() {
  const [items, setItems] = useState<Release[] | null>(null),
    [error, setError] = useState(""),
    [creating, setCreating] = useState(false),
    [selected, setSelected] = useState<Release | null>(null),
    [confirm, setConfirm] = useState<Release | null>(null),
    [replacing, setReplacing] = useState<Release | null>(null),
    [deleting, setDeleting] = useState<Release | null>(null),
    [pending, setPending] = useState(false),
    [channel, setChannel] = useState("all");
  const notify = useToast();
  async function load() {
    setError("");
    try {
      setItems((await api<{ items: Release[] }>("/api/admin/releases")).items);
    } catch (e) {
      setError(e instanceof Error ? e.message : "版本加载失败");
    }
  }
  useEffect(() => {
    void load();
  }, []);
  async function changeStatus() {
    if (!confirm) return;
    setPending(true);
    try {
      await api(`/api/admin/releases/${confirm.id}`, {
        method: "PATCH",
        body: JSON.stringify({
          status: confirm.status === "published" ? "withdrawn" : "published",
        }),
      });
      notify(
        confirm.status === "published"
          ? "版本已下架，公开下载已停止"
          : "新版本已发布",
      );
      setConfirm(null);
      await load();
    } catch (e) {
      notify(e instanceof Error ? e.message : "操作失败", "bad");
    } finally {
      setPending(false);
    }
  }
  async function editRelease(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!selected || pending) return;
    const form = new FormData(e.currentTarget);
    setPending(true);
    try {
      await api<Release>(`/api/admin/releases/${selected.id}`, {
        method: "PATCH",
        body: JSON.stringify(Object.fromEntries(form)),
      });
      setSelected(null);
      notify("版本信息已保存");
      await load();
    } catch (e) {
      notify(e instanceof Error ? e.message : "保存失败", "bad");
    } finally {
      setPending(false);
    }
  }
  async function removeRelease() {
    if (!deleting || pending) return;
    setPending(true);
    try {
      await api(`/api/admin/releases/${deleting.id}`, { method: "DELETE" });
      notify("版本已删除，安装包文件已移除");
      setDeleting(null);
      await load();
    } catch (e) {
      notify(e instanceof Error ? e.message : "删除失败", "bad");
    } finally {
      setPending(false);
    }
  }
  async function copy(r: Release) {
    try {
      await navigator.clipboard.writeText(
        `${location.origin}/api/app/releases/${r.id}/download`,
      );
      notify("下载链接已复制");
    } catch {
      notify("复制失败，请从版本详情打开下载链接", "bad");
    }
  }
  const visible = (items || []).filter(
    (r) => channel === "all" || r.channel === channel,
  );
  return (
    <div className="space-y-5">
      <PageHeader
        eyebrow="APP DISTRIBUTION"
        title="App 版本"
        description="管理 IPA 发布，让每台设备获得适合它的更新。"
        actions={
          <>
            <Button onClick={() => void load()}>
              <RefreshCw />
              刷新
            </Button>
            <Button tone="primary" onClick={() => setCreating(true)}>
              <Plus />
              上传新版本
            </Button>
          </>
        }
      />
      {error && (
        <Banner>
          {error}{" "}
          <button className="ml-2 underline" onClick={() => void load()}>
            重试
          </button>
        </Banner>
      )}
      <div className="grid gap-4 sm:grid-cols-3">
        <StatCard
          label="已发布版本"
          value={items?.filter((r) => r.status === "published").length ?? "—"}
          detail="可供 App 检查更新与下载"
          icon={<Rocket size={17} />}
        />
        <StatCard
          label="待发布草稿"
          value={items?.filter((r) => r.status === "draft").length ?? "—"}
          detail="上传后核对信息，再发布"
          icon={<Package size={17} />}
        />
        <StatCard
          label="公开下载请求"
          value={
            items?.reduce((n, r) => n + r.downloads, 0).toLocaleString() ?? "—"
          }
          detail="下载请求次数，不等同于安装数"
          icon={<ArrowDownToLine size={17} />}
        />
      </div>
      <Panel className="overflow-hidden">
        <div className="flex flex-wrap items-center justify-between gap-3 border-b border-[var(--line)] p-5">
          <div>
            <h2 className="font-semibold">版本记录</h2>
            <p className="mt-1 text-xs text-[var(--muted)]">
              按上传时间排列 · App 自动选择兼容且 Build 更新的版本
            </p>
          </div>
          <div className="cv-segment">
            {[
              ["all", "全部"],
              ["stable", "稳定版"],
              ["beta", "测试版"],
            ].map(([value, label]) => (
              <button
                key={value}
                aria-pressed={channel === value}
                onClick={() => setChannel(value)}
              >
                {label}
              </button>
            ))}
          </div>
        </div>
        {!items && !error ? (
          <div className="p-5">
            <Skeleton className="h-52" />
          </div>
        ) : visible.length ? (
          <div className="overflow-x-auto">
            <table className="w-full min-w-[900px] text-left">
              <thead>
                <tr>
                  {[
                    "版本",
                    "渠道 / 状态",
                    "兼容要求",
                    "大小",
                    "上传时间",
                    "操作",
                  ].map((h) => (
                    <th key={h} className="px-5 py-3">
                      {h}
                    </th>
                  ))}
                </tr>
              </thead>
              <tbody>
                {visible.map((r) => (
                  <tr key={r.id} className="border-t border-[var(--line)]">
                    <td className="px-5 py-4">
                      <button
                        onClick={() => setSelected(r)}
                        className="font-semibold text-[var(--accent)]"
                      >
                        CarVista {r.version}
                      </button>
                      <p className="mt-1 text-xs text-[var(--muted)]">
                        Build {r.build}
                      </p>
                    </td>
                    <td className="px-5 py-4">
                      <div className="flex gap-2">
                        <Badge
                          tone={r.channel === "beta" ? "accent" : "default"}
                        >
                          {r.channel === "beta" ? "测试版" : "稳定版"}
                        </Badge>
                        <Badge
                          tone={
                            r.status === "published"
                              ? "ok"
                              : r.status === "withdrawn"
                                ? "bad"
                                : "default"
                          }
                        >
                          {statusName[r.status]}
                        </Badge>
                      </div>
                    </td>
                    <td className="px-5 py-4 text-xs">
                      <p>iOS {r.min_ios} 及以上</p>
                      <p className="mt-1 text-[var(--muted)]">
                        V{r.api_version} 后台
                      </p>
                    </td>
                    <td className="px-5 py-4 text-xs tabular-nums">
                      {formatBytes(r.bytes)}
                    </td>
                    <td className="px-5 py-4 text-xs text-[var(--muted)]">
                      {formatTime(r.created_at)}
                    </td>
                    <td className="px-5 py-4">
                      <div className="flex gap-2">
                        <a
                          className="cv-button cv-button-default"
                          href={`/api/admin/releases/${r.id}/download`}
                        >
                          <ArrowDownToLine size={15} />
                          IPA
                        </a>
                        <Button
                          tone={
                            r.status === "published" ? "default" : "primary"
                          }
                          onClick={() => setConfirm(r)}
                        >
                          {r.status === "published" ? "下架" : "发布"}
                        </Button>
                        <Button
                          tone="ghost"
                          disabled={r.status === "published"}
                          title={
                            r.status === "published"
                              ? "请先下架，再替换安装包"
                              : undefined
                          }
                          onClick={() => setReplacing(r)}
                        >
                          <Pencil size={15} />
                          编辑
                        </Button>
                        <Button
                          tone="ghost"
                          disabled={r.status === "published"}
                          title={
                            r.status === "published"
                              ? "请先下架，再删除版本"
                              : undefined
                          }
                          onClick={() => setDeleting(r)}
                        >
                          <Trash2 size={15} />
                          删除
                        </Button>
                        {r.status === "published" && (
                          <Button
                            tone="ghost"
                            aria-label={`复制 ${r.version} 下载链接`}
                            onClick={() => void copy(r)}
                          >
                            <Copy />
                          </Button>
                        )}
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ) : (
          <div className="p-6">
            <Empty
              title={error ? "版本暂不可用" : "还没有版本记录"}
              detail="上传 IPA 后自动读取版本信息。保存为草稿，确认后即可发布。"
              action={
                <Button tone="primary" onClick={() => setCreating(true)}>
                  <UploadCloud />
                  上传 IPA
                </Button>
              }
            />
          </div>
        )}
      </Panel>
      <div className="flex items-start gap-3 rounded-xl border border-[var(--line)] px-5 py-4 text-xs leading-relaxed text-[var(--muted)]">
        <Smartphone size={18} className="shrink-0" />
        <p>
          IPA 下载后需使用适合该安装包签名的安装方式。App
          内提供更新说明与下载入口；下载不会自动完成安装。
        </p>
      </div>
      {creating && (
        <UploadDialog
          onClose={() => setCreating(false)}
          onDone={async () => {
            setCreating(false);
            notify("IPA 已上传并保存为草稿");
            await load();
          }}
        />
      )}
      {replacing && (
        <UploadDialog
          release={replacing}
          onClose={() => setReplacing(null)}
          onDone={async () => {
            setReplacing(null);
            notify("安装包已替换，版本信息已按新包更新");
            await load();
          }}
        />
      )}
      {deleting && (
        <Dialog
          title="删除此版本？"
          onClose={() => {
            if (!pending) setDeleting(null);
          }}
        >
          <p className="text-sm leading-relaxed text-[var(--muted)]">
            CarVista {deleting.version} · Build {deleting.build}。
            删除后版本记录与安装包文件会一并移除，下载链接立即失效；已安装的设备不受影响。
          </p>
          <div className="mt-6 flex justify-end gap-2">
            <Button disabled={pending} onClick={() => setDeleting(null)}>
              取消
            </Button>
            <Button
              tone="danger"
              pending={pending}
              onClick={() => void removeRelease()}
            >
              确认删除
            </Button>
          </div>
        </Dialog>
      )}
      {selected && (
        <Drawer
          title={`CarVista ${selected.version}`}
          onClose={() => {
            if (!pending) setSelected(null);
          }}
        >
          <div className="space-y-6">
            <div className="flex gap-2">
              <Badge tone="accent">Build {selected.build}</Badge>
              <Badge>
                {selected.channel === "stable" ? "稳定版" : "测试版"}
              </Badge>
              <Badge>{statusName[selected.status]}</Badge>
            </div>
            {selected.status === "published" ? (
              <div>
                <h3 className="mb-2 text-sm font-semibold">更新说明</h3>
                <p className="whitespace-pre-wrap text-sm leading-relaxed text-[var(--muted)]">
                  {selected.notes}
                </p>
              </div>
            ) : (
              <form onSubmit={(e) => void editRelease(e)} className="space-y-4">
                <Field label="更新说明" detail="选填">
                  <textarea
                    name="notes"
                    className={controlClass}
                    defaultValue={selected.notes}
                    rows={5}
                    maxLength={10000}
                  />
                </Field>
                <Field label="最低支持 Build" detail="0 表示不要求强制更新">
                  <input
                    name="min_build"
                    className={controlClass}
                    defaultValue={selected.min_build}
                    required
                  />
                </Field>
                <Button type="submit" pending={pending}>
                  保存版本信息
                </Button>
              </form>
            )}
            <dl className="space-y-3 text-sm">
              {[
                ["Bundle ID", selected.bundle_id],
                ["最低系统", `iOS ${selected.min_ios}`],
                [
                  "最低支持 Build",
                  selected.min_build === "0"
                    ? "不强制升级"
                    : selected.min_build,
                ],
                ["后台协议", `V${selected.api_version}`],
                ["安装包大小", formatBytes(selected.bytes)],
                ["公开下载请求", String(selected.downloads)],
              ].map(([k, v]) => (
                <div
                  key={k}
                  className="flex justify-between gap-4 border-b border-[var(--line)] pb-3"
                >
                  <dt className="text-[var(--muted)]">{k}</dt>
                  <dd className="break-all text-right">{v}</dd>
                </div>
              ))}
            </dl>
            <div>
              <h3 className="text-xs font-medium">SHA-256</h3>
              <p className="mt-2 break-all rounded-lg bg-[var(--hover)] p-3 font-mono text-[11px] text-[var(--muted)]">
                {selected.sha256}
              </p>
            </div>
            <a
              className="cv-button cv-button-primary"
              href={`/api/admin/releases/${selected.id}/download`}
            >
              <ArrowDownToLine size={16} />
              下载安装包
            </a>
          </div>
        </Drawer>
      )}
      {confirm && (
        <Dialog
          title={
            confirm.status === "published" ? "下架此版本？" : "发布此版本？"
          }
          onClose={() => {
            if (!pending) setConfirm(null);
          }}
        >
          <p className="text-sm leading-relaxed text-[var(--muted)]">
            CarVista {confirm.version} · Build {confirm.build} ·{" "}
            {confirm.channel === "stable" ? "稳定版" : "测试版"}。
            {confirm.status === "published"
              ? "公开下载链接将失效，App 不再推荐该版本。"
              : "发布后，符合系统和渠道要求的 App 可以检查到此更新并下载 IPA。"}
          </p>
          {confirm.min_build !== "0" && confirm.status !== "published" && (
            <div className="mt-4">
              <Banner>
                Build 低于 {confirm.min_build}{" "}
                的客户端将提示必须更新。请确认安装包和安装途径已验证。
              </Banner>
            </div>
          )}
          <div className="mt-6 flex justify-end gap-2">
            <Button disabled={pending} onClick={() => setConfirm(null)}>
              取消
            </Button>
            <Button
              tone={confirm.status === "published" ? "danger" : "primary"}
              pending={pending}
              onClick={() => void changeStatus()}
            >
              {confirm.status === "published" ? "确认下架" : "确认发布"}
            </Button>
          </div>
        </Dialog>
      )}
    </div>
  );
}
function UploadDialog({
  release,
  onClose,
  onDone,
}: {
  release?: Release;
  onClose: () => void;
  onDone: () => Promise<void>;
}) {
  const [file, setFile] = useState<File | null>(null),
    [pending, setPending] = useState(false),
    [progress, setProgress] = useState(0),
    [error, setError] = useState("");
  const request = useRef<XMLHttpRequest | null>(null);
  useEffect(() => () => request.current?.abort(), []);
  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!file) return;
    if (
      !file.name.toLowerCase().endsWith(".ipa") ||
      file.size > 512 * 1024 * 1024
    ) {
      setError("请选择不超过 512 MiB 的 IPA 文件");
      return;
    }
    const form = new FormData(e.currentTarget);
    form.set("file", file);
    setError("");
    setPending(true);
    setProgress(0);
    try {
      await new Promise<void>((resolve, reject) => {
        const xhr = new XMLHttpRequest();
        request.current = xhr;
        xhr.open(
          "POST",
          release
            ? `/api/admin/releases/${release.id}/file`
            : "/api/admin/releases",
        );
        xhr.timeout = 15 * 60 * 1000;
        xhr.setRequestHeader(
          "x-carvista-csrf",
          sessionStorage.getItem("carvista_csrf") || "",
        );
        xhr.upload.onprogress = (event) => {
          if (event.lengthComputable)
            setProgress(Math.round((event.loaded / event.total) * 100));
        };
        xhr.onload = () => {
          let body: { detail?: string } = {};
          try {
            body = JSON.parse(xhr.responseText);
          } catch {}
          if (xhr.status >= 200 && xhr.status < 300) resolve();
          else reject(new Error(body.detail || `上传失败（${xhr.status}）`));
        };
        xhr.onerror = () => reject(new Error("网络连接中断，请重试"));
        xhr.ontimeout = () => reject(new Error("上传超时，请检查网络后重试"));
        xhr.onabort = () => reject(new Error("上传已取消"));
        xhr.send(form);
      });
      await onDone();
    } catch (e) {
      setError(e instanceof Error ? e.message : "上传失败");
    } finally {
      setPending(false);
    }
  }
  return (
    <Dialog
      title={release ? "替换安装包" : "上传 App 新版本"}
      onClose={() => {
        if (!pending) onClose();
      }}
    >
      <form onSubmit={(e) => void submit(e)} className="space-y-5">
        <Field
          label="IPA 安装包"
          detail={
            release
              ? "最多 512 MiB。替换后版本、Build 和最低系统要求会按新包重新读取。"
              : "最多 512 MiB。版本、Build 和最低系统要求从包内自动读取。"
          }
        >
          <input
            required
            disabled={pending}
            type="file"
            accept=".ipa"
            className={controlClass}
            onChange={(e) => setFile(e.target.files?.[0] || null)}
          />
        </Field>
        {file && (
          <p className="flex items-center gap-2 text-xs text-[var(--muted)]">
            <FileArchive size={16} />
            {file.name} · {formatBytes(file.size)}
          </p>
        )}
        <div className="grid grid-cols-2 gap-4">
          <Field label="发布渠道">
            <select
              disabled={pending}
              name="channel"
              defaultValue={release?.channel ?? "stable"}
              className={controlClass}
            >
              <option value="stable">稳定版</option>
              <option value="beta">测试版</option>
            </select>
          </Field>
          <Field label="最低支持 Build" detail="0 表示不要求强制更新">
            <input
              disabled={pending}
              name="min_build"
              defaultValue={release?.min_build ?? "0"}
              required
              pattern="[0-9]+(\.[0-9]+){0,2}"
              className={controlClass}
            />
          </Field>
        </div>
        <Field label="更新说明" detail="选填">
          <textarea
            disabled={pending}
            name="notes"
            maxLength={10000}
            rows={5}
            className={controlClass}
            defaultValue={release?.notes}
            placeholder="介绍新功能、修复和安装注意事项…"
          />
        </Field>
        {error && <Banner>{error}</Banner>}
        {pending && (
          <div role="status">
            <div className="mb-2 flex justify-between text-xs text-[var(--muted)]">
              <span>{progress === 100 ? "正在校验安装包…" : "正在上传…"}</span>
              <span>{progress}%</span>
            </div>
            <progress
              className="h-2 w-full accent-[var(--accent)]"
              value={progress}
              max={100}
            />
          </div>
        )}
        <div className="flex justify-end gap-2">
          <Button disabled={pending} onClick={onClose}>
            取消
          </Button>
          <Button
            type="submit"
            tone="primary"
            pending={pending}
            disabled={!file}
          >
            <UploadCloud />
            {release ? "替换安装包" : "保存为草稿"}
          </Button>
        </div>
      </form>
    </Dialog>
  );
}
