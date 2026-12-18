"use client";

import {
  Grid2X2,
  List,
  Search,
  Upload,
  FolderUp,
  Check,
  X,
} from "lucide-react";
import { Badge, PageHeader } from "../../../components/ui";
import { FormEvent, Suspense, useEffect, useMemo, useState } from "react";
import { useSearchParams } from "next/navigation";
import { useConfirm, useToast } from "../../../components/shell";
import {
  Banner,
  Button,
  controlClass,
  Drawer,
  Dialog,
  Empty,
  Field,
  Panel,
  Skeleton,
} from "../../../components/ui";
import { api, ApiError } from "../../../lib/api";
import { formatBytes, formatTime } from "../../../lib/format";

type Asset = {
  id: string;
  title: string;
  sort_order: number;
  published: number;
  width: number | null;
  height: number | null;
  bytes: number | null;
  created_at: string;
  preview_url: string;
  original_url: string;
};

type Group = { id: string; title: string; count: number; cover: string };
type Gallery = {
  collection: { id: string; title: string };
  parent: { id: string; title: string } | null;
  can_folders: boolean;
  groups: Group[];
  items: Asset[];
};

type Job = {
  id: string;
  label: string;
  status: "uploading" | "done" | "failed";
  note: string;
  retry?: { files: { file: File; path: string }[]; mode: "files" | "folders" };
};

export default function GalleryRoute() {
  return (
    <Suspense fallback={<Skeleton className="h-40" />}>
      <GalleryPage />
    </Suspense>
  );
}

function GalleryPage() {
  const params = useSearchParams();
  const collection = params.get("collection") || "builtin";
  const notify = useToast();
  const confirm = useConfirm();
  const [data, setData] = useState<Gallery | null>(null);
  const [error, setError] = useState("");
  const [query, setQuery] = useState("");
  const [filter, setFilter] = useState("all");
  const [sort, setSort] = useState("order");
  const [view, setView] = useState<"grid" | "list">("grid");
  const [selected, setSelected] = useState<string[]>([]);
  const [active, setActive] = useState<Asset | null>(null);
  const [jobs, setJobs] = useState<Job[]>([]);
  const [dragging, setDragging] = useState(false);
  const [dragOrder, setDragOrder] = useState<{ kind: "group" | "asset"; id: string } | null>(null);
  const [renaming, setRenaming] = useState<Group | null>(null);
  const [renamePending, setRenamePending] = useState(false);
  const [batchPending, setBatchPending] = useState(false);
  useEffect(() => {
    try {
      if (localStorage.getItem("carvista_gallery_view") === "list")
        setView("list");
    } catch {}
  }, []);
  useEffect(() => {
    try {
      localStorage.setItem("carvista_gallery_view", view);
    } catch {}
  }, [view]);

  async function load() {
    setError("");
    try {
      const body = await api<Gallery>(
        `/api/admin/assets?collection=${encodeURIComponent(collection)}`,
      );
      setData(body);
      setSelected((current) =>
        current.filter((id) => body.items.some((item) => item.id === id)),
      );
    } catch (caught) {
      setData(null);
      setError(caught instanceof ApiError ? caught.message : "图库加载失败");
    }
  }

  useEffect(() => {
    void load();
  }, [collection]);

  const visible = useMemo(() => {
    const items = (data?.items ?? []).filter((item) => {
      if (
        query &&
        !item.title.toLowerCase().includes(query.trim().toLowerCase())
      )
        return false;
      if (filter === "on") return item.published === 1;
      if (filter === "off") return item.published === 0;
      return true;
    });
    const sorted = [...items];
    if (sort === "title")
      sorted.sort((a, b) => a.title.localeCompare(b.title, "zh"));
    if (sort === "new")
      sorted.sort((a, b) => b.created_at.localeCompare(a.created_at));
    if (sort === "bytes")
      sorted.sort((a, b) => (b.bytes ?? 0) - (a.bytes ?? 0));
    return sorted;
  }, [data, query, filter, sort]);

  async function reorder(kind: "group" | "asset", target: string) {
    if (!data || !dragOrder || dragOrder.kind !== kind || dragOrder.id === target || batchPending) return;
    if (kind === "asset" && (sort !== "order" || query || filter !== "all")) return;
    const rows = kind === "group" ? data.groups : data.items;
    const ids = rows.map(item => item.id);
    const from = ids.indexOf(dragOrder.id), to = ids.indexOf(target);
    if (from < 0 || to < 0) return;
    ids.splice(to, 0, ids.splice(from, 1)[0]);
    setDragOrder(null);
    setBatchPending(true);
    try {
      await api(kind === "group" ? "/api/admin/categories/reorder" : "/api/admin/assets/reorder", {
        method: "POST", body: JSON.stringify(kind === "group" ? { parent_id: collection, ids } : { collection, ids }),
      });
      await load();
      notify("顺序已保存");
    } catch (caught) { notify(caught instanceof Error ? caught.message : "排序失败", "bad"); await load(); }
    finally { setBatchPending(false); }
  }
  function dragProps(kind: "group" | "asset", id: string) {
    const enabled = !batchPending && (kind === "group" || (sort === "order" && !query && filter === "all"));
    return {
      draggable: enabled,
      onDragStart: (event: React.DragEvent) => { if (!enabled) return; event.stopPropagation(); event.dataTransfer.effectAllowed = "move"; event.dataTransfer.setData("text/plain", id); setDragOrder({ kind, id }); },
      onDragEnd: (event: React.DragEvent) => { event.stopPropagation(); setDragOrder(null); },
      onDragOver: (event: React.DragEvent) => { if (dragOrder?.kind === kind) { event.preventDefault(); event.stopPropagation(); } },
      onDrop: (event: React.DragEvent) => { if (dragOrder?.kind === kind) { event.preventDefault(); event.stopPropagation(); void reorder(kind, id); } },
    };
  }

  async function renameSeries(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!renaming || renamePending) return;
    const title = String(new FormData(event.currentTarget).get("title") || "").trim();
    setRenamePending(true);
    try {
      await api(`/api/admin/categories/${encodeURIComponent(renaming.id)}/name`, { method: "PATCH", body: JSON.stringify({ title }) });
      setRenaming(null);
      await load();
      window.dispatchEvent(new Event("carvista:categories-changed"));
      notify("系列名称已更新");
    } catch (caught) { notify(caught instanceof Error ? caught.message : "重命名失败", "bad"); }
    finally { setRenamePending(false); }
  }

  function toggle(id: string) {
    setSelected((current) =>
      current.includes(id)
        ? current.filter((item) => item !== id)
        : [...current, id],
    );
  }

  async function runSelected(action: "publish" | "unpublish" | "delete") {
    const rows = (data?.items ?? []).filter((item) =>
      selected.includes(item.id),
    );
    if (rows.length === 0) return;
    if (
      action === "delete" &&
      !(await confirm(`删除选中的 ${rows.length} 张壁纸？`))
    )
      return;
    if (batchPending) return;
    setBatchPending(true);
    const failedIds: string[] = [];
    let failed = 0;
    for (const row of rows) {
      try {
        if (action === "delete")
          await api(`/api/admin/assets/${row.id}`, { method: "DELETE" });
        else
          await api(`/api/admin/assets/${row.id}`, {
            method: "PATCH",
            body: JSON.stringify({
              title: row.title,
              published: action === "publish",
            }),
          });
      } catch {
        failed += 1;
        failedIds.push(row.id);
      }
    }
    notify(
      failed ? `完成，${failed} 张失败` : "已更新选中壁纸",
      failed ? "bad" : "ok",
    );
    setActive(null);
    setSelected(failedIds);
    await load();
    setBatchPending(false);
  }

  async function move(direction: "up" | "down") {
    const id = selected.length === 1 ? selected[0] : active?.id;
    if (!id) return;
    try {
      await api(`/api/admin/assets/${id}/move`, {
        method: "POST",
        body: JSON.stringify({ direction }),
      });
      setSort("order");
      await load();
    } catch (caught) {
      notify(caught instanceof Error ? caught.message : "移动失败", "bad");
    }
  }

  async function upload(
    files: { file: File; path: string }[],
    mode: "files" | "folders",
  ) {
    const accepted = files.filter((item) =>
      /\.(jpe?g|png)$/i.test(item.file.name),
    );
    if (accepted.length === 0) {
      notify("只接受 JPEG 或 PNG", "bad");
      return;
    }
    for (let index = 0; index < accepted.length; index += 40) {
      const chunk = accepted.slice(index, index + 40);
      const id = `${Date.now()}-${index}`;
      setJobs((current) => [
        ...current,
        {
          id,
          label: `${chunk.length} 张`,
          status: "uploading",
          note: "正在上传",
        },
      ]);
      const form = new FormData();
      form.set("collection", collection);
      form.set("mode", mode);
      for (const item of chunk) {
        form.append("files", item.file);
        form.append("paths", item.path);
      }
      try {
        const result = await api<{
          added: number;
          skipped: number;
          failed: number;
        }>("/api/admin/assets/batch", { method: "POST", body: form });
        setJobs((current) =>
          current.map((job) =>
            job.id === id
              ? {
                  ...job,
                  status: result.failed ? "failed" : "done",
                  retry: result.failed ? { files: chunk, mode } : undefined,
                  note: `新增 ${result.added}，跳过 ${result.skipped}，失败 ${result.failed}`,
                }
              : job,
          ),
        );
      } catch (caught) {
        setJobs((current) =>
          current.map((job) =>
            job.id === id
              ? {
                  ...job,
                  status: "failed",
                  retry: { files: chunk, mode },
                  note: caught instanceof Error ? caught.message : "上传失败",
                }
              : job,
          ),
        );
      }
    }
    await load();
  }

  async function onDrop(event: React.DragEvent) {
    if (!event.dataTransfer.types.includes("Files")) return;
    event.preventDefault();
    setDragging(false);
    const dropped = await filesFromDrop(event.dataTransfer);
    await upload(
      dropped,
      dropped.some((item) => item.path.includes("/")) && data?.can_folders
        ? "folders"
        : "files",
    );
  }

  return (
    <div
      className="space-y-4"
      onDragOver={(event) => {
        if (!event.dataTransfer.types.includes("Files")) return;
        event.preventDefault();
        setDragging(true);
      }}
      onDragLeave={() => setDragging(false)}
      onDrop={(event) => void onDrop(event)}
    >
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <p className="mb-1 text-[11px] font-semibold tracking-[.16em] text-[var(--muted)]">
            CONTENT LIBRARY
          </p>
          <h1>{data?.collection.title ?? "壁纸图库"}</h1>
          <p className="mt-2 text-sm text-[var(--muted)]">
            整理、预览和发布你的壁纸资源。
          </p>
          {data?.parent ? (
            <a
              className="text-sm text-[var(--muted)]"
              href={`/gallery?collection=${data.parent.id}`}
            >
              返回 {data.parent.title}
            </a>
          ) : null}
        </div>
        <div className="flex flex-wrap gap-2">
          <label className="cv-button cv-button-primary relative cursor-pointer">
            <Upload size={16} />
            上传图片
            <input
              className="absolute inset-0 w-full cursor-pointer opacity-0"
              aria-label="上传图片"
              type="file"
              accept="image/jpeg,image/png"
              multiple
              onChange={(event) => {
                const files = [...(event.target.files ?? [])].map((file) => ({
                  file,
                  path: file.name,
                }));
                event.target.value = "";
                void upload(files, "files");
              }}
            />
          </label>
          {data?.can_folders ? (
            <label className="cv-button cv-button-default relative cursor-pointer">
              <FolderUp size={16} />
              上传文件夹
              <input
                className="absolute inset-0 w-full cursor-pointer opacity-0"
                aria-label="上传文件夹"
                type="file"
                accept="image/jpeg,image/png"
                multiple
                ref={(node) => node?.setAttribute("webkitdirectory", "")}
                onChange={(event) => {
                  const files = [...(event.target.files ?? [])].map((file) => ({
                    file,
                    path: file.webkitRelativePath || file.name,
                  }));
                  event.target.value = "";
                  void upload(files, "folders");
                }}
              />
            </label>
          ) : null}
        </div>
      </div>
      {dragging ? (
        <Banner tone="ok">
          松开即可上传。一次最多 40 张，超出部分会自动分批。
        </Banner>
      ) : null}
      {error ? <Banner>{error}</Banner> : null}
      <div className="cv-toolbar">
        <Search size={16} className="text-[var(--muted)]" />
        <input
          aria-label="搜索壁纸名称"
          className={`${controlClass} max-w-xs`}
          placeholder="搜索名称"
          value={query}
          onChange={(event) => setQuery(event.target.value)}
        />
        <select
          aria-label="上架状态"
          className={`${controlClass} !w-auto`}
          value={filter}
          onChange={(event) => setFilter(event.target.value)}
        >
          <option value="all">全部状态</option>
          <option value="on">已上架</option>
          <option value="off">未上架</option>
        </select>
        <select
          aria-label="排序方式"
          className={`${controlClass} !w-auto`}
          value={sort}
          onChange={(event) => setSort(event.target.value)}
        >
          <option value="order">按顺序</option>
          <option value="title">按名称</option>
          <option value="new">按时间</option>
          <option value="bytes">按大小</option>
        </select>
        <div className="cv-segment ml-auto">
          <button
            aria-pressed={view === "grid"}
            onClick={() => setView("grid")}
          >
            <Grid2X2 size={15} />
            网格
          </button>
          <button
            aria-pressed={view === "list"}
            onClick={() => setView("list")}
          >
            <List size={15} />
            列表
          </button>
        </div>
        <Button
          disabled={!visible.length || batchPending}
          onClick={() =>
            setSelected(
              visible.every((i) => selected.includes(i.id))
                ? []
                : visible.map((i) => i.id),
            )
          }
        >
          选择当前结果
        </Button>
      </div>
      {selected.length > 0 ? (
        <div className="sticky top-20 z-[5] flex flex-wrap items-center gap-2 rounded-xl border border-[var(--accent)] bg-[var(--panel)] p-3 shadow-[var(--shadow)]">
          <span className="mr-2 text-xs font-medium">
            已选 {selected.length} 张
          </span>
          <Button
            disabled={batchPending}
            tone="primary"
            onClick={() => void runSelected("publish")}
          >
            上架所选
          </Button>
          <Button
            disabled={batchPending}
            onClick={() => void runSelected("unpublish")}
          >
            下架所选
          </Button>
          <Button
            disabled={batchPending || selected.length !== 1}
            onClick={() => void move("up")}
          >
            上移
          </Button>
          <Button
            disabled={batchPending || selected.length !== 1}
            onClick={() => void move("down")}
          >
            下移
          </Button>
          <Button
            pending={batchPending}
            tone="danger"
            onClick={() => void runSelected("delete")}
          >
            删除所选
          </Button>
          <Button
            tone="ghost"
            disabled={batchPending}
            onClick={() => setSelected([])}
          >
            取消选择
          </Button>
        </div>
      ) : null}
      {jobs.length > 0 ? (
        <Panel className="space-y-2 p-4">
          <h2 className="text-sm font-medium">上传队列</h2>
          {jobs.map((job) => (
            <div
              key={job.id}
              className="flex flex-wrap items-center justify-between gap-2 text-sm text-[var(--muted)]"
            >
              <span>
                <Badge
                  tone={
                    job.status === "failed"
                      ? "bad"
                      : job.status === "done"
                        ? "ok"
                        : "default"
                  }
                >
                  {job.status === "failed"
                    ? "需要处理"
                    : job.status === "done"
                      ? "已完成"
                      : "上传中"}
                </Badge>{" "}
                {job.label} · {job.note}
              </span>
              {job.retry && (
                <Button
                  onClick={() => {
                    const retry = job.retry!;
                    setJobs((current) =>
                      current.filter((item) => item.id !== job.id),
                    );
                    void upload(retry.files, retry.mode);
                  }}
                >
                  重试此批次
                </Button>
              )}
            </div>
          ))}
        </Panel>
      ) : null}
      {data && (data.groups.length > 1 || data.items.length > 1) && <p className="text-xs text-[var(--muted)]">拖动系列或壁纸调整顺序。壁纸排序请先选择“按顺序”并清除筛选。</p>}
      {data?.groups.length ? (
        <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
          {data.groups.map((group) => (
            <div
              key={group.id}
              {...dragProps("group", group.id)}
              className="rounded-xl bg-[var(--panel)] p-3 shadow-[var(--shadow)]"
            >
              <a href={`/gallery?collection=${encodeURIComponent(group.id)}`} className="block">
              {group.cover ? (
                <img
                  alt=""
                  className="mb-2 h-28 w-full rounded-md object-cover"
                  src={`/api/admin/assets/${group.cover}/preview`}
                />
              ) : (
                <div className="mb-2 h-28 rounded-md bg-[var(--line)]" />
              )}
              <p className="font-medium">{group.title}</p>
              <p className="text-sm text-[var(--muted)]">{group.count} 张</p>
              </a>
              <Button className="mt-2" onClick={() => setRenaming(group)}>重命名</Button>
            </div>
          ))}
        </div>
      ) : null}
      {!data && !error ? (
        <div className="grid gap-3 sm:grid-cols-3 lg:grid-cols-5">
          {[0, 1, 2, 3, 4].map((item) => (
            <Skeleton key={item} className="h-48" />
          ))}
        </div>
      ) : null}
      {data && visible.length === 0 ? (
        <Empty
          title={
            query || filter !== "all"
              ? "没有符合条件的壁纸"
              : "这个分类还没有壁纸"
          }
          detail={
            query || filter !== "all"
              ? "尝试其他关键词，或清除筛选条件。"
              : "上传 JPEG 或 PNG，也可以将图片拖入此处。"
          }
          action={
            query || filter !== "all" ? (
              <Button
                onClick={() => {
                  setQuery("");
                  setFilter("all");
                }}
              >
                清除筛选
              </Button>
            ) : undefined
          }
        />
      ) : null}
      {view === "grid" ? (
        <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4 xl:grid-cols-5">
          {visible.map((item) => (
            <Panel
              key={item.id}
              {...dragProps("asset", item.id)}
              className={`overflow-hidden transition-shadow ${selected.includes(item.id) ? "ring-2 ring-[var(--accent)]" : "hover:shadow-sm"}`}
            >
              <button
                className="block w-full"
                onClick={() => setActive(item)}
                type="button"
              >
                <img
                  alt={item.title}
                  loading="lazy"
                  className="aspect-[4/3] w-full object-contain bg-[var(--hover)]"
                  src={item.preview_url}
                />
              </button>
              <div className="flex items-start gap-2 p-3">
                <input
                  aria-label={`选择 ${item.title}`}
                  type="checkbox"
                  checked={selected.includes(item.id)}
                  onChange={() => toggle(item.id)}
                />
                <div className="min-w-0">
                  <p className="truncate text-sm font-medium">{item.title}</p>
                  <button type="button" className="text-xs text-[var(--accent)]" onClick={() => setActive(item)}>重命名</button>
                  <p className="text-xs text-[var(--muted)]">
                    <Badge tone={item.published ? "ok" : "default"}>
                      {item.published ? "已上架" : "未上架"}
                    </Badge>{" "}
                    · {item.width ?? "?"}×{item.height ?? "?"}
                  </p>
                </div>
              </div>
            </Panel>
          ))}
        </div>
      ) : (
        <Panel className="overflow-x-auto">
          <table className="w-full min-w-[760px] text-left text-sm">
            <thead>
              <tr>
                {[
                  "选择",
                  "预览",
                  "名称",
                  "状态",
                  "尺寸",
                  "大小",
                  "创建时间",
                ].map((h) => (
                  <th key={h} className="px-3 py-3">
                    {h}
                  </th>
                ))}
              </tr>
            </thead>
            <tbody>
              {visible.map((item) => (
                <tr key={item.id} {...dragProps("asset", item.id)} className="border-t border-[var(--line)]">
                  <td className="px-3 py-2">
                    <input
                      aria-label={`选择 ${item.title}`}
                      type="checkbox"
                      checked={selected.includes(item.id)}
                      onChange={() => toggle(item.id)}
                    />
                  </td>
                  <td className="px-3 py-2">
                    <img
                      alt=""
                      className="h-12 w-16 object-contain"
                      src={item.preview_url}
                    />
                  </td>
                  <td className="px-3 py-2">
                    <button type="button" onClick={() => setActive(item)}>
                      {item.title}
                    </button>
                  </td>
                  <td className="px-3 py-2">
                    {item.published ? "已上架" : "未上架"}
                  </td>
                  <td className="px-3 py-2">
                    {item.width ?? "?"}×{item.height ?? "?"}
                  </td>
                  <td className="px-3 py-2">{formatBytes(item.bytes)}</td>
                  <td className="px-3 py-2">{formatTime(item.created_at)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </Panel>
      )}
      {renaming && <Dialog title="重命名系列" onClose={() => { if (!renamePending) setRenaming(null); }}>
        <form className="space-y-4" onSubmit={(event) => void renameSeries(event)}>
          <Field label="系列名称"><input name="title" className={controlClass} defaultValue={renaming.title} required maxLength={60} autoFocus /></Field>
          <Button type="submit" tone="primary" pending={renamePending}>保存</Button>
        </form>
      </Dialog>}
      {active ? (
        <AssetDrawer
          asset={active}
          onClose={() => setActive(null)}
          onChanged={load}
        />
      ) : null}
    </div>
  );
}

function AssetDrawer({
  asset,
  onClose,
  onChanged,
}: {
  asset: Asset;
  onClose: () => void;
  onChanged: () => Promise<void>;
}) {
  const notify = useToast();
  const [pending, setPending] = useState(false);
  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (pending) return;
    const form = new FormData(event.currentTarget);
    setPending(true);
    try {
      await api(`/api/admin/assets/${asset.id}`, {
        method: "PATCH",
        body: JSON.stringify({
          title: form.get("title"),
          published: form.get("published") === "1",
        }),
      });
      const file = form.get("file");
      if (file instanceof File && file.size > 0) {
        const upload = new FormData();
        upload.set("file", file);
        await api(`/api/admin/assets/${asset.id}/replace`, {
          method: "POST",
          body: upload,
        });
      }
      notify("壁纸已保存");
      await onChanged();
      onClose();
    } catch (caught) {
      notify(caught instanceof Error ? caught.message : "保存失败", "bad");
    } finally {
      setPending(false);
    }
  }
  return (
    <Drawer
      title="壁纸详情"
      onClose={() => {
        if (!pending) onClose();
      }}
    >
      <img
        alt={asset.title}
        className="mb-4 max-h-80 w-full object-contain"
        src={asset.original_url}
      />
      <form className="space-y-3" onSubmit={(event) => void save(event)}>
        <Field label="名称">
          <input
            name="title"
            className={controlClass}
            defaultValue={asset.title}
            required
            maxLength={60}
          />
        </Field>
        <Field label="上架">
          <select
            name="published"
            className={controlClass}
            defaultValue={String(asset.published)}
          >
            <option value="1">上架</option>
            <option value="0">下架</option>
          </select>
        </Field>
        <Field label="替换图片">
          <input
            name="file"
            className={controlClass}
            type="file"
            accept="image/jpeg,image/png"
          />
        </Field>
        <dl className="grid grid-cols-2 gap-2 text-sm text-[var(--muted)]">
          <div>
            尺寸 {asset.width ?? "?"}×{asset.height ?? "?"}
          </div>
          <div>大小 {formatBytes(asset.bytes)}</div>
          <div>创建 {formatTime(asset.created_at)}</div>
          <div>顺序 {asset.sort_order}</div>
        </dl>
        <div className="flex gap-2">
          <Button tone="primary" pending={pending} type="submit">
            保存修改
          </Button>
          <a
            className="rounded-md border border-[var(--line)] px-3 py-1.5 text-sm"
            href={asset.original_url}
          >
            查看原图
          </a>
        </div>
      </form>
    </Drawer>
  );
}

async function filesFromDrop(
  transfer: DataTransfer,
): Promise<{ file: File; path: string }[]> {
  const entries = [...transfer.items]
    .map((item) => item.webkitGetAsEntry?.())
    .filter((entry): entry is FileSystemEntry => Boolean(entry));
  if (entries.length === 0)
    return [...transfer.files].map((file) => ({ file, path: file.name }));
  const found = [];
  for (const entry of entries) found.push(...(await readEntry(entry, "")));
  return found;
}

function readEntry(
  entry: FileSystemEntry,
  prefix: string,
): Promise<{ file: File; path: string }[]> {
  if (entry.isFile) {
    return new Promise((resolve) => {
      (entry as FileSystemFileEntry).file((file) =>
        resolve([{ file, path: `${prefix}${file.name}` }]),
      );
    });
  }
  const reader = (entry as FileSystemDirectoryEntry).createReader();
  return new Promise((resolve) => {
    const gathered: FileSystemEntry[] = [];
    const read = () =>
      reader.readEntries((batch) => {
        if (batch.length === 0) {
          void Promise.all(
            gathered.map((child) =>
              readEntry(child, `${prefix}${entry.name}/`),
            ),
          ).then((groups) => resolve(groups.flat()));
          return;
        }
        gathered.push(...batch);
        read();
      });
    read();
  });
}
