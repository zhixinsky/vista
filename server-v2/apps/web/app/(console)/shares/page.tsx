"use client";

import { FormEvent, useEffect, useRef, useState } from "react";
import { useConfirm, useToast } from "../../../components/shell";
import {
  PageHeader,
  Badge,
  Banner,
  Button,
  controlClass,
  Dialog,
  Drawer,
  Empty,
  Field,
  Pager,
  Panel,
  Skeleton,
} from "../../../components/ui";
import { api, ApiError } from "../../../lib/api";
import { formatTime, Page } from "../../../lib/format";

type Share = {
  id: string;
  title: string;
  description: string;
  author: string;
  width: number | null;
  height: number | null;
  created_at: string;
  published: number;
  pinned: boolean;
  internal_name: string;
  likes: number;
  comments: number;
  preview_url: string;
  original_url: string;
};

type ShareComment = { id: string; body: string; created_at: string; internal_name: string };

export default function SharesPage() {
  const notify = useToast();
  const confirm = useConfirm();
  const [pending, setPending] = useState(false);
  const [page, setPage] = useState(1);
  const [sort, setSort] = useState<"likes" | "comments" | "latest">("likes");
  const [data, setData] = useState<Page<Share> | null>(null);
  const [error, setError] = useState("");
  const requestID = useRef(0);
  const [commentsFor, setCommentsFor] = useState<Share | null>(null);
  const [commentPage, setCommentPage] = useState(1);
  const [comments, setComments] = useState<Page<ShareComment> | null>(null);
  const [commentError, setCommentError] = useState("");
  const [commentPending, setCommentPending] = useState(false);
  const [editing, setEditing] = useState<Share | null>(null);

  async function load(next = page) {
    const id = ++requestID.current;
    setError("");
    try {
      const result = await api<Page<Share>>(`/api/admin/shares?page=${next}&page_size=20&sort=${sort}`);
      if (id === requestID.current) setData(result);
    } catch (caught) {
      if (id === requestID.current) setError(caught instanceof ApiError ? caught.message : "精选加载失败");
    }
  }

  useEffect(() => {
    void load(page);
  }, [page, sort]);

  useEffect(() => {
    if (!commentsFor) return;
    let cancelled = false;
    setComments(null);
    setCommentError("");
    void api<Page<ShareComment>>(`/api/admin/shares/${encodeURIComponent(commentsFor.id)}/comments?page=${commentPage}&page_size=20`)
      .then(result => { if (!cancelled) setComments(result); })
      .catch(caught => { if (!cancelled) setCommentError(caught instanceof Error ? caught.message : "评论加载失败"); });
    return () => { cancelled = true; };
  }, [commentsFor?.id, commentPage]);

  async function deleteComment(comment: ShareComment) {
    if (!commentsFor || commentPending || !(await confirm("删除这条评论？"))) return;
    setCommentPending(true);
    try {
      await api(`/api/admin/shares/${encodeURIComponent(commentsFor.id)}/comments/${encodeURIComponent(comment.id)}`, { method: "DELETE" });
      const next = comments?.items.length === 1 && commentPage > 1 ? commentPage - 1 : commentPage;
      if (next !== commentPage) setCommentPage(next);
      else setComments(await api<Page<ShareComment>>(`/api/admin/shares/${encodeURIComponent(commentsFor.id)}/comments?page=${next}&page_size=20`));
      await load();
      notify("评论已删除");
    } catch (caught) { notify(caught instanceof Error ? caught.message : "删除失败", "bad"); }
    finally { setCommentPending(false); }
  }

  async function pin(item: Share) {
    if (pending) return;
    setPending(true);
    try {
      await api(`/api/admin/shares/${item.id}/pin`, { method: "POST", body: JSON.stringify({ pinned: !item.pinned }) });
      notify(item.pinned ? "已取消置顶" : "已置顶");
      await load();
    } catch (caught) { notify(caught instanceof Error ? caught.message : "操作失败", "bad"); }
    finally { setPending(false); }
  }

  async function publish(item: Share) {
    if (pending) return;
    setPending(true);
    try {
      await api(`/api/admin/shares/${item.id}/publish`, {
        method: "POST",
        body: JSON.stringify({ published: item.published !== 1 }),
      });
      notify(item.published === 1 ? "已下架" : "已上架");
      await load();
    } catch (caught) {
      notify(caught instanceof Error ? caught.message : "操作失败", "bad");
    } finally {
      setPending(false);
    }
  }

  async function remove(item: Share) {
    if (pending) return;
    if (!(await confirm(`删除精选「${item.title}」？`))) return;
    setPending(true);
    try {
      await api(`/api/admin/shares/${item.id}`, { method: "DELETE" });
      notify("精选已删除");
      await load();
    } catch (caught) {
      notify(caught instanceof Error ? caught.message : "删除失败", "bad");
    } finally {
      setPending(false);
    }
  }

  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (pending) return;
    if (!editing) return;
    const form = new FormData(event.currentTarget);
    setPending(true);
    try {
      await api(`/api/admin/shares/${editing.id}/edit`, {
        method: "POST",
        body: JSON.stringify({
          title: form.get("title"),
          description: form.get("description"),
          likes: Number(form.get("likes")),
        }),
      });
      setEditing(null);
      notify("精选已保存");
      await load();
    } catch (caught) {
      notify(caught instanceof Error ? caught.message : "保存失败", "bad");
    } finally {
      setPending(false);
    }
  }

  return (
    <div className="space-y-4">
      <PageHeader
        eyebrow="CURATED CONTENT"
        title="精选分享"
        description="管理对外展示的精选内容与发布状态。"
      />
      <div className="cv-segment" role="group" aria-label="精选壁纸排序">
        {([ ["likes", "点赞最多"], ["comments", "评论最多"], ["latest", "最新上传"] ] as const).map(([value, label]) => (
          <button key={value} type="button" aria-pressed={sort === value} onClick={() => { setPage(1); setSort(value); }}>{label}</button>
        ))}
      </div>
      {error ? <Banner>{error}</Banner> : null}
      {!data && !error ? (
        <Skeleton className="h-40" />
      ) : !data ? null : data.items.length === 0 ? (
        <Empty title="还没有精选" />
      ) : (
        <div className="space-y-4">
          <div className="grid grid-cols-1 gap-3 sm:grid-cols-2 lg:grid-cols-4">
          {data.items.map((item) => (
            <Panel
              key={item.id}
              className="flex min-w-0 flex-col gap-3 p-3"
            >
              <div className="relative">
              <img
                loading="lazy"
                alt=""
                className="h-36 w-full rounded-md object-contain bg-[var(--hover)]"
                src={item.preview_url}
              />
              {item.pinned && <span className="absolute left-2 top-2 rounded-full bg-black/70 px-2 py-1 text-xs font-medium text-white">置顶</span>}
              </div>
              <div className="min-w-0 flex-1">
                <p className="font-medium">{item.title}</p>
                <p className="text-sm text-[var(--muted)]">
                  {item.author || "未署名"} · {item.internal_name} ·{" "}
                  {item.likes} 赞 · {item.comments} 评论 · {item.published ? "已上架" : "未上架"}
                </p>
                <p className="mt-1 text-sm">{item.description || "没有描述"}</p>
                <p className="mt-1 text-xs text-[var(--muted)]">
                  {item.width ?? "?"}×{item.height ?? "?"} ·{" "}
                  {formatTime(item.created_at)}
                </p>
              </div>
              <div className="flex flex-wrap items-start gap-2">
                <Button disabled={pending} onClick={() => void pin(item)}>{item.pinned ? "取消置顶" : "置顶"}</Button>
                <Button onClick={() => setEditing(item)}>编辑</Button>
                <Button onClick={() => { setCommentPage(1); setCommentsFor(item); }}>评论 ({item.comments})</Button>
                <Button onClick={() => void publish(item)}>
                  {item.published ? "下架" : "上架"}
                </Button>
                <a
                  className="rounded-md border border-[var(--line)] px-3 py-1.5 text-sm"
                  href={`${item.original_url}?download=1`}
                >
                  下载原图
                </a>
                <Button tone="danger" onClick={() => void remove(item)}>
                  删除
                </Button>
              </div>
            </Panel>
          ))}
          </div>
          <Pager
            page={data.page}
            total={data.total}
            pageSize={data.page_size}
            onPage={setPage}
          />
        </div>
      )}
      {commentsFor ? (
        <Drawer title={`评论 · ${commentsFor.title}`} onClose={() => { if (!commentPending) setCommentsFor(null); }}>
          {commentError ? <Banner>{commentError}</Banner> : !comments ? <Skeleton className="h-32" /> : comments.items.length === 0 ? <Empty title="暂无评论" /> : (
            <div className="space-y-3">
              {comments.items.map(comment => <div key={comment.id} className="rounded-lg border border-[var(--line)] p-3">
                <div className="flex items-center justify-between gap-3 text-xs text-[var(--muted)]"><span>{comment.internal_name} · {formatTime(comment.created_at)}</span><Button tone="danger" disabled={commentPending} onClick={() => void deleteComment(comment)}>删除</Button></div>
                <p className="mt-2 whitespace-pre-wrap break-words text-sm">{comment.body}</p>
              </div>)}
              <Pager page={comments.page} total={comments.total} pageSize={comments.page_size} onPage={setCommentPage} />
            </div>
          )}
        </Drawer>
      ) : null}
      {editing ? (
        <Dialog
          title="查看 / 修改描述"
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
            <Field label="描述">
              <textarea
                name="description"
                className={controlClass}
                defaultValue={editing.description}
                maxLength={200}
                rows={3}
              />
            </Field>
            <Field label="显示点赞">
              <input
                name="likes"
                className={controlClass}
                type="number"
                min={0}
                max={1000000000}
                defaultValue={editing.likes}
                required
              />
            </Field>
            <Button tone="primary" type="submit" pending={pending}>
              保存
            </Button>
          </form>
        </Dialog>
      ) : null}
    </div>
  );
}
