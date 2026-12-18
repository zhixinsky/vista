import { mkdir, unlink, writeFile } from "node:fs/promises";
import path from "node:path";
import { HttpException, Inject, Injectable } from "@nestjs/common";
import { loadConfig } from "@carvista/config";
import sharp from "sharp";
import type { FastifyRequest } from "fastify";
import { SUPPORT_QR_URL, supportQrFile, supportQrUrl } from "../common/app-config";
import { safeFile } from "../common/files";
import { readForm } from "../common/form";
import { ImageRejected, inspectUpload } from "../common/images";
import { nowStamp } from "../common/time";
import { PrismaService } from "../prisma/prisma.module";

const LIBRARY_INSTALL = "carvista-library";
const PRUNE_DAYS = 180;

type StoredFile = { preview_path: string | null; original_path: string | null };

@Injectable()
export class SettingsAdminService {
  constructor(@Inject(PrismaService) private readonly prisma: PrismaService) {}

  async restoreConfig() {
    const rows = await this.prisma.$queryRaw<Array<{ groups_json: string; updated_at: string }>>`SELECT groups_json, updated_at FROM v2_restore_config WHERE id = 1`;
    return { groups: rows.length ? JSON.parse(rows[0].groups_json) : [], updated_at: rows[0]?.updated_at ?? null };
  }

  async saveRestoreConfig(groups: unknown) {
    const allowed = new Set(["Black", "Blue", "Brown", "DarkBlue", "Green", "Grey", "Hero", "Lilac", "Purple", "Red", "Teal"]);
    if (!Array.isArray(groups) || groups.length !== 6 || groups.some(group => typeof group !== "string" || !allowed.has(group)) || new Set(groups).size !== 6)
      throw new HttpException("请选择六组不同的默认壁纸", 400);
    const json = JSON.stringify(groups), stamp = nowStamp();
    await this.prisma.$executeRaw`INSERT INTO v2_restore_config(id, groups_json, updated_at) VALUES(1, ${json}, ${stamp})
      ON CONFLICT(id) DO UPDATE SET groups_json = excluded.groups_json, updated_at = excluded.updated_at`;
    return { groups, updated_at: stamp };
  }

  async preview() {
    const cutoff = cutoffStamp();
    const counts = await this.counts(cutoff);
    return { days: PRUNE_DAYS, cutoff, ...counts };
  }

  async supportQr() {
    return { supportQrUrl: supportQrUrl() };
  }

  async saveSupportQr(request: FastifyRequest) {
    const form = await readForm(request);
    const upload = form.files.file;
    if (!upload) throw new HttpException("请选择赞赏码图片", 400);
    let size: { width: number; height: number };
    try {
      size = await inspectUpload(upload.data);
    } catch (error) {
      if (error instanceof ImageRejected) throw new HttpException(error.message, 400);
      throw error;
    }
    if (size.width !== size.height) throw new HttpException("赞赏码必须是正方形图片", 400);
    const file = supportQrFile();
    await mkdir(path.dirname(file), { recursive: true });
    await writeFile(file, await sharp(upload.data, { failOn: "error" }).png().toBuffer());
    return { supportQrUrl: SUPPORT_QR_URL };
  }

  async removeSupportQr() {
    try {
      await unlink(supportQrFile());
    } catch {
      throw new HttpException("Not Found", 404);
    }
    return { supportQrUrl: null };
  }

  async prune(confirm: unknown) {
    if (confirm !== true) throw new HttpException("请先确认清理", 400);
    const cutoff = cutoffStamp();
    const [works, reports, shares] = await Promise.all([
      this.prisma.work.findMany({
        where: { createdAt: { lt: cutoff } },
        select: { previewPath: true, originalPath: true },
      }),
      this.prisma.report.findMany({ where: { createdAt: { lt: cutoff } }, select: { path: true } }),
      this.prisma.$queryRaw<StoredFile[]>`
        SELECT preview_path, original_path FROM shares
        WHERE created_at < ${cutoff}
          AND device_id NOT IN (SELECT id FROM devices WHERE install_id = ${LIBRARY_INSTALL})
      `,
    ]);
    const counts = await this.prisma.$transaction(async (tx) => {
      const removed = {
        works: (await tx.work.deleteMany({ where: { createdAt: { lt: cutoff } } })).count,
        events: (await tx.event.deleteMany({ where: { at: { lt: cutoff } } })).count,
        reports: (await tx.report.deleteMany({ where: { createdAt: { lt: cutoff } } })).count,
        shares: await tx.$executeRaw`
          DELETE FROM shares
          WHERE created_at < ${cutoff}
            AND device_id NOT IN (SELECT id FROM devices WHERE install_id = ${LIBRARY_INSTALL})
        `,
      };
      await tx.$executeRaw`
        DELETE FROM share_likes
        WHERE share_id NOT IN (SELECT id FROM shares)
      `;
      return removed;
    });
    await removeFiles([
      ...works.flatMap((row) => [row.previewPath, row.originalPath]),
      ...reports.map((row) => row.path),
      ...shares.flatMap((row) => [row.preview_path, row.original_path]),
    ]);
    return { days: PRUNE_DAYS, cutoff, works: counts.works, events: counts.events, reports: counts.reports, shares: Number(counts.shares) };
  }

  private async counts(cutoff: string) {
    const [works, events, reports, shares] = await Promise.all([
      this.prisma.work.count({ where: { createdAt: { lt: cutoff } } }),
      this.prisma.event.count({ where: { at: { lt: cutoff } } }),
      this.prisma.report.count({ where: { createdAt: { lt: cutoff } } }),
      this.prisma.$queryRaw<[{ count: number | bigint }]>`
        SELECT count(*) AS count FROM shares
        WHERE created_at < ${cutoff}
          AND device_id NOT IN (SELECT id FROM devices WHERE install_id = ${LIBRARY_INSTALL})
      `,
    ]);
    return { works, events, reports, shares: Number(shares[0]?.count ?? 0) };
  }
}

function cutoffStamp(): string {
  return nowStamp(new Date(Date.now() - PRUNE_DAYS * 24 * 60 * 60 * 1000));
}

async function removeFiles(stored: Array<string | null>): Promise<void> {
  const root = loadConfig().dataDir;
  for (const item of stored) {
    const file = safeFile(root, item);
    if (file) await unlink(file).catch(() => undefined);
  }
}
