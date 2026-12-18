"use client";

import { FormEvent, useEffect, useState } from "react";
import { useToast } from "../../../components/shell";
import {
  PageHeader,
  Badge,
  Banner,
  Button,
  controlClass,
  Dialog,
  Empty,
  Field,
  Panel,
  Skeleton,
} from "../../../components/ui";
import { api, ApiError } from "../../../lib/api";

type Category = {
  id: string;
  title: string;
  kind: string;
  sort_order: number;
  hidden: number;
  published: number;
  parent_id: string | null;
  count: number;
  author?: string;
  owner_id?: string;
  owner_published?: number;
  unpublished: number;
};

export default function CategoriesPage() {
  const notify = useToast();
  const [pending, setPending] = useState(false);
  const [items, setItems] = useState<Category[] | null>(null);
  const [error, setError] = useState("");
  const [dragId, setDragId] = useState<string | null>(null);
  const [expanded, setExpanded] = useState<string[]>([]);
  const [adding, setAdding] = useState<Category | null>(null);
  const [editing, setEditing] = useState<Category | null>(null);

  async function load() {
    setError("");
    try {
      const body = await api<{ items: Category[] }>("/api/admin/categories");
      setItems(body.items);
      window.dispatchEvent(new Event("carvista:categories-changed"));
    } catch (caught) {
      setError(caught instanceof ApiError ? caught.message : "分类加载失败");
    }
  }

  useEffect(() => {
    void load();
  }, []);

  async function reorder(targetId: string) {
    if (!items || !dragId || dragId === targetId || pending) return;
    const reordered = items.filter((item) => item.parent_id === null);
    const from = reordered.findIndex(item => item.id === dragId), to = reordered.findIndex(item => item.id === targetId);
    if (from < 0 || to < 0) return;
    reordered.splice(to, 0, reordered.splice(from, 1)[0]);
    setDragId(null);
    setPending(true);
    try {
      await api("/api/admin/categories/reorder", { method: "POST", body: JSON.stringify({ parent_id: null, ids: reordered.map(item => item.id) }) });
      await load();
      notify("分类顺序已保存");
    } catch (caught) { notify(caught instanceof Error ? caught.message : "排序失败", "bad"); await load(); }
    finally { setPending(false); }
  }

  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (pending) return;
    if (!editing) return;
    const form = new FormData(event.currentTarget);
    setPending(true);
    try {
      await api(`/api/admin/categories/${editing.id}`, {
        method: "PATCH",
        body: JSON.stringify({
          title: form.get("title"),
          sort_order: Number(form.get("sort_order")),
          hidden: form.get("hidden"),
          published: form.get("published"),
        }),
      });
      setEditing(null);
      notify("分类已保存");
      await load();
    } catch (caught) {
      notify(caught instanceof Error ? caught.message : "保存失败", "bad");
    } finally {
      setPending(false);
    }
  }

  async function addChild(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!adding || pending) return;
    const form = new FormData(event.currentTarget);
    setPending(true);
    try {
      const result = await api<{ parent_id: string }>("/api/admin/categories", {
        method: "POST",
        body: JSON.stringify({ parent_id: adding.id, title: form.get("title") }),
      });
      setExpanded((current) => [...new Set([...current, adding.id, result.parent_id])]);
      setAdding(null);
      await load();
      notify("子分类已创建");
    } catch (caught) {
      notify(caught instanceof Error ? caught.message : "创建失败", "bad");
    } finally {
      setPending(false);
    }
  }

  async function removeChild(item: Category) {
    if (pending || !window.confirm(`确定删除「${item.title}」及其 ${item.count} 张壁纸？`)) return;
    setPending(true);
    try {
      await api(`/api/admin/categories/${encodeURIComponent(item.id)}`, { method: "DELETE" });
      await load();
      notify("子分类已删除");
    } catch (caught) {
      notify(caught instanceof Error ? caught.message : "删除失败", "bad");
    } finally {
      setPending(false);
    }
  }

  async function toggleChildPublication(item: Category) {
    if (pending) return;
    setPending(true);
    try {
      await api("/api/admin/categories/" + encodeURIComponent(item.id), {
        method: "PATCH",
        body: JSON.stringify({
          title: item.title,
          sort_order: item.sort_order,
          hidden: item.hidden,
          published: item.published ? 0 : 1,
        }),
      });
      await load();
      notify(item.published ? "子分类已下架" : "子分类已上架");
    } catch (caught) {
      notify(caught instanceof Error ? caught.message : "操作失败", "bad");
    } finally {
      setPending(false);
    }
  }

  function visibleRows(parentId: string | null = null, depth = 0): { item: Category; depth: number }[] {
    return (items ?? []).filter((item) => item.parent_id === parentId).flatMap((item) => [
      { item, depth },
      ...(expanded.includes(item.id) ? visibleRows(item.id, depth + 1) : []),
    ]);
  }

  return (
    <div className="space-y-4">
      <div className="flex items-center justify-between">
        <PageHeader
          eyebrow="COLLECTIONS"
          title="图库分类"
          description="拖动分类调整显示顺序。"
        />
      </div>
      {error ? <Banner>{error}</Banner> : null}
      {!items && !error ? (
        <Skeleton className="h-40" />
      ) : !items ? null : items.length === 0 ? (
        <Empty title="还没有分类" />
      ) : (
        <Panel className="overflow-x-auto">
          <table className="w-full min-w-[720px] text-left text-sm">
            <thead className="text-[var(--muted)]">
              <tr>
                {["名称", "类型", "顺序", "壁纸", "显示", "上架", ""].map(
                  (head) => (
                    <th key={head} className="px-4 py-3 font-medium">
                      {head}
                    </th>
                  ),
                )}
              </tr>
            </thead>
            <tbody>
              {visibleRows().map(({ item, depth }) => {
                const hasChildren = items.some((child) => child.parent_id === item.id);
                const isDefault = depth === 1 && ["默认", "默认系列"].includes(item.title) && !item.owner_id;
                const expandable = hasChildren || isDefault || (depth === 0 && item.kind === "series");
                return (
                <tr key={item.id} draggable={!pending && item.parent_id === null}
                  onDragStart={(event) => { setDragId(item.id); event.dataTransfer.effectAllowed = "move"; event.dataTransfer.setData("text/plain", item.id); }}
                  onDragEnd={() => setDragId(null)}
                  onDragOver={(event) => { if (dragId && !item.parent_id) event.preventDefault(); }}
                  onDrop={(event) => { if (!item.parent_id) { event.preventDefault(); void reorder(item.id); } }}
                  className="border-t border-[var(--line)]">
                  <td className="px-4 py-3" style={{ paddingLeft: 16 + depth * 22 }}>
                    {expandable && (
                      <button type="button" aria-label={expanded.includes(item.id) ? "收起 " + item.title : "展开 " + item.title}
                        aria-expanded={expanded.includes(item.id)} className="mr-2"
                        onClick={() => setExpanded((current) => current.includes(item.id)
                          ? current.filter((id) => id !== item.id)
                          : [...current, item.id])}>
                        {expanded.includes(item.id) ? "▾" : "▸"}
                      </button>
                    )}
                    {depth > 0
                      ? <a className="underline" href={`/gallery?collection=${encodeURIComponent(item.id)}`}>{item.title}</a>
                      : <span>{item.title}</span>}
                    {item.author && <div className="text-xs text-[var(--muted)]" title={item.owner_id}>{item.author}</div>}
                  </td>
                  <td className="px-4 py-3">{item.kind}</td>
                  <td className="px-4 py-3">{item.sort_order}</td>
                  <td className="px-4 py-3">
                    {item.count}
                    {item.author && item.unpublished > 0 && <div className="text-xs text-[var(--muted)]">{item.unpublished} 张未上架</div>}
                  </td>
                  <td className="px-4 py-3"><Badge>{item.hidden ? "隐藏" : "显示"}</Badge></td>
                  <td className="px-4 py-3">
                    <Badge tone={item.published && item.owner_published !== 0 && (!item.author || item.count > item.unpublished) ? "ok" : "default"}>
                      {!item.published ? "下架" : item.owner_published === 0 ? "作者未上架"
                        : item.author && item.count === item.unpublished ? "无已上架壁纸" : "上架"}
                    </Badge>
                  </td>
                  <td className="space-x-2 whitespace-nowrap px-4 py-3 text-right">
                    {isDefault && <Button onClick={() => setAdding(item)}>新增子分类</Button>}
                    <Button onClick={() => setEditing(item)}>编辑</Button>
                    {item.parent_id && <Button onClick={() => void toggleChildPublication(item)}>{item.published ? "下架" : "上架"}</Button>}
                    {item.parent_id && !isDefault && <Button onClick={() => void removeChild(item)}>删除</Button>}
                  </td>
                </tr>
                );
              })}
            </tbody>
          </table>
        </Panel>
      )}
      {adding && (
        <Dialog title={`在「${adding.title}」下新增子分类`} onClose={() => { if (!pending) setAdding(null); }}>
          <form className="space-y-3" onSubmit={(event) => void addChild(event)}>
            <Field label="系列名称"><input name="title" className={controlClass} required maxLength={60} /></Field>
            <Button tone="primary" type="submit" pending={pending}>创建</Button>
          </form>
        </Dialog>
      )}
      {editing ? (
        <Dialog
          title="编辑分类"
          onClose={() => {
            if (!pending) setEditing(null);
          }}
        >
          <form className="space-y-3" onSubmit={(event) => void save(event)}>
            <Field label="名称">
              <input
                name="title"
                className={controlClass}
                defaultValue={editing.title}
                required
                maxLength={60}
              />
            </Field>
            <Field label="顺序">
              <input
                name="sort_order"
                className={controlClass}
                type="number"
                min={0}
                defaultValue={editing.sort_order}
                required
              />
            </Field>
            <FlagFields
              hidden={String(editing.hidden)}
              published={String(editing.published)}
            />
            <Button tone="primary" type="submit" pending={pending}>
              保存
            </Button>
          </form>
        </Dialog>
      ) : null}
    </div>
  );
}

function FlagFields({
  hidden,
  published,
}: {
  hidden: string;
  published: string;
}) {
  return (
    <div className="grid grid-cols-2 gap-3">
      <Field label="显示">
        <select name="hidden" className={controlClass} defaultValue={hidden}>
          <option value="0">显示</option>
          <option value="1">隐藏</option>
        </select>
      </Field>
      <Field label="上架">
        <select
          name="published"
          className={controlClass}
          defaultValue={published}
        >
          <option value="1">上架</option>
          <option value="0">下架</option>
        </select>
      </Field>
    </div>
  );
}
