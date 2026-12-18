import { randomUUID } from "node:crypto";
import { mkdir, writeFile } from "node:fs/promises";
import path from "node:path";
import { HttpException, Inject, Injectable } from "@nestjs/common";
import { loadConfig } from "@carvista/config";
import { ImageRejected, validOriginal, validPreview } from "../common/images";
import { pythonDumps } from "../common/json";
import { RateLimiter } from "../common/rate-limit";
import { canonicalUuid, clip, missingField } from "../common/text";
import { nowStamp, parseInstant } from "../common/time";
import { formInt, readForm } from "../common/form";
import { PrismaService } from "../prisma/prisma.module";
import type { FastifyRequest } from "fastify";

const EVENT_TYPES = new Set([
  "launch",
  "catalog_shown",
  "pick_catalog",
  "import_source",
  "save_wallpaper",
  "scan_result",
  "apply_result",
  "restore_result",
]);

@Injectable()
export class TelemetryService {
  constructor(
    @Inject(PrismaService) private readonly prisma: PrismaService,
    @Inject(RateLimiter) private readonly limiter: RateLimiter,
  ) {}

  async events(deviceId: string, body: unknown): Promise<{ accepted: string[]; rejected: string[] }> {
    if (this.limiter.limited(`events:${deviceId}`, 60, 60)) throw new HttpException("上报过于频繁", 429);
    const incoming = body && typeof body === "object" && !Array.isArray(body) ? (body as { events?: unknown }).events : undefined;
    if (!Array.isArray(incoming) || incoming.length > 50) throw new HttpException("events 无效", 400);
    const accepted: string[] = [];
    const rejected: string[] = [];
    for (const item of incoming) {
      let eventId = "";
      let parsed: { id: string; type: string; at: string; encoded: string; okValue: number | null; appVersion: string; iosVersion: string } | undefined;
      try {
        if (!item || typeof item !== "object" || Array.isArray(item)) throw new Error("bad");
        const record = item as Record<string, unknown>;
        eventId = record.id === undefined ? "" : record.id === null ? "None" : String(record.id);
        eventId = canonicalUuid(eventId);
        if (typeof record.type !== "string" || !EVENT_TYPES.has(record.type)) throw new Error("bad");
        const at = nowStamp(parseInstant(record.at));
        const payload = record.payload && typeof record.payload === "object" && !Array.isArray(record.payload) ? record.payload : {};
        const encoded = pythonDumps(payload);
        if ([...encoded].length > 8000) throw new Error("bad");
        const ok = record.ok;
        parsed = {
          id: eventId,
          type: record.type,
          at,
          encoded,
          okValue: ok === undefined || ok === null ? null : ok ? 1 : 0,
          appVersion: clip(record.app_version, 40),
          iosVersion: clip(record.ios_version, 40),
        };
      } catch {
        if (eventId) rejected.push(eventId);
        continue;
      }
      await this.prisma.$executeRaw`
        INSERT OR IGNORE INTO events
          (id, device_id, type, ok, at, payload, app_version, ios_version)
        VALUES (
          ${parsed.id}, ${deviceId}, ${parsed.type}, ${parsed.okValue}, ${parsed.at}, ${parsed.encoded},
          ${parsed.appVersion}, ${parsed.iosVersion}
        )
      `;
      accepted.push(parsed.id);
    }
    await this.prisma.device.update({ where: { id: deviceId }, data: { lastSeen: nowStamp() } });
    return { accepted, rejected };
  }

  async report(deviceId: string, raw: Buffer): Promise<{ id: string }> {
    if (this.limiter.limited(`reports:${deviceId}`, 12, 3600)) throw new HttpException("诊断报告过于频繁", 429);
    if (!raw.length || raw.length > 1_000_000) throw new HttpException("诊断报告过大或为空", 400);
    let body: unknown;
    try {
      body = JSON.parse(raw.toString("utf8"));
    } catch {
      throw new HttpException("诊断报告无效", 400);
    }
    if (!body || typeof body !== "object" || Array.isArray(body)) throw new HttpException("诊断报告无效", 400);
    const record = body as Record<string, unknown>;
    const reportId = randomUUID();
    const folder = path.join(loadConfig().dataDir, "reports");
    await mkdir(folder, { recursive: true });
    const file = path.join(folder, `${reportId}.json`);
    await writeFile(file, pythonDumps(record, 2), "utf8");
    const stamp = nowStamp();
    await this.prisma.report.create({
      data: {
        id: reportId,
        deviceId,
        createdAt: stamp,
        appVersion: clip(record.appVersion, 40),
        iosVersion: clip(record.system, 40),
        summary: reportSummary(record),
        path: file,
        bytes: raw.length,
      },
    });
    await this.prisma.device.update({ where: { id: deviceId }, data: { lastSeen: stamp } });
    return { id: reportId };
  }

  async work(deviceId: string, request: FastifyRequest): Promise<{ ok: true; duplicate?: true }> {
    const form = await readForm(request);
    if (form.fields.id === undefined) throw missingField("id");
    if (!form.files.preview) throw missingField("preview");
    if (this.limiter.limited(`works:${deviceId}`, 30, 3600)) throw new HttpException("作品上报过于频繁", 429);
    const width = formInt(form.fields.width, 0);
    const height = formInt(form.fields.height, 0);
    if (width === null || height === null) throw invalidInteger(width === null ? "width" : "height");
    let workId = "";
    let createdAt = "";
    try {
      workId = canonicalUuid(form.fields.id);
      createdAt = nowStamp(parseInstant(form.fields.created_at ?? ""));
    } catch {
      throw new HttpException("作品信息不完整", 400);
    }
    if (width < 0 || height < 0 || width > 20000 || height > 20000) throw new HttpException("尺寸无效", 400);
    const existing = await this.prisma.work.findUnique({ where: { id: workId }, select: { id: true } });
    if (existing) return { ok: true, duplicate: true };
    try {
      await validPreview(form.files.preview.data);
    } catch (error) {
      if (error instanceof ImageRejected) throw new HttpException(error.message, 400);
      throw error;
    }
    const folder = path.join(loadConfig().dataDir, "works", deviceId);
    await mkdir(folder, { recursive: true });
    const previewPath = path.join(folder, `${workId}.jpg`);
    await writeFile(previewPath, form.files.preview.data);
    let originalPath: string | null = null;
    const original = form.files.original;
    if (original) {
      let suffix: ".png" | ".jpg";
      try {
        suffix = await validOriginal(original.data);
      } catch (error) {
        if (error instanceof ImageRejected) throw new HttpException(error.message, 400);
        throw error;
      }
      originalPath = path.join(folder, `${workId}-original${suffix}`);
      await writeFile(originalPath, original.data);
    }
    const sourceAsset = clip(form.fields.source_asset_id, 40);
    await this.prisma.$executeRaw`
      INSERT OR IGNORE INTO works
        (id, device_id, created_at, source, source_asset_id, width, height, mode, preview_path, original_path)
      VALUES (
        ${workId}, ${deviceId}, ${createdAt}, ${clip(form.fields.source, 20)}, ${sourceAsset || null},
        ${width}, ${height}, ${clip(form.fields.mode, 20)}, ${previewPath}, ${originalPath}
      )
    `;
    return { ok: true };
  }
}

function invalidInteger(field: string): HttpException {
  return new HttpException(
    { detail: [{ type: "int_parsing", loc: ["body", field], msg: "Input should be a valid integer" }] },
    422,
  );
}

function reportSummary(body: Record<string, unknown>): string {
  const network = body.network;
  const net = network && typeof network === "object" && !Array.isArray(network) && typeof (network as { summary?: unknown }).summary === "string"
    ? (network as { summary: string }).summary.trim()
    : "";
  const base = clip(body.message || body.lastApply || body.lastScan || "", 200);
  if (net && base) return clip(`${net} · ${base}`, 200);
  return clip(net || base || "诊断报告", 200);
}
