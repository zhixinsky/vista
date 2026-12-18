"use client";
import { FormEvent, useEffect, useRef, useState } from "react";
import { Plus, Cpu, Upload } from "lucide-react";
import {
  Badge,
  Banner,
  Button,
  controlClass,
  Dialog,
  Empty,
  Field,
  Panel,
  Skeleton,
} from "./ui";
import { api } from "../lib/api";
import { useToast } from "./shell";
type Mapping = {
  build: string;
  version: string;
  stage: string;
  sequence: number;
};
type ImportResult = {
  imported: number;
  failed: number;
  errors: { row: number; message: string }[];
};
export function SystemVersions() {
  const [rows, setRows] = useState<Mapping[] | null>(null),
    [editing, setEditing] = useState<Partial<Mapping> | null>(null),
    [error, setError] = useState(""),
    [pending, setPending] = useState(false),
    [formError, setFormError] = useState(""),
    [importing, setImporting] = useState(false),
    [importNote, setImportNote] = useState(""),
    [importErrors, setImportErrors] = useState<ImportResult["errors"]>([]);
  const fileInput = useRef<HTMLInputElement>(null);
  const notify = useToast();
  async function load() {
    setError("");
    try {
      setRows(
        (await api<{ items: Mapping[] }>("/api/admin/system-versions")).items,
      );
    } catch (e) {
      setError(e instanceof Error ? e.message : "版本映射加载失败");
    }
  }
  useEffect(() => {
    void load();
  }, []);
  async function upload(file: File) {
    setImporting(true);
    setImportNote("");
    setImportErrors([]);
    try {
      const form = new FormData();
      form.append("file", file);
      const result = await api<ImportResult>("/api/admin/system-versions/import", {
        method: "POST",
        body: form,
      });
      setImportErrors(result.errors ?? []);
      setImportNote(
        `已导入 ${result.imported} 条` +
          (result.failed ? `，${result.failed} 行未导入` : ""),
      );
      notify(`Excel 导入完成：新增或更新 ${result.imported} 条映射`);
      await load();
    } catch (e) {
      setImportNote(e instanceof Error ? e.message : "Excel 导入失败");
    } finally {
      setImporting(false);
    }
  }
  async function save(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    setPending(true);
    setFormError("");
    try {
      await api("/api/admin/system-versions", {
        method: "PUT",
        body: JSON.stringify(Object.fromEntries(new FormData(e.currentTarget))),
      });
      setEditing(null);
      notify("系统版本映射已保存，已有设备会立即使用新名称");
      await load();
    } catch (e) {
      setFormError(e instanceof Error ? e.message : "保存失败");
    } finally {
      setPending(false);
    }
  }
  return (
    <Panel className="p-5">
      <div className="mb-4 flex flex-wrap items-center justify-between gap-3">
        <div>
          <h2 className="flex items-center gap-2 font-semibold">
            <Cpu size={17} />
            系统版本识别
          </h2>
          <p className="mt-2 text-xs leading-relaxed text-[var(--muted)]">
            用系统 Build 精确区分 Beta 1、Beta 2、RC
            和正式版。未匹配的设备保留“阶段未知”。批量导入的 Excel
            首行需为：系统 Build、系统版本、发布阶段、阶段序号。
          </p>
        </div>
        <div className="flex flex-wrap items-center gap-2">
          <Button
            tone="ghost"
            disabled={importing}
            pending={importing}
            onClick={() => fileInput.current?.click()}
          >
            <Upload />
            批量导入 Excel
          </Button>
          <input
            ref={fileInput}
            type="file"
            accept=".xlsx"
            className="hidden"
            onChange={(event) => {
              const file = event.target.files?.[0];
              event.target.value = "";
              if (file) void upload(file);
            }}
          />
          <Button
            onClick={() => {
              setFormError("");
              setEditing({ stage: "beta", sequence: 1 });
            }}
          >
            <Plus />
            添加映射
          </Button>
        </div>
      </div>
      {error && (
        <Banner>
          {error}{" "}
          <button className="underline" onClick={() => void load()}>
            重试
          </button>
        </Banner>
      )}
      {importNote && (
        <div className="mb-4">
          <Banner tone={importErrors.length ? "bad" : "ok"}>
            <div>{importNote}</div>
            {importErrors.length > 0 && (
              <ul className="mt-1 list-disc pl-4 text-xs">
                {importErrors.map((item) => (
                  <li key={item.row}>
                    第 {item.row} 行：{item.message}
                  </li>
                ))}
              </ul>
            )}
          </Banner>
        </div>
      )}
      {!rows && !error ? (
        <Skeleton className="h-24" />
      ) : rows?.length ? (
        <div className="overflow-x-auto">
          <table className="w-full min-w-[450px] text-left text-sm">
            <thead>
              <tr>
                {["系统 Build", "系统版本", "发布阶段", ""].map((v, i) => (
                  <th key={i} className="px-3 py-3">
                    {v}
                  </th>
                ))}
              </tr>
            </thead>
            <tbody>
              {rows.map((r) => (
                <tr key={r.build} className="border-t border-[var(--line)]">
                  <td className="px-3 py-3 font-mono text-xs">{r.build}</td>
                  <td className="px-3 py-3">iOS {r.version}</td>
                  <td className="px-3 py-3">
                    <Badge tone={r.stage === "stable" ? "ok" : "accent"}>
                      {r.stage === "stable"
                        ? "正式版"
                        : `${r.stage === "beta" ? "Beta" : "RC"}${r.sequence ? ` ${r.sequence}` : ""}`}
                    </Badge>
                  </td>
                  <td className="px-3 py-3 text-right">
                    <Button
                      tone="ghost"
                      onClick={() => {
                        setFormError("");
                        setEditing(r);
                      }}
                    >
                      编辑
                    </Button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ) : (
        !error && (
          <Empty
            title="尚未添加版本映射"
            detail="根据已核实的系统 Build 添加映射后，用户分析会显示完整的版本名称。"
          />
        )
      )}
      {editing && (
        <Dialog
          title="系统 Build 映射"
          onClose={() => {
            if (!pending) setEditing(null);
          }}
        >
          <form className="space-y-4" onSubmit={(e) => void save(e)}>
            <Field
              label="系统 Build"
              detail="填写设备上报的真实 Build 编号，请依据已核实的版本资料。"
            >
              <input
                className={controlClass}
                name="build"
                required
                maxLength={40}
                defaultValue={editing.build}
                readOnly={Boolean(editing.build)}
              />
            </Field>
            <Field label="系统版本">
              <input
                className={controlClass}
                name="version"
                required
                placeholder="例如 27.3"
                defaultValue={editing.version}
              />
            </Field>
            <div className="grid grid-cols-2 gap-3">
              <Field label="发布阶段">
                <select
                  className={controlClass}
                  name="stage"
                  defaultValue={editing.stage}
                >
                  <option value="beta">Beta</option>
                  <option value="rc">RC</option>
                  <option value="stable">正式版</option>
                </select>
              </Field>
              <Field label="阶段序号">
                <input
                  className={controlClass}
                  name="sequence"
                  type="number"
                  min={0}
                  max={99}
                  defaultValue={editing.sequence}
                />
              </Field>
            </div>
            {formError && <Banner>{formError}</Banner>}
            <div className="flex justify-end gap-2">
              <Button disabled={pending} onClick={() => setEditing(null)}>
                取消
              </Button>
              <Button tone="primary" type="submit" pending={pending}>
                保存映射
              </Button>
            </div>
          </form>
        </Dialog>
      )}
    </Panel>
  );
}
