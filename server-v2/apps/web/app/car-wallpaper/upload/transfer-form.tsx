"use client";

import { useEffect, useState } from "react";
import styles from "./transfer.module.css";

type Mode = "single" | "light" | "dark";
type Pair = { code: string; session: string };
const STORAGE_KEY = "carvista-wallpaper-session";

async function responseError(response: Response, fallback: string) {
  const body = await response.json().catch(() => null);
  return new Error(body?.detail || body?.message || fallback);
}
const MAX_BYTES = 20 * 1024 * 1024;

function Slot({ name, file, onPick }: { name: string; file?: File; onPick: (file?: File) => void }) {
  const [preview, setPreview] = useState("");
  useEffect(() => {
    if (!file) { setPreview(""); return; }
    const url = URL.createObjectURL(file);
    setPreview(url);
    return () => URL.revokeObjectURL(url);
  }, [file]);
  return <label className={styles.slot}>
    {preview && <img src={preview} alt="" />}
    <span>{name}<small>{file?.name || "从相册选图"}</small></span>
    <input type="file" accept="image/jpeg,image/png,image/webp,image/heic,image/heif,.heic,.heif"
      onChange={event => { onPick(event.target.files?.[0]); event.target.value = ""; }} />
  </label>;
}

export function TransferForm() {
  const [pair, setPair] = useState<Pair | null>(null);
  const [connecting, setConnecting] = useState(true);
  const [dual, setDual] = useState(false);
  const [files, setFiles] = useState<Partial<Record<Mode, File>>>({});
  const [busy, setBusy] = useState(false);
  const [sent, setSent] = useState(false);
  const [error, setError] = useState("");
  useEffect(() => {
    let active = true;
    async function connect() {
      try {
        const args = new URLSearchParams(window.location.hash.slice(1));
        const scannedCode = args.get("code") || "";
        const qr = args.get("upload") || "";
        let saved: Pair | null = null;
        try { saved = JSON.parse(localStorage.getItem(STORAGE_KEY) || "null"); } catch {}
        const code = scannedCode || saved?.code || "";
        if (!/^[A-HJ-NP-Z2-9]{8}$/.test(code)) return;
        let session = saved?.code === code ? saved.session : "";
        if (!/^[a-f0-9]{64}$/.test(session)) {
          session = Array.from(crypto.getRandomValues(new Uint8Array(32)),
            byte => byte.toString(16).padStart(2, "0")).join("");
        }
        const current = { code, session };
        // Persist before making the request so a lost response can be retried with the same session.
        try { localStorage.setItem(STORAGE_KEY, JSON.stringify(current)); } catch {}
        const response = await fetch(`/v1/car-wallpaper/${code}/claim/web`, {
          method: "POST", headers: { "X-Wallpaper-Session": session, "X-Wallpaper-QR": qr }, cache: "no-store",
        });
        if (!response.ok) throw await responseError(response, "配对失败，请重新扫码。");
        const result = await response.json();
        if (!active) return;
        window.history.replaceState(null, "", window.location.pathname);
        setPair(current);
        setSent(result.state === "ready");
      } catch (failure) {
        if (active) setError(failure instanceof Error ? failure.message : "配对失败，请重试。");
      } finally {
        if (active) setConnecting(false);
      }
    }
    void connect();
    return () => { active = false; };
  }, []);
  const modes: Mode[] = dual ? ["light", "dark"] : ["single"];
  const canSend = modes.every(mode => files[mode]) && !busy && !!pair;
  function select(mode: Mode, file?: File) {
    if (!file) return;
    if (file.size > MAX_BYTES) { setError("每张图片请小于 20 MB。"); return; }
    setError("");
    setFiles(previous => ({ ...previous, [mode]: file }));
  }
  async function submit(event: React.FormEvent) {
    event.preventDefault();
    if (!pair || !canSend) return;
    setError("");
    setBusy(true);
    try {
      const form = new FormData();
      for (const mode of modes) {
        const file = files[mode];
        if (file) form.append(mode, file);
      }
      const response = await fetch(`/v1/car-wallpaper/${pair.code}/upload/web`, {
        method: "POST", body: form, headers: { "X-Wallpaper-Session": pair.session }, cache: "no-store",
      });
      if (!response.ok) throw await responseError(response, "上传失败，请重试。");
      setSent(true);
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : "网络异常，请重试。");
    } finally {
      setBusy(false);
    }
  }
  return <main className={styles.shell}><section className={styles.panel}>
    <header><p>CarVista</p><h1>上传车机壁纸</h1>
      <p>{pair ? `车机配对码 ${pair.code}` : "请扫描车机「从手机接收」的二维码。"}</p></header>
    {connecting && <p role="status">正在连接车机…</p>}
    {!pair && error && <p className={styles.error} role="alert">{error}</p>}
    {pair && !sent && <form onSubmit={submit}>
      <fieldset disabled={busy}>
        <legend className={styles.sr}>制作模式</legend>
        <div className={styles.tabs}>
          <button type="button" aria-pressed={!dual} onClick={() => setDual(false)}>单图</button>
          <button type="button" aria-pressed={dual} onClick={() => setDual(true)}>浅色＋深色</button>
        </div>
        {modes.map(mode => <Slot key={mode} name={{ single: "壁纸图片", light: "浅色壁纸", dark: "深色壁纸" }[mode]}
          file={files[mode]} onPick={file => select(mode, file)} />)}
      </fieldset>
      {error && <p className={styles.error} role="alert">{error}</p>}
      <button className={styles.send} disabled={!canSend}>{busy ? "正在上传…" : "发送到车机"}</button>
    </form>}
    {sent && <p className={styles.success} role="status">已发送。回到车机查看预览，点击「制作壁纸」开始裁剪。</p>}
  </section></main>;
}
