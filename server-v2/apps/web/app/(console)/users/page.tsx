"use client";
import Link from "next/link";
import { useEffect, useState } from "react";
import {
  Activity,
  ArrowDownToLine,
  CheckCheck,
  RefreshCw,
  Search,
  SlidersHorizontal,
  Smartphone,
  Users,
  X,
} from "lucide-react";
import {
  Area,
  AreaChart,
  CartesianGrid,
  Cell,
  Pie,
  PieChart,
  ResponsiveContainer,
  Tooltip,
  XAxis,
  YAxis,
} from "recharts";
import {
  Badge,
  Banner,
  Button,
  controlClass,
  Empty,
  PageHeader,
  Pager,
  Panel,
  Skeleton,
  StatCard,
} from "../../../components/ui";
import { api } from "../../../lib/api";
import { formatTime } from "../../../lib/format";

type Bucket = { label: string; count: number };
type User = {
  id: string;
  internal_name: string;
  machine: string;
  device_model: string | null;
  ios_build: string;
  system_label: string;
  app_version: string | null;
  app_build: string;
  apply_status: string;
  work_count: number;
  failure_count: number;
  last_seen: string;
};
type Analytics = {
  total: number;
  new_devices: number;
  success_rate: number | null;
  page: number;
  page_size: number;
  machines: Bucket[];
  systems: Bucket[];
  apps: Bucket[];
  results: Bucket[];
  trend: {
    date: string;
    rate: number | null;
    success: number;
    failure: number;
    unknown: number;
  }[];
  items: User[];
};
const tooltipStyle = {
  background: "var(--panel)",
  border: "1px solid var(--line)",
  borderRadius: 10,
  color: "var(--ink)",
  fontSize: 12,
};
export default function UsersPage() {
  const [data, setData] = useState<Analytics | null>(null),
    [error, setError] = useState(""),
    [loading, setLoading] = useState(true),
    [reload, setReload] = useState(0);
  const [days, setDays] = useState("30"),
    [operation, setOperation] = useState("apply_result"),
    [q, setQ] = useState(""),
    [search, setSearch] = useState(""),
    [page, setPage] = useState(1);
  const [filters, setFilters] = useState({
    machine: "",
    system: "",
    app: "",
    status: "",
  });
  const [restored, setRestored] = useState(false);
  useEffect(() => {
    try {
      const saved = JSON.parse(
        sessionStorage.getItem("carvista_users_view") || "null",
      );
      if (saved) {
        setDays(saved.days || "30");
        setOperation(saved.operation || "apply_result");
        setQ(saved.q || "");
        setSearch(saved.q || "");
        setPage(saved.page || 1);
        setFilters(
          saved.filters || { machine: "", system: "", app: "", status: "" },
        );
      }
    } catch {}
    setRestored(true);
  }, []);
  useEffect(() => {
    if (restored)
      sessionStorage.setItem(
        "carvista_users_view",
        JSON.stringify({ days, operation, q: search, page, filters }),
      );
  }, [restored, days, operation, search, page, filters]);
  useEffect(() => {
    if (q === search) return;
    const timer = setTimeout(() => {
      setSearch(q);
      setPage(1);
    }, 300);
    return () => clearTimeout(timer);
  }, [q]);
  useEffect(() => {
    if (!restored) return;
    const controller = new AbortController();
    setLoading(true);
    setError("");
    setData(null);
    const params = new URLSearchParams({
      days,
      operation,
      q: search,
      page: String(page),
      ...filters,
    });
    api<Analytics>(`/api/admin/analytics/users?${params}`, {
      signal: controller.signal,
    })
      .then(setData)
      .catch((e) => {
        if (!controller.signal.aborted)
          setError(e instanceof Error ? e.message : "用户分析加载失败");
      })
      .finally(() => {
        if (!controller.signal.aborted) setLoading(false);
      });
    return () => controller.abort();
  }, [restored, days, operation, search, page, filters, reload]);
  function select(key: keyof typeof filters, value: string) {
    setPage(1);
    setFilters((f) => ({ ...f, [key]: f[key] === value ? "" : value }));
  }
  const operations = data?.results.reduce((sum, r) => sum + r.count, 0) || 0;
  return (
    <div className="space-y-5">
      <PageHeader
        eyebrow="AUDIENCE & INSIGHTS"
        title="用户分析"
        description="了解每一台设备，让每一次更新更有依据。"
        actions={
          <>
            <Button
              aria-label="刷新用户统计"
              onClick={() => setReload((v) => v + 1)}
              pending={loading}
            >
              <RefreshCw />
              刷新
            </Button>
            <select
              aria-label="统计时间范围"
              className={`${controlClass} !w-auto`}
              value={days}
              onChange={(e) => {
                setDays(e.target.value);
                setPage(1);
              }}
            >
              <option value="1">今天</option>
              <option value="7">近 7 天</option>
              <option value="30">近 30 天</option>
              <option value="90">近 90 天</option>
              <option value="0">全部时间</option>
            </select>
          </>
        }
      />
      {error && (
        <Banner>
          {error}{" "}
          <button
            className="ml-2 underline"
            onClick={() => setReload((v) => v + 1)}
          >
            重试
          </button>
        </Banner>
      )}
      {!data && loading ? (
        <div className="grid gap-4 md:grid-cols-4">
          {[0, 1, 2, 3].map((i) => (
            <Skeleton key={i} className="h-36" />
          ))}
        </div>
      ) : (
        data && (
          <>
            <div className="grid gap-4 sm:grid-cols-2 xl:grid-cols-4">
              <StatCard
                label="期间活跃设备"
                value={data.total.toLocaleString()}
                detail="按最近活跃时间 · 已应用筛选"
                icon={<Users size={17} />}
              />
              <StatCard
                label="期间新增设备"
                value={data.new_devices.toLocaleString()}
                detail="所选设备中的首次登记数量"
                icon={<Smartphone size={17} />}
              />
              <StatCard
                label="操作成功率"
                value={
                  data.success_rate === null
                    ? "—"
                    : `${(data.success_rate * 100).toFixed(1)}%`
                }
                detail="成功 /（成功 + 失败），不含未知"
                icon={<CheckCheck size={17} />}
              />
              <StatCard
                label="操作事件"
                value={operations.toLocaleString()}
                detail="所选时间内的操作记录"
                icon={<Activity size={17} />}
              />
            </div>
            <div className="flex flex-wrap items-center justify-between gap-3">
              <p className="text-xs text-[var(--muted)]">
                上海时区 · 按设备最近上报的信息分组 · 点击分类筛选明细
              </p>
              <select
                className={`${controlClass} !w-auto`}
                aria-label="成功率操作类型"
                value={operation}
                onChange={(e) => {
                  setOperation(e.target.value);
                  setPage(1);
                }}
              >
                <option value="apply_result">壁纸替换</option>
                <option value="scan_result">缓存扫描</option>
                <option value="restore_result">备份恢复</option>
              </select>
            </div>
            <div className="grid gap-4 lg:grid-cols-3">
              <Distribution
                title="机型分布"
                subtitle="按硬件型号识别设备"
                rows={data.machines}
                total={data.total}
                selected={filters.machine}
                onSelect={(v) => select("machine", v)}
              />
              <Distribution
                title="系统版本"
                subtitle="精确区分 Beta、RC 与正式版"
                rows={data.systems}
                total={data.total}
                selected={filters.system}
                onSelect={(v) => select("system", v)}
              />
              <Panel className="p-5">
                <h2 className="font-semibold">操作结果</h2>
                <p className="mt-1 text-xs text-[var(--muted)]">
                  所选操作 · 按事件次数统计
                </p>
                {operations ? (
                  <>
                    <div className="relative h-44">
                      <ResponsiveContainer width="100%" height="100%">
                        <PieChart>
                          <Pie
                            data={data.results}
                            dataKey="count"
                            nameKey="label"
                            innerRadius={52}
                            outerRadius={69}
                            paddingAngle={3}
                            stroke="none"
                          >
                            {data.results.map((r) => (
                              <Cell
                                key={r.label}
                                fill={
                                  r.label === "成功"
                                    ? "var(--ok)"
                                    : r.label === "失败"
                                      ? "var(--danger)"
                                      : "var(--muted)"
                                }
                              />
                            ))}
                          </Pie>
                          <Tooltip contentStyle={tooltipStyle} />
                        </PieChart>
                      </ResponsiveContainer>
                      <div className="pointer-events-none absolute inset-0 flex flex-col items-center justify-center">
                        <strong className="text-2xl tabular-nums">
                          {data.success_rate === null
                            ? "—"
                            : `${(data.success_rate * 100).toFixed(1)}%`}
                        </strong>
                        <span className="text-[10px] text-[var(--muted)]">
                          成功率
                        </span>
                      </div>
                    </div>
                    <div className="flex justify-around gap-3">
                      {["成功", "失败", "未知"].map((label) => (
                        <div key={label} className="text-center">
                          <Badge
                            tone={
                              label === "成功"
                                ? "ok"
                                : label === "失败"
                                  ? "bad"
                                  : "default"
                            }
                          >
                            {label}
                          </Badge>
                          <p className="mt-2 text-sm font-semibold tabular-nums">
                            {data.results.find((r) => r.label === label)
                              ?.count || 0}
                          </p>
                        </div>
                      ))}
                    </div>
                  </>
                ) : (
                  <div className="py-8">
                    <Empty
                      title="暂无操作记录"
                      detail="设备完成操作并上报后展示。"
                    />
                  </div>
                )}
              </Panel>
            </div>
            <div className="grid gap-4 xl:grid-cols-[2fr_1fr]">
              <Panel className="min-w-0 p-5">
                <div className="mb-5 flex justify-between">
                  <div>
                    <h2 className="font-semibold">成功率趋势</h2>
                    <p className="mt-1 text-xs text-[var(--muted)]">
                      每日操作结果 · 无有效结果时不计算成功率
                    </p>
                  </div>
                  <Badge tone="ok">按日</Badge>
                </div>
                {data.trend.length ? (
                  <div className="cv-chart h-48">
                    <ResponsiveContainer width="100%" height="100%">
                      <AreaChart
                        data={data.trend}
                        margin={{ left: -20, right: 10, top: 10, bottom: 0 }}
                      >
                        <CartesianGrid
                          vertical={false}
                          stroke="var(--line)"
                          strokeDasharray="3 3"
                        />
                        <XAxis
                          dataKey="date"
                          axisLine={false}
                          tickLine={false}
                          tickFormatter={(v) => String(v).slice(5)}
                          minTickGap={30}
                        />
                        <YAxis
                          domain={[0, 100]}
                          axisLine={false}
                          tickLine={false}
                          tickFormatter={(v) => `${v}%`}
                        />
                        <Tooltip
                          contentStyle={tooltipStyle}
                          formatter={(v) => [
                            `${Number(v).toFixed(1)}%`,
                            "成功率",
                          ]}
                        />
                        <Area
                          type="monotone"
                          dataKey="rate"
                          stroke="var(--accent)"
                          fill="var(--soft)"
                          strokeWidth={2}
                          connectNulls={false}
                        />
                      </AreaChart>
                    </ResponsiveContainer>
                  </div>
                ) : (
                  <Empty
                    title="暂无趋势数据"
                    detail="当前时间范围内没有操作事件。"
                  />
                )}
              </Panel>
              <Distribution
                title="App 版本分布"
                subtitle="查看已安装版本的覆盖情况"
                rows={data.apps}
                total={data.total}
                selected={filters.app}
                onSelect={(v) => select("app", v)}
              />
            </div>
          </>
        )
      )}
      <Panel className="overflow-hidden">
        <div className="flex flex-wrap items-center justify-between gap-3 border-b border-[var(--line)] p-5">
          <div>
            <h2 className="font-semibold">
              设备明细{" "}
              <span className="ml-2 text-xs font-normal text-[var(--muted)]">
                {data?.total ?? "—"} 台
              </span>
            </h2>
            <p className="mt-1 text-xs text-[var(--muted)]">
              最近操作状态与历史失败次数分别展示
            </p>
          </div>
          <div className="flex flex-wrap gap-2">
            <div className="relative">
              <Search
                className="absolute left-3 top-3 text-[var(--muted)]"
                size={15}
              />
              <input
                aria-label="搜索设备"
                className={`${controlClass} !pl-9`}
                placeholder="搜索设备名或硬件型号…"
                value={q}
                onChange={(e) => setQ(e.target.value)}
              />
            </div>
            <select
              aria-label="最近操作状态"
              className={`${controlClass} !w-auto`}
              value={filters.status}
              onChange={(e) => {
                setPage(1);
                setFilters((f) => ({ ...f, status: e.target.value }));
              }}
            >
              <option value="">全部状态</option>
              {["成功", "失败", "未知", "未尝试"].map((s) => (
                <option key={s}>{s}</option>
              ))}
            </select>
          </div>
        </div>
        {Object.values(filters).some(Boolean) && (
          <div className="flex flex-wrap items-center gap-2 border-b border-[var(--line)] px-5 py-3">
            <SlidersHorizontal size={14} className="text-[var(--muted)]" />
            {Object.entries(filters)
              .filter(([, v]) => v)
              .map(([k, v]) => (
                <button
                  key={k}
                  onClick={() => select(k as keyof typeof filters, v)}
                  className="cv-badge cv-badge-accent"
                >
                  {v}
                  <X size={12} />
                </button>
              ))}
            <button
              className="ml-2 text-xs text-[var(--muted)]"
              onClick={() => {
                setFilters({ machine: "", system: "", app: "", status: "" });
                setQ("");
                setPage(1);
              }}
            >
              清除筛选
            </button>
          </div>
        )}
        {loading ? (
          <div className="p-5">
            <Skeleton className="h-48" />
          </div>
        ) : data?.items.length ? (
          <>
            <div className="overflow-x-auto">
              <table className="w-full min-w-[900px] text-left text-sm">
                <thead>
                  <tr>
                    {[
                      "设备",
                      "系统版本",
                      "App 版本",
                      "最近操作",
                      "作品 / 历史失败",
                      "最近活跃",
                    ].map((h) => (
                      <th key={h} className="px-5 py-3">
                        {h}
                      </th>
                    ))}
                  </tr>
                </thead>
                <tbody>
                  {data.items.map((u) => (
                    <tr key={u.id} className="border-t border-[var(--line)]">
                      <td className="px-5 py-4">
                        <Link href={`/users/${u.id}`} className="font-medium">
                          {u.internal_name}
                        </Link>
                        <p className="mt-1 text-xs text-[var(--muted)]">
                          {u.machine}
                        </p>
                      </td>
                      <td className="px-5 py-4">
                        <span className="text-[13px]">
                          iOS {u.system_label}
                        </span>
                        <p className="mt-1 text-[11px] text-[var(--muted)]">
                          {u.ios_build
                            ? `Build ${u.ios_build}`
                            : "尚未上报系统 Build"}
                        </p>
                      </td>
                      <td className="px-5 py-4 text-xs">
                        {u.app_version || "未知版本"}
                      </td>
                      <td className="px-5 py-4">
                        <Badge
                          tone={
                            u.apply_status === "成功"
                              ? "ok"
                              : u.apply_status === "失败"
                                ? "bad"
                                : "default"
                          }
                        >
                          {u.apply_status}
                        </Badge>
                      </td>
                      <td className="px-5 py-4 tabular-nums">
                        {u.work_count}
                        <span className="mx-2 text-[var(--muted)]">/</span>
                        <span
                          className={
                            u.failure_count
                              ? "text-[var(--danger)]"
                              : "text-[var(--muted)]"
                          }
                        >
                          {u.failure_count}
                        </span>
                      </td>
                      <td className="px-5 py-4 text-xs text-[var(--muted)]">
                        {formatTime(u.last_seen)}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            <div className="border-t border-[var(--line)] px-5 py-2">
              <Pager
                page={data.page}
                total={data.total}
                pageSize={data.page_size}
                onPage={setPage}
              />
            </div>
          </>
        ) : (
          <div className="p-5">
            <Empty
              title={error ? "设备数据暂不可用" : "没有符合条件的设备"}
              detail={error ? "请重试加载。" : "试试扩大时间范围或清除筛选。"}
            />
          </div>
        )}
      </Panel>
    </div>
  );
}
function Distribution({
  title,
  subtitle,
  rows,
  total,
  selected,
  onSelect,
}: {
  title: string;
  subtitle: string;
  rows: Bucket[];
  total: number;
  selected: string;
  onSelect: (v: string) => void;
}) {
  const [expanded, setExpanded] = useState(false);
  return (
    <Panel className="min-w-0 p-5">
      <div className="flex justify-between gap-2">
        <h2 className="font-semibold">{title}</h2>
        <span className="text-xs text-[var(--muted)]">{rows.length} 类</span>
      </div>
      <p className="mt-1 text-xs text-[var(--muted)]">{subtitle}</p>
      <div className="mt-5 max-h-64 space-y-4 overflow-y-auto">
        {rows.length ? (
          (expanded ? rows : rows.slice(0, 5)).map((r) => (
            <button
              key={r.label}
              className={`block w-full rounded-md text-left ${selected === r.label ? "ring-2 ring-[var(--accent)] ring-offset-4 ring-offset-[var(--panel)]" : ""}`}
              onClick={() => onSelect(r.label)}
              aria-pressed={selected === r.label}
            >
              <div className="mb-2 flex justify-between gap-3 text-xs">
                <span className="truncate" title={r.label}>
                  {r.label}
                </span>
                <span className="shrink-0 tabular-nums text-[var(--muted)]">
                  {r.count}{" "}
                  <span className="ml-2 text-[var(--ink)]">
                    {total ? ((r.count / total) * 100).toFixed(1) : 0}%
                  </span>
                </span>
              </div>
              <div
                role="meter"
                aria-label={r.label}
                aria-valuenow={r.count}
                aria-valuemin={0}
                aria-valuemax={total}
                className="h-1.5 overflow-hidden rounded-full bg-[var(--hover)]"
              >
                <div
                  className="h-full rounded-full bg-[var(--accent)] opacity-75"
                  style={{ width: `${total ? (r.count / total) * 100 : 0}%` }}
                />
              </div>
            </button>
          ))
        ) : (
          <Empty title="暂无分布数据" />
        )}
      </div>
      {rows.length > 5 && (
        <button
          className="mt-4 text-xs text-[var(--accent)]"
          onClick={() => setExpanded((v) => !v)}
        >
          {expanded ? "收起" : "查看全部分类"}
        </button>
      )}
    </Panel>
  );
}
