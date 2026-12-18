"use client";

import { useEffect, useState } from "react";
import {
  Drawer,
  PageHeader,
  Badge,
  Banner,
  Button,
  Empty,
  Pager,
  Panel,
  Skeleton,
} from "../../../components/ui";
import { useConfirm, useToast } from "../../../components/shell";
import { api, ApiError } from "../../../lib/api";
import { formatTime, Page } from "../../../lib/format";

type Group = { message: string; count: number; devices: number; last: string };
type Failure = {
  id: string;
  internal_name: string;
  type: string;
  message: string;
  target: string;
  at: string;
};
type Report = {
  id: string;
  internal_name: string;
  summary: string | null;
  created_at: string;
  bytes: number | null;
};

export default function DiagnosticsPage() {
  const confirm = useConfirm();
  const notify = useToast();
  const [clearing, setClearing] = useState(false);
  const [groups, setGroups] = useState<Group[] | null>(null);
  const [failures, setFailures] = useState<Page<Failure> | null>(null);
  const [reports, setReports] = useState<Page<Report> | null>(null);
  const [failurePage, setFailurePage] = useState(1);
  const [reportPage, setReportPage] = useState(1);
  const [error, setError] = useState("");
  const [body, setBody] = useState("");
  const [failureError, setFailureError] = useState("");
  const [reportError, setReportError] = useState("");
  const [refresh, setRefresh] = useState(0);
  const [reportLoading, setReportLoading] = useState(false);

  useEffect(() => {
    setError("");
    void api<{ items: Group[] }>("/api/admin/diagnostics/groups")
      .then((result) => setGroups(result.items))
      .catch((caught: unknown) =>
        setError(caught instanceof ApiError ? caught.message : "诊断加载失败"),
      );
  }, [refresh]);

  useEffect(() => {
    setFailureError("");
    void api<Page<Failure>>(
      `/api/admin/diagnostics/failures?page=${failurePage}&page_size=20`,
    )
      .then(setFailures)
      .catch((e) =>
        setFailureError(e instanceof Error ? e.message : "失败明细加载失败"),
      );
  }, [failurePage, refresh]);

  useEffect(() => {
    setReportError("");
    void api<Page<Report>>(`/api/admin/reports?page=${reportPage}&page_size=20`)
      .then(setReports)
      .catch((e) =>
        setReportError(e instanceof Error ? e.message : "报告加载失败"),
      );
  }, [reportPage, refresh]);

  async function clear(kind: "failures" | "reports") {
    if (clearing) return;
    const label = kind === "failures" ? "全部扫描、替换和恢复失败记录" : "全部诊断报告及报告文件";
    if (!(await confirm(`确定清除${label}？`))) return;
    setClearing(true);
    try {
      const result = await api<{ deleted: number; failed?: number }>(kind === "failures" ? "/api/admin/diagnostics/failures" : "/api/admin/reports", { method: "DELETE" });
      notify(result.failed ? `已清除 ${result.deleted} 条，${result.failed} 条未能清除` : `已清除 ${result.deleted} 条`, result.failed ? "bad" : "ok");
      setBody(""); setFailurePage(1); setReportPage(1); setRefresh(value => value + 1);
    } catch (caught) { notify(caught instanceof Error ? caught.message : "清除失败", "bad"); }
    finally { setClearing(false); }
  }

  async function openReport(id: string) {
    setReportLoading(true);
    setReportError("");
    try {
      const report = await api<{ missing: boolean; body: unknown }>(
        `/api/admin/reports/${id}`,
      );
      setBody(
        report.missing
          ? "报告文件已丢失。"
          : JSON.stringify(report.body, null, 2),
      );
    } catch (e) {
      setReportError(e instanceof Error ? e.message : "无法读取报告");
    } finally {
      setReportLoading(false);
    }
  }

  return (
    <div className="space-y-4">
      <PageHeader
        eyebrow="DIAGNOSTICS"
        title="诊断中心"
        description="聚合异常、查看操作明细，定位设备兼容性问题。"
        actions={
          <Button onClick={() => setRefresh((v) => v + 1)}>刷新数据</Button>
        }
      />
      {error ? <Banner>{error}</Banner> : null}
      <Panel className="p-5">
        <h2 className="font-medium">失败聚合</h2>
        {!groups && !error ? (
          <Skeleton className="mt-3 h-24" />
        ) : !groups ? null : groups.length === 0 ? (
          <div className="mt-3">
            <Empty title="没有扫描、替换或恢复失败" />
          </div>
        ) : (
          <div className="mt-3 space-y-2 text-sm">
            {groups.map((item) => (
              <div
                key={item.message}
                className="flex flex-wrap justify-between gap-2 border-b border-[var(--line)] py-2"
              >
                <span>{item.message}</span>
                <span className="text-[var(--muted)]">
                  {item.count} 次 · {item.devices} 台 · {formatTime(item.last)}
                </span>
              </div>
            ))}
          </div>
        )}
      </Panel>
      <div className="grid gap-4 xl:grid-cols-2">
        <Panel className="space-y-3 p-5">
          <div className="flex items-center justify-between"><h2 className="font-medium">失败明细</h2><Button tone="danger" disabled={clearing || !failures?.total} onClick={() => void clear("failures")}>清除</Button></div>
          {failureError && (
            <Banner>
              {failureError}{" "}
              <button
                className="underline"
                onClick={() => setRefresh((v) => v + 1)}
              >
                重试
              </button>
            </Banner>
          )}
          {!failures && !failureError ? (
            <Skeleton className="h-24" />
          ) : !failures ? null : failures.items.length === 0 ? (
            <Empty title="没有失败事件" />
          ) : (
            failures.items.map((item) => (
              <div
                key={item.id}
                className="border-b border-[var(--line)] pb-2 text-sm"
              >
                <p>{item.message}</p>
                <p className="text-[var(--muted)]">
                  {item.internal_name} · {item.type}
                  {item.target ? ` · ${item.target}` : ""} ·{" "}
                  {formatTime(item.at)}
                </p>
              </div>
            ))
          )}
          {failures ? (
            <Pager
              page={failures.page}
              total={failures.total}
              pageSize={failures.page_size}
              onPage={setFailurePage}
            />
          ) : null}
        </Panel>
        <Panel className="space-y-3 p-5">
          <div className="flex items-center justify-between"><h2 className="font-medium">诊断报告</h2><Button tone="danger" disabled={clearing || !reports?.total} onClick={() => void clear("reports")}>清除</Button></div>
          {reportError && (
            <Banner>
              {reportError}{" "}
              <button
                className="underline"
                onClick={() => setRefresh((v) => v + 1)}
              >
                重试
              </button>
            </Banner>
          )}
          {!reports && !reportError ? (
            <Skeleton className="h-24" />
          ) : !reports ? null : reports.items.length === 0 ? (
            <Empty title="没有诊断报告" />
          ) : (
            reports.items.map((item) => (
              <Button
                key={item.id}
                disabled={reportLoading}
                className="!block h-auto w-full min-w-0 whitespace-normal break-words text-left"
                onClick={() => void openReport(item.id)}
              >
                <span className="block whitespace-normal break-words">{item.summary || "诊断报告"}</span>
                <span className="block text-xs text-[var(--muted)]">
                  {item.internal_name} · {formatTime(item.created_at)}
                </span>
              </Button>
            ))
          )}
          {reports ? (
            <Pager
              page={reports.page}
              total={reports.total}
              pageSize={reports.page_size}
              onPage={setReportPage}
            />
          ) : null}
        </Panel>
      </div>
      {body ? (
        <Drawer title="诊断报告" onClose={() => setBody("")}>
          <p className="mb-4 text-xs text-[var(--muted)]">
            用于排查设备问题的原始报告内容
          </p>
          <pre className="whitespace-pre-wrap break-all rounded-lg bg-[var(--hover)] p-4 text-xs leading-relaxed">
            {body}
          </pre>
        </Drawer>
      ) : null}
    </div>
  );
}
