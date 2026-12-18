"use client";

import Link from "next/link";
import { useEffect, useState } from "react";
import { useParams } from "next/navigation";
import {
  PageHeader,
  Badge,
  Drawer,
  Banner,
  Button,
  controlClass,
  Empty,
  Pager,
  Panel,
  Skeleton,
} from "../../../../components/ui";
import { api, ApiError } from "../../../../lib/api";
import { formatBytes, formatTime, Page } from "../../../../lib/format";

type Profile = {
  id: string;
  install_id: string;
  internal_name: string;
  device_model: string | null;
  ios_version: string | null;
  system_label: string;
  ios_build: string;
  app_version: string | null;
  apply_status: string;
  first_seen: string;
  last_seen: string;
  work_count: number;
  report_count: number;
  share_count: number;
  failure_count: number;
};

const tabs = ["作品", "报告", "事件", "精选", "点赞"] as const;

export default function UserDetailPage() {
  const params = useParams<{ deviceId: string }>();
  const deviceId = params.deviceId;
  const [profile, setProfile] = useState<Profile | null>(null);
  const [error, setError] = useState("");
  const [tab, setTab] = useState<(typeof tabs)[number]>("作品");

  useEffect(() => {
    void api<Profile>(`/api/admin/users/${deviceId}`)
      .then(setProfile)
      .catch((caught: unknown) =>
        setError(caught instanceof ApiError ? caught.message : "用户不存在"),
      );
  }, [deviceId]);

  return (
    <div className="space-y-4">
      <Link className="text-sm text-[var(--muted)]" href="/users">
        返回用户列表
      </Link>
      {error ? <Banner>{error}</Banner> : null}
      {!profile && !error ? <Skeleton className="h-28" /> : null}
      {profile ? (
        <Panel className="grid gap-2 p-5 text-sm md:grid-cols-2">
          <PageHeader
            title={profile.internal_name}
            description="设备详情与操作记录"
          />
          <p>安装 ID {profile.install_id}</p>
          <p>
            机型 {profile.device_model || "—"} · 系统{" "}
            {profile.system_label || profile.ios_version || "—"}{" "}
            {profile.ios_build ? `（${profile.ios_build}）` : ""} · App{" "}
            {profile.app_version || "—"}
          </p>
          <p>
            替换 {profile.apply_status} · 作品 {profile.work_count} · 报告{" "}
            {profile.report_count} · 精选 {profile.share_count} · 失败{" "}
            {profile.failure_count}
          </p>
          <p>
            首次 {formatTime(profile.first_seen)} · 最近{" "}
            {formatTime(profile.last_seen)}
          </p>
        </Panel>
      ) : null}
      <div className="flex flex-wrap gap-2">
        {tabs.map((item) => (
          <Button
            key={item}
            tone={tab === item ? "primary" : "default"}
            onClick={() => setTab(item)}
          >
            {item}
          </Button>
        ))}
      </div>
      {profile ? (
        <UserTab key={`${deviceId}-${tab}`} deviceId={deviceId} tab={tab} />
      ) : null}
    </div>
  );
}

function UserTab({
  deviceId,
  tab,
}: {
  deviceId: string;
  tab: (typeof tabs)[number];
}) {
  const [page, setPage] = useState(1);
  const [rows, setRows] = useState<Page<Record<string, unknown>> | null>(null);
  const [error, setError] = useState("");
  const [type, setType] = useState("");
  const [ok, setOk] = useState("");
  const [report, setReport] = useState<string>("");

  useEffect(() => {
    setPage(1);
    setRows(null);
  }, [tab, type, ok]);

  useEffect(() => {
    setRows(null);
    setError("");
    const path =
      tab === "作品"
        ? "works"
        : tab === "报告"
          ? "reports"
          : tab === "事件"
            ? `events?type=${encodeURIComponent(type)}&ok=${encodeURIComponent(ok)}&`
            : tab === "精选"
              ? "shares"
              : "likes";
    const joiner = path.includes("?") ? "" : "?";
    void api<Page<Record<string, unknown>>>(
      `/api/admin/users/${deviceId}/${path}${joiner}page=${page}&page_size=10`,
    )
      .then(setRows)
      .catch((caught: unknown) =>
        setError(caught instanceof ApiError ? caught.message : "加载失败"),
      );
  }, [deviceId, tab, page, type, ok]);

  async function openReport(reportId: string) {
    try {
      const body = await api<{ missing: boolean; body: unknown }>(
        `/api/admin/users/${deviceId}/reports/${reportId}`,
      );
      setReport(
        body.missing ? "报告文件已丢失。" : JSON.stringify(body.body, null, 2),
      );
    } catch (e) {
      setError(e instanceof Error ? e.message : "报告读取失败");
    }
  }

  return (
    <div className="space-y-3">
      {tab === "事件" ? (
        <div className="flex gap-2">
          <input
            className={`${controlClass} max-w-xs`}
            placeholder="事件类型"
            value={type}
            onChange={(event) => setType(event.target.value)}
          />
          <select
            className={`${controlClass} w-auto`}
            value={ok}
            onChange={(event) => setOk(event.target.value)}
          >
            <option value="">全部结果</option>
            <option value="1">成功</option>
            <option value="0">失败</option>
            <option value="null">未记录</option>
          </select>
        </div>
      ) : null}
      {error ? <Banner>{error}</Banner> : null}
      {!rows && !error ? (
        <Skeleton className="h-32" />
      ) : !rows ? null : rows.items.length === 0 ? (
        <Empty title="这一栏没有记录" />
      ) : (
        <Panel className="space-y-3 p-4">
          {rows.items.map((item) => (
            <RecordRow
              key={String(item.id)}
              item={item}
              tab={tab}
              onReport={openReport}
            />
          ))}
          <Pager
            page={rows.page}
            total={rows.total}
            pageSize={rows.page_size}
            onPage={setPage}
          />
        </Panel>
      )}
      {report ? (
        <Drawer title="诊断报告" onClose={() => setReport("")}>
          <pre className="overflow-auto text-xs">{report}</pre>
        </Drawer>
      ) : null}
    </div>
  );
}

function RecordRow({
  item,
  tab,
  onReport,
}: {
  item: Record<string, unknown>;
  tab: (typeof tabs)[number];
  onReport: (id: string) => void;
}) {
  if (tab === "作品") {
    return (
      <div className="flex gap-3 border-b border-[var(--line)] pb-3">
        <img
          alt=""
          className="h-16 w-24 object-contain"
          src={String(item.preview_url)}
        />
        <div className="text-sm">
          <p>
            {String(item.width ?? "?")}×{String(item.height ?? "?")} ·{" "}
            {String(item.mode || "未标注")} ·{" "}
            {String(item.source || "未知来源")}
          </p>
          <p className="text-[var(--muted)]">
            {formatTime(String(item.created_at))}
            {item.source_asset_id
              ? ` · 来源 ${String(item.source_asset_id)}`
              : ""}
          </p>
          {item.original_url ? (
            <a className="text-sm" href={String(item.original_url)}>
              下载原图
            </a>
          ) : null}
        </div>
      </div>
    );
  }
  if (tab === "报告") {
    return (
      <button
        className="block w-full border-b border-[var(--line)] pb-3 text-left text-sm"
        type="button"
        onClick={() => onReport(String(item.id))}
      >
        <p>{String(item.summary || "诊断报告")}</p>
        <p className="text-[var(--muted)]">
          {formatTime(String(item.created_at))} ·{" "}
          {String(item.app_version || "—")} ·{" "}
          {formatBytes(typeof item.bytes === "number" ? item.bytes : null)}
        </p>
      </button>
    );
  }
  if (tab === "事件") {
    return (
      <div className="border-b border-[var(--line)] pb-3 text-sm">
        <p>
          {String(item.type)} ·{" "}
          {item.ok === 1 ? "成功" : item.ok === 0 ? "失败" : "未记录"} ·{" "}
          {formatTime(String(item.at))}
        </p>
        <pre className="mt-1 overflow-auto text-xs text-[var(--muted)]">
          {JSON.stringify(item.payload, null, 2)}
        </pre>
      </div>
    );
  }
  return (
    <div className="border-b border-[var(--line)] pb-3 text-sm">
      <p>
        {String(item.title)} · {Number(item.published) ? "已上架" : "未上架"} ·{" "}
        {String(item.likes)} 赞
      </p>
      <p className="text-[var(--muted)]">
        {formatTime(String(item.created_at))}
      </p>
    </div>
  );
}
