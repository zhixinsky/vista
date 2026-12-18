"use client";

import { useEffect, useState } from "react";
import {
  PageHeader,
  Badge,
  Banner,
  Empty,
  Pager,
  Panel,
  Skeleton,
  Button,
  Field,
  controlClass,
} from "../../../components/ui";
import { api, ApiError } from "../../../lib/api";
import { formatTime, Page } from "../../../lib/format";

type Work = {
  id: string;
  internal_name: string;
  width: number | null;
  height: number | null;
  mode: string | null;
  source: string | null;
  created_at: string;
  preview_url: string;
  original_url: string | null;
};

export default function WorksPage() {
  const [page, setPage] = useState(1);
  const [author, setAuthor] = useState("");
  const [dateFrom, setDateFrom] = useState("");
  const [dateTo, setDateTo] = useState("");
  const [filters, setFilters] = useState({ author: "", dateFrom: "", dateTo: "" });
  const [data, setData] = useState<Page<Work> | null>(null);
  const [error, setError] = useState("");

  useEffect(() => {
    const controller = new AbortController();
    setError("");
    setData(null);
    const params = new URLSearchParams({ page: String(page), page_size: "20" });
    if (filters.author) params.set("author", filters.author);
    if (filters.dateFrom) params.set("date_from", filters.dateFrom);
    if (filters.dateTo) params.set("date_to", filters.dateTo);
    void api<Page<Work>>(`/api/admin/works?${params}`, { signal: controller.signal })
      .then((result) => { if (!controller.signal.aborted) setData(result); })
      .catch((caught: unknown) => {
        if (!controller.signal.aborted) setError(caught instanceof ApiError ? caught.message : "作品加载失败");
      });
    return () => controller.abort();
  }, [page, filters]);

  return (
    <div className="space-y-4">
      <PageHeader
        eyebrow="USER CREATIONS"
        title="用户作品"
        description="浏览用户创作的壁纸与生成记录。"
      />
      <Panel className="p-4">
        <form className="flex flex-wrap items-end gap-3" onSubmit={(event) => {
          event.preventDefault();
          setPage(1);
          setFilters({ author: author.trim(), dateFrom, dateTo });
        }}>
          <Field label="作者"><input className={controlClass} value={author} onChange={(event) => setAuthor(event.target.value)} placeholder="输入作者编号" maxLength={100} /></Field>
          <Field label="开始日期"><input className={controlClass} type="date" value={dateFrom} max={dateTo || undefined} onChange={(event) => setDateFrom(event.target.value)} /></Field>
          <Field label="结束日期"><input className={controlClass} type="date" value={dateTo} min={dateFrom || undefined} onChange={(event) => setDateTo(event.target.value)} /></Field>
          <Button type="submit" tone="primary">搜索</Button>
          <Button type="button" onClick={() => { setAuthor(""); setDateFrom(""); setDateTo(""); setPage(1); setFilters({ author: "", dateFrom: "", dateTo: "" }); }}>重置</Button>
        </form>
      </Panel>
      {error ? <Banner>{error}</Banner> : null}
      {!data && !error ? (
        <div className="grid gap-3 sm:grid-cols-3 lg:grid-cols-4">
          {[0, 1, 2, 3].map((item) => (
            <Skeleton key={item} className="h-48" />
          ))}
        </div>
      ) : !data ? null : data.items.length === 0 ? (
        <Empty title={filters.author || filters.dateFrom || filters.dateTo ? "没有符合条件的作品" : "还没有作品"} />
      ) : (
        <>
          <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
            {data.items.map((item) => (
              <Panel key={item.id} className="overflow-hidden">
                <img
                  loading="lazy"
                  alt=""
                  className="aspect-[4/3] w-full object-contain bg-[var(--hover)]"
                  src={item.preview_url}
                />
                <div className="space-y-1 p-3 text-sm">
                  <p>{item.internal_name}</p>
                  <p className="text-[var(--muted)]">
                    {item.width ?? "?"}×{item.height ?? "?"} ·{" "}
                    {item.mode || "未标注"} · {item.source || "未知来源"}
                  </p>
                  <p className="text-[var(--muted)]">
                    {formatTime(item.created_at)}
                  </p>
                  {item.original_url ? (
                    <a href={item.original_url}>下载原图</a>
                  ) : null}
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
        </>
      )}
    </div>
  );
}
