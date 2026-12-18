"use client";

import { SystemVersions } from "../../../components/system-versions";
import { PageHeader } from "../../../components/ui";
import { useEffect, useRef, useState } from "react";
import { useToast } from "../../../components/shell";
import {
  Banner,
  Button,
  Dialog,
  Panel,
  Skeleton,
} from "../../../components/ui";
import { api, ApiError } from "../../../lib/api";
import { formatTime } from "../../../lib/format";

type Preview = {
  days: number;
  cutoff: string;
  works: number;
  events: number;
  reports: number;
  shares: number;
};

export default function SettingsPage() {
  const notify = useToast();
  const [preview, setPreview] = useState<Preview | null>(null);
  const [error, setError] = useState("");
  const [confirming, setConfirming] = useState(false);
  const [pending, setPending] = useState(false);

  async function load() {
    setError("");
    try {
      setPreview(await api<Preview>("/api/admin/settings/prune"));
    } catch (caught) {
      setError(
        caught instanceof ApiError ? caught.message : "无法读取清理范围",
      );
    }
  }

  useEffect(() => {
    void load();
  }, []);

  async function prune() {
    setPending(true);
    try {
      const result = await api<Preview>("/api/admin/settings/prune", {
        method: "POST",
        body: JSON.stringify({ confirm: true }),
      });
      notify(
        `已删除作品 ${result.works}、事件 ${result.events}、报告 ${result.reports}、精选 ${result.shares}`,
      );
      setConfirming(false);
      setPreview(
        result.works + result.events + result.reports + result.shares === 0
          ? result
          : await api<Preview>("/api/admin/settings/prune"),
      );
    } catch (caught) {
      notify(caught instanceof Error ? caught.message : "清理失败", "bad");
    } finally {
      setPending(false);
    }
  }

  return (
    <div className="space-y-4">
      <PageHeader
        eyebrow="WORKSPACE SETTINGS"
        title="系统设置"
        description="维护系统版本识别与数据保留策略。"
      />
      <DefaultWallpapers />
      <SupportQr />
      <SystemVersions />
      <h2 className="pt-4 font-semibold">数据保留与清理</h2>
      <p className="text-sm text-[var(--muted)]">
        预览 180 天前的历史数据，确认范围后手动清理。
      </p>
      {error ? <Banner>{error}</Banner> : null}
      {!preview && !error ? (
        <Skeleton className="h-40" />
      ) : preview ? (
        <Panel className="space-y-3 p-5">
          <p>截止时间 {formatTime(preview.cutoff)} 之前</p>
          <ul className="grid gap-2 text-sm sm:grid-cols-2">
            <li>作品 {preview.works}</li>
            <li>事件 {preview.events}</li>
            <li>诊断报告 {preview.reports}</li>
            <li>普通用户精选 {preview.shares}</li>
          </ul>
          <p className="text-sm text-[var(--muted)]">
            图库设备 carvista-library 的精选会保留。
          </p>
          <div className="flex gap-2">
            <Button onClick={() => void load()}>刷新数量</Button>
            <Button
              tone="danger"
              disabled={
                preview.works +
                  preview.events +
                  preview.reports +
                  preview.shares ===
                0
              }
              onClick={() => setConfirming(true)}
            >
              确认清理
            </Button>
          </div>
        </Panel>
      ) : null}
      {confirming && preview ? (
        <Dialog title="确认清理" onClose={() => setConfirming(false)}>
          <p className="text-sm">
            将删除 {preview.works} 个作品、{preview.events} 条事件、
            {preview.reports} 份诊断和 {preview.shares}{" "}
            条精选，以及对应文件。此操作不能撤销。
          </p>
          <div className="mt-4 flex gap-2">
            <Button
              tone="danger"
              disabled={pending}
              onClick={() => void prune()}
            >
              {pending ? "正在清理" : "删除这些数据"}
            </Button>
            <Button onClick={() => setConfirming(false)}>取消</Button>
          </div>
        </Dialog>
      ) : null}
    </div>
  );
}


const defaultWallpapers = [
  ["Black", "黑色"], ["Blue", "蓝色"], ["Brown", "棕色"], ["DarkBlue", "深蓝"], ["Green", "绿色"],
  ["Grey", "灰色"], ["Hero", "主视觉"], ["Lilac", "淡紫色"], ["Purple", "紫色"], ["Red", "红色"], ["Teal", "青色"],
] as const;
function DefaultWallpapers() {
  const notify = useToast();
  const [selected, setSelected] = useState<string[]>([]);
  const [saved, setSaved] = useState<string[]>([]);
  const [pending, setPending] = useState(false);
  const [error, setError] = useState("");
  const [loaded, setLoaded] = useState(false);
  useEffect(() => {
    void api<{ groups: string[] }>("/api/admin/settings/default-wallpapers")
      .then(result => { setSelected(result.groups); setSaved(result.groups); setLoaded(true); })
      .catch(() => setError("默认壁纸配置加载失败，请刷新页面"));
  }, []);
  async function save() {
    setPending(true);
    try {
      const result = await api<{ groups: string[] }>("/api/admin/settings/default-wallpapers", { method: "POST", body: JSON.stringify({ groups: selected }) });
      setSaved(result.groups);
      notify("默认壁纸配置已保存");
    } catch (caught) { notify(caught instanceof Error ? caught.message : "保存失败", "bad"); }
    finally { setPending(false); }
  }
  return <Panel className="space-y-4 p-5">
    <div><h2 className="text-base font-semibold">CarPlay 默认壁纸</h2><p className="mt-1 text-sm text-[var(--muted)]">选择用于恢复的六组壁纸，每组包含深色和浅色。</p></div>
    {error ? <Banner>{error}</Banner> : !loaded ? <Skeleton className="h-20" /> : <>
      <div className="grid gap-2 sm:grid-cols-3">{defaultWallpapers.map(([id, label]) => <label key={id} className="flex items-center gap-2 rounded-lg border border-[var(--line)] p-3 text-sm">
        <input type="checkbox" checked={selected.includes(id)} disabled={pending || (!selected.includes(id) && selected.length >= 6)} onChange={() => setSelected(current => current.includes(id) ? current.filter(value => value !== id) : [...current, id])} />
        {label} <span className="text-xs text-[var(--muted)]">{id}</span>
      </label>)}</div>
      <div className="flex items-center gap-3"><Button tone="primary" pending={pending} disabled={selected.length !== 6 || JSON.stringify(selected) === JSON.stringify(saved)} onClick={() => void save()}>保存配置</Button><span className="text-sm text-[var(--muted)]">已选 {selected.length}/6</span></div>
    </>}
  </Panel>;
}

type SupportQrState = { supportQrUrl: string | null };
function SupportQr() {
  const notify = useToast();
  const input = useRef<HTMLInputElement>(null);
  const [url, setUrl] = useState<string | null>(null);
  const [stamp, setStamp] = useState(0);
  const [file, setFile] = useState<File | null>(null);
  const [loaded, setLoaded] = useState(false);
  const [pending, setPending] = useState(false);
  const [error, setError] = useState("");
  useEffect(() => {
    void api<SupportQrState>("/api/admin/settings/support-qr")
      .then(result => { setUrl(result.supportQrUrl); setStamp(Date.now()); setLoaded(true); })
      .catch(() => setError("赞赏码加载失败，请刷新页面"));
  }, []);
  async function upload() {
    if (!file) { notify("请先选择图片", "bad"); return; }
    const square = await squareImage(file);
    if (square === null) { notify("无法读取图片，请上传 PNG 或 JPG", "bad"); return; }
    if (!square) { notify("赞赏码必须是正方形图片，例如 600×600", "bad"); return; }
    setPending(true);
    try {
      const form = new FormData();
      form.set("file", file);
      const result = await api<SupportQrState>("/api/admin/settings/support-qr", { method: "POST", body: form });
      setUrl(result.supportQrUrl);
      setStamp(Date.now());
      setFile(null);
      if (input.current) input.current.value = "";
      notify("赞赏码已更新");
    } catch (caught) { notify(caught instanceof Error ? caught.message : "上传失败", "bad"); }
    finally { setPending(false); }
  }
  async function remove() {
    setPending(true);
    try {
      await api<SupportQrState>("/api/admin/settings/support-qr", { method: "DELETE" });
      setUrl(null);
      setStamp(Date.now());
      notify("赞赏码已删除");
    } catch (caught) { notify(caught instanceof Error ? caught.message : "删除失败", "bad"); }
    finally { setPending(false); }
  }
  return <Panel className="space-y-4 p-5">
    <div><h2 className="text-base font-semibold">赞赏码</h2><p className="mt-1 text-sm text-[var(--muted)]">显示在 App「支持 CarVista」页面，必须是宽高相等的正方形图片，建议 600×600。</p></div>
    {error ? <Banner>{error}</Banner> : !loaded ? <Skeleton className="h-20" /> : <>
      <div className="flex flex-wrap items-center gap-4">
        {url ? <img alt="赞赏码" className="h-40 w-40 rounded-lg border border-[var(--line)] object-contain" src={`${url}?v=${stamp}`} /> : <div className="flex h-40 w-40 items-center justify-center rounded-lg border border-dashed border-[var(--line)] px-4 text-center text-sm text-[var(--muted)]">尚未上传，App 显示内置赞赏码</div>}
        <div className="space-y-2">
          <input ref={input} type="file" accept="image/png,image/jpeg" disabled={pending} onChange={event => setFile(event.target.files?.[0] ?? null)} />
          <div className="flex gap-2">
            <Button tone="primary" pending={pending} disabled={!file} onClick={() => void upload()}>上传赞赏码</Button>
            <Button tone="danger" disabled={pending || !url} onClick={() => void remove()}>删除</Button>
          </div>
        </div>
      </div>
    </>}
  </Panel>;
}

function squareImage(file: File): Promise<boolean | null> {
  return new Promise(resolve => {
    const element = new Image();
    const objectUrl = URL.createObjectURL(file);
    element.onload = () => { URL.revokeObjectURL(objectUrl); resolve(element.naturalWidth === element.naturalHeight); };
    element.onerror = () => { URL.revokeObjectURL(objectUrl); resolve(null); };
    element.src = objectUrl;
  });
}
