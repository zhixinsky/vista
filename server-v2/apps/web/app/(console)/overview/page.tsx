"use client";
import Link from "next/link";
import { useEffect, useState } from "react";
import {
  Activity,
  ArrowUpRight,
  Image,
  RefreshCw,
  Smartphone,
  Users,
} from "lucide-react";
import { api } from "../../../lib/api";
import {
  Badge,
  Banner,
  Button,
  Empty,
  PageHeader,
  Panel,
  Skeleton,
  StatCard,
} from "../../../components/ui";
type Overview = {
  devices: number;
  works: number;
  failures: number;
  ranked: { message: string; count: number }[];
};
export default function OverviewPage() {
  const [data, setData] = useState<Overview | null>(null),
    [error, setError] = useState(""),
    [loading, setLoading] = useState(false);
  async function load() {
    setError("");
    setLoading(true);
    try {
      setData(await api<Overview>("/api/admin/overview"));
    } catch (e) {
      setError(e instanceof Error ? e.message : "概览加载失败");
    } finally {
      setLoading(false);
    }
  }
  useEffect(() => {
    void load();
  }, []);
  return (
    <div className="space-y-6">
      <PageHeader
        eyebrow="WORKSPACE OVERVIEW"
        title="数据概览"
        description="从内容到设备，快速掌握 CarVista 的运行情况。"
        actions={
          <>
            <Badge>今天 · 上海时区</Badge>
            <Button pending={loading} onClick={() => void load()}>
              <RefreshCw />
              刷新
            </Button>
          </>
        }
      />
      {error && (
        <Banner>
          {error}{" "}
          <button className="underline" onClick={() => void load()}>
            重试
          </button>
        </Banner>
      )}
      <div className="grid gap-4 md:grid-cols-3">
        {data ? (
          <>
            <StatCard
              label="今日新增设备"
              value={data.devices.toLocaleString()}
              detail="今天首次登记的用户设备"
              icon={<Users size={18} />}
            />
            <StatCard
              label="今日新增作品"
              value={data.works.toLocaleString()}
              detail="用户创作并上报的壁纸"
              icon={<Image size={18} />}
            />
            <StatCard
              label="今日失败事件"
              value={data.failures.toLocaleString()}
              detail="扫描、替换与恢复操作"
              icon={<Activity size={18} />}
            />
          </>
        ) : (
          !error && [0, 1, 2].map((i) => <Skeleton key={i} className="h-36" />)
        )}
      </div>
      <div className="grid gap-5 xl:grid-cols-[2fr_1fr]">
        <Panel className="p-6">
          <div className="mb-5 flex items-center justify-between">
            <div>
              <h2 className="font-semibold">需要关注的异常</h2>
              <p className="mt-1 text-xs text-[var(--muted)]">
                最近 200 条扫描与替换失败记录的高频问题
              </p>
            </div>
            <Link href="/diagnostics" className="cv-button cv-button-ghost">
              查看诊断
              <ArrowUpRight size={15} />
            </Link>
          </div>
          {data ? (
            data.ranked.length ? (
              <ol className="space-y-1">
                {data.ranked.map((r, i) => (
                  <li
                    key={r.message}
                    className="flex items-start gap-3 border-b border-[var(--line)] py-4 last:border-0"
                  >
                    <span className="flex h-6 w-6 shrink-0 items-center justify-center rounded-md bg-[var(--hover)] text-xs text-[var(--muted)]">
                      {i + 1}
                    </span>
                    <p className="flex-1 break-words text-sm leading-relaxed">
                      {r.message}
                    </p>
                    <Badge tone="bad">{r.count} 次</Badge>
                  </li>
                ))}
              </ol>
            ) : (
              <Empty
                title="暂未发现失败记录"
                detail="后续收到异常时，会在这里显示。"
              />
            )
          ) : (
            !error && <Skeleton className="h-48" />
          )}
        </Panel>
        <div className="space-y-4">
          <Panel className="p-5">
            <h2 className="mb-4 font-semibold">快捷工作区</h2>
            {[
              {
                href: "/gallery",
                icon: Image,
                title: "管理壁纸",
                detail: "上传、分类与发布图片",
              },
              {
                href: "/users",
                icon: Users,
                title: "分析用户",
                detail: "机型、系统与成功率",
              },
              {
                href: "/releases",
                icon: Smartphone,
                title: "发布 App",
                detail: "上传 IPA 并分发更新",
              },
            ].map((item) => (
              <Link
                key={item.href}
                href={item.href}
                className="flex items-center gap-3 rounded-lg py-4 transition-colors hover:bg-[var(--hover)]"
              >
                <span className="rounded-lg bg-[var(--soft)] p-2.5 text-[var(--accent)]">
                  <item.icon size={19} />
                </span>
                <div className="flex-1">
                  <p className="text-sm font-medium">{item.title}</p>
                  <p className="mt-1 text-xs text-[var(--muted)]">
                    {item.detail}
                  </p>
                </div>
                <ArrowUpRight size={15} className="text-[var(--muted)]" />
              </Link>
            ))}
          </Panel>
          <Panel className="p-5">
            <Badge tone="accent">CarVista V2</Badge>
            <h3 className="mt-3 font-medium">让每次更新都有依据</h3>
            <p className="mt-2 text-xs leading-6 text-[var(--muted)]">
              在用户分析中比较不同机型与系统版本的操作结果，再向对应设备发布适合的新版本。
            </p>
          </Panel>
        </div>
      </div>
    </div>
  );
}
