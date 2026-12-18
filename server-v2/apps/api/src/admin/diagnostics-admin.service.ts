import path from "node:path";
import { readFile, unlink } from "node:fs/promises";
import { HttpException, Inject, Injectable } from "@nestjs/common";
import { loadConfig } from "@carvista/config";
import { safeFile } from "../common/files";
import { nowStamp } from "../common/time";
import { PrismaService } from "../prisma/prisma.module";

const FAILURE_TYPES = ["scan_result", "apply_result", "restore_result"] as const;

type FailureRow = {
  id: string;
  device_id: string;
  type: string;
  ok: number | bigint | null;
  at: string;
  payload: string;
  internal_name: string;
  device_machine: string | null;
};

type GroupRow = {
  message: string;
  count: number | bigint;
  devices: number | bigint;
  last: string;
};

@Injectable()
export class DiagnosticsAdminService {
  constructor(@Inject(PrismaService) private readonly prisma: PrismaService) {}

  async overview() {
    const [start, end] = shanghaiToday();
    const [devices, works, failures, top] = await Promise.all([
      this.prisma.device.count({ where: { installId: { not: "carvista-library" }, firstSeen: { gte: start, lt: end } } }),
      this.prisma.work.count({ where: { createdAt: { gte: start, lt: end } } }),
      this.prisma.event.count({
        where: { ok: 0, type: { in: [...FAILURE_TYPES] }, at: { gte: start, lt: end } },
      }),
      this.prisma.$queryRaw<{ payload: string }[]>`
        SELECT payload FROM events
        WHERE ok = 0 AND type IN (${FAILURE_TYPES[0]}, ${FAILURE_TYPES[1]})
        ORDER BY at DESC
        LIMIT 200
      `,
    ]);
    const counts = new Map<string, number>();
    for (const row of top) {
      const message = messageOf(parsePayload(row.payload));
      counts.set(message, (counts.get(message) ?? 0) + 1);
    }
    const ranked = [...counts.entries()]
      .sort((left, right) => right[1] - left[1])
      .slice(0, 8)
      .map(([message, count]) => ({ message, count }));
    return { day_start: start, day_end: end, devices, works, failures, ranked };
  }

  async groups() {
    const rows = await this.prisma.$queryRaw<GroupRow[]>`
      SELECT
        CASE
          WHEN json_valid(events.payload) AND json_extract(events.payload, '$.message') IS NOT NULL
               AND json_extract(events.payload, '$.message') != ''
            THEN json_extract(events.payload, '$.message')
          ELSE '无文案'
        END AS message,
        count(*) AS count,
        count(DISTINCT events.device_id) AS devices,
        max(events.at) AS last
      FROM events
      WHERE events.ok = 0 AND events.type IN (${FAILURE_TYPES[0]}, ${FAILURE_TYPES[1]}, ${FAILURE_TYPES[2]})
      GROUP BY message
      ORDER BY count DESC, last DESC
    `;
    return {
      items: rows.map((row) => ({
        message: String(row.message),
        count: Number(row.count),
        devices: Number(row.devices),
        last: row.last,
      })),
    };
  }

  async clearFailures() {
    const result = await this.prisma.event.deleteMany({ where: { ok: 0, type: { in: [...FAILURE_TYPES] } } });
    return { deleted: result.count };
  }

  async clearReports() {
    const rows = await this.prisma.report.findMany({ select: { id: true, path: true } });
    const root = path.resolve(loadConfig().dataDir, "reports");
    let deleted = 0, failed = 0;
    for (const row of rows) {
      if (row.path) {
        const candidate = path.resolve(row.path);
        if (path.dirname(candidate) !== root || path.basename(candidate) !== `${row.id}.json`) { failed++; continue; }
        try { await unlink(candidate); }
        catch (error) { if ((error as NodeJS.ErrnoException).code !== "ENOENT") { failed++; continue; } }
      }
      try { await this.prisma.report.delete({ where: { id: row.id } }); deleted++; }
      catch { failed++; }
    }
    return { deleted, failed };
  }

  async failures(page: number, pageSize: number) {
    const where = { ok: 0, type: { in: [...FAILURE_TYPES] } };
    const [total, rows] = await Promise.all([
      this.prisma.event.count({ where }),
      this.prisma.$queryRaw<FailureRow[]>`
        SELECT events.id, events.device_id, events.type, events.ok, events.at, events.payload,
               devices.internal_name, devices.device_machine
        FROM events
        JOIN devices ON devices.id = events.device_id
        WHERE events.ok = 0 AND events.type IN (${FAILURE_TYPES[0]}, ${FAILURE_TYPES[1]}, ${FAILURE_TYPES[2]})
        ORDER BY events.at DESC, events.id ASC
        LIMIT ${pageSize} OFFSET ${(page - 1) * pageSize}
      `,
    ]);
    return {
      total,
      page,
      page_size: pageSize,
      items: rows.map((row) => {
        const payload = parsePayload(row.payload);
        return {
          id: row.id,
          device_id: row.device_id,
          internal_name: row.internal_name,
          device_machine: row.device_machine,
          type: row.type,
          ok: row.ok === null ? null : Number(row.ok),
          at: row.at,
          message: messageOf(payload),
          target: sizeText(payload),
          payload,
        };
      }),
    };
  }

  async reports(page: number, pageSize: number) {
    const [total, rows] = await Promise.all([
      this.prisma.report.count(),
      this.prisma.report.findMany({
        orderBy: [{ createdAt: "desc" }, { id: "asc" }],
        skip: (page - 1) * pageSize,
        take: pageSize,
        include: { device: { select: { internalName: true, deviceMachine: true } } },
      }),
    ]);
    return {
      total,
      page,
      page_size: pageSize,
      items: rows.map((row) => ({
        id: row.id,
        device_id: row.deviceId,
        internal_name: row.device.internalName,
        device_machine: row.device.deviceMachine,
        summary: row.summary,
        app_version: row.appVersion,
        ios_version: row.iosVersion,
        bytes: row.bytes,
        created_at: row.createdAt,
      })),
    };
  }

  async report(reportId: string) {
    const row = await this.prisma.report.findUnique({
      where: { id: reportId },
      include: { device: { select: { internalName: true, deviceMachine: true } } },
    });
    if (!row) throw new HttpException("Not Found", 404);
    const meta = {
      id: row.id,
      device_id: row.deviceId,
      internal_name: row.device.internalName,
      device_machine: row.device.deviceMachine,
      summary: row.summary,
      app_version: row.appVersion,
      ios_version: row.iosVersion,
      bytes: row.bytes,
      created_at: row.createdAt,
    };
    const file = safeFile(loadConfig().dataDir, row.path);
    if (!file) return { ...meta, missing: true, body: null };
    const text = await readFile(file, "utf8");
    try {
      return { ...meta, missing: false, body: JSON.parse(text) as unknown };
    } catch {
      return { ...meta, missing: false, body: text };
    }
  }
}

function shanghaiToday(): [string, string] {
  const shifted = new Date(Date.now() + 8 * 60 * 60 * 1000);
  const start = Date.UTC(shifted.getUTCFullYear(), shifted.getUTCMonth(), shifted.getUTCDate()) - 8 * 60 * 60 * 1000;
  return [nowStamp(new Date(start)), nowStamp(new Date(start + 24 * 60 * 60 * 1000))];
}

function parsePayload(raw: string): unknown {
  try {
    return JSON.parse(raw) as unknown;
  } catch {
    return raw;
  }
}

function messageOf(payload: unknown): string {
  if (!payload || typeof payload !== "object" || Array.isArray(payload)) return "无文案";
  const message = (payload as { message?: unknown }).message;
  if (typeof message === "string" && message) return message;
  if (typeof message === "number" || typeof message === "boolean") return String(message);
  return "无文案";
}

function sizeText(payload: unknown): string {
  if (!payload || typeof payload !== "object" || Array.isArray(payload)) return "";
  const record = payload as { target_width?: unknown; target_height?: unknown; mode?: unknown };
  if (!record.target_width || !record.target_height) return "";
  const mode = typeof record.mode === "string" ? record.mode : "";
  return `${record.target_width} × ${record.target_height} ${mode}`.trim();
}
