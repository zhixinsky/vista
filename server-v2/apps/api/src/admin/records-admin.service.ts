import { Prisma } from "@prisma/client";
import { readFile, rmdir, unlink } from "node:fs/promises";
import path from "node:path";
import { HttpException, Inject, Injectable } from "@nestjs/common";
import { loadConfig } from "@carvista/config";
import { safeFile, shareMediaType } from "../common/files";
import { clip } from "../common/text";
import { PrismaService } from "../prisma/prisma.module";

const LIBRARY_INSTALL = "carvista-library";

type UserRow = {
  id: string;
  internal_name: string;
  device_model: string | null;
  device_machine: string | null;
  ios_version: string | null;
  app_version: string | null;
  first_seen: string;
  last_seen: string;
  apply_status: string;
  work_count: number | bigint;
  report_count: number | bigint;
  share_count: number | bigint;
  failure_count: number | bigint;
};

@Injectable()
export class RecordsAdminService {
  constructor(@Inject(PrismaService) private readonly prisma: PrismaService) {}

  async shares(page: number, pageSize: number, sort = "likes") {
    if (!["likes", "comments", "latest"].includes(sort)) throw new HttpException("排序方式无效", 400);
    const ordering = sort === "latest" ? Prisma.sql`shares.created_at DESC, shares.id DESC`
      : sort === "comments" ? Prisma.sql`comments DESC, shares.created_at DESC, shares.id DESC`
      : Prisma.sql`likes DESC, shares.created_at DESC, shares.id DESC`;
    const offset = (page - 1) * pageSize;
    const [total, rows] = await Promise.all([
      this.prisma.share.count(),
      this.prisma.$queryRaw<ShareListRow[]>(Prisma.sql`
        SELECT shares.id, shares.title, shares.description, shares.author, shares.width, shares.height,
               shares.created_at, shares.published, devices.internal_name,
               EXISTS(SELECT 1 FROM v2_share_pins WHERE share_id = shares.id) AS pinned,
               max(0, shares.likes_offset + (SELECT count(*) FROM share_likes WHERE share_id = shares.id)) AS likes,
               (SELECT count(*) FROM v2_share_comments WHERE share_id = shares.id) AS comments
        FROM shares JOIN devices ON devices.id = shares.device_id
        ORDER BY pinned DESC, (SELECT rowid FROM v2_share_pins WHERE share_id = shares.id) DESC, ${ordering}
        LIMIT ${pageSize} OFFSET ${offset}
      `),
    ]);
    return {
      ...pageBody(total, page, pageSize),
      items: rows.map((row) => ({
        id: row.id,
        title: row.title,
        description: row.description || "",
        author: row.author || "",
        width: row.width === null ? null : Number(row.width),
        height: row.height === null ? null : Number(row.height),
        created_at: row.created_at,
        published: Number(row.published),
        pinned: Boolean(Number(row.pinned)),
        internal_name: row.internal_name,
        likes: Number(row.likes),
        comments: Number(row.comments),
        preview_url: `/api/admin/shares/${row.id}/preview`,
        original_url: `/api/admin/shares/${row.id}/original`,
      })),
    };
  }

  async shareComments(shareId: string, page: number, pageSize: number) {
    await this.mustShare(shareId);
    const [counts, rows] = await Promise.all([
      this.prisma.$queryRaw<Array<{ count: bigint }>>`SELECT count(*) AS count FROM v2_share_comments WHERE share_id = ${shareId}`,
      this.prisma.$queryRaw<Array<{ id: string; body: string; created_at: string; internal_name: string }>>`
        SELECT c.id, c.body, c.created_at, d.internal_name FROM v2_share_comments c
        JOIN devices d ON d.id = c.device_id WHERE c.share_id = ${shareId}
        ORDER BY c.created_at DESC, c.rowid DESC LIMIT ${pageSize} OFFSET ${(page - 1) * pageSize}`,
    ]);
    return { ...pageBody(Number(counts[0].count), page, pageSize), items: rows };
  }

  async deleteShareComment(shareId: string, commentId: string) {
    const deleted = await this.prisma.$executeRaw`DELETE FROM v2_share_comments WHERE id = ${commentId} AND share_id = ${shareId}`;
    if (!deleted) throw new HttpException("评论不存在", 404);
    return { ok: true };
  }

  async pinShare(shareId: string, pinned: unknown) {
    if (typeof pinned !== "boolean") throw new HttpException("置顶状态无效", 400);
    await this.mustShare(shareId);
    if (pinned) await this.prisma.$executeRaw`INSERT OR IGNORE INTO v2_share_pins (share_id) VALUES (${shareId})`;
    else await this.prisma.$executeRaw`DELETE FROM v2_share_pins WHERE share_id = ${shareId}`;
    return { ok: true, pinned };
  }

  async publishShare(shareId: string, published: unknown) {
    const value =
      published === true ||
      published === "on" ||
      published === "1" ||
      published === 1
        ? 1
        : 0;
    await this.mustShare(shareId);
    await this.prisma.share.update({
      where: { id: shareId },
      data: { published: value },
    });
    return { ok: true as const, published: value };
  }

  async editShare(
    shareId: string,
    body: { title?: unknown; description?: unknown; likes?: unknown },
  ) {
    const title = clip(body.title, 60);
    if (!title) throw new HttpException("请输入壁纸名称", 400);
    const likes = displayLikes(body.likes);
    await this.prisma.$transaction(async (tx) => {
      const row = await tx.share.findUnique({
        where: { id: shareId },
        select: { id: true },
      });
      if (!row) throw new HttpException("精选壁纸不存在", 404);
      const count = await tx.shareLike.count({ where: { shareId } });
      await tx.share.update({
        where: { id: shareId },
        data: {
          title,
          description: clip(body.description, 200),
          likesOffset: likes - count,
        },
      });
    });
    return { ok: true as const };
  }

  async setLikes(shareId: string, likesValue: unknown) {
    const likes = displayLikes(likesValue);
    await this.prisma.$transaction(async (tx) => {
      const row = await tx.share.findUnique({
        where: { id: shareId },
        select: { id: true },
      });
      if (!row) throw new HttpException("精选壁纸不存在", 404);
      const count = await tx.shareLike.count({ where: { shareId } });
      await tx.share.update({
        where: { id: shareId },
        data: { likesOffset: likes - count },
      });
    });
    return { ok: true as const };
  }

  async setTitle(shareId: string, titleValue: unknown) {
    const title = clip(titleValue, 60);
    if (!title) throw new HttpException("请输入壁纸名称", 400);
    await this.mustShare(shareId);
    await this.prisma.share.update({ where: { id: shareId }, data: { title } });
    return { ok: true as const };
  }

  async deleteShare(shareId: string) {
    if (!safeId(shareId)) throw new HttpException("精选壁纸不存在", 404);
    const row = await this.prisma.share.findUnique({
      where: { id: shareId },
      select: { previewPath: true, originalPath: true },
    });
    await this.prisma.shareLike.deleteMany({ where: { shareId } });
    await this.prisma.share.deleteMany({ where: { id: shareId } });
    if (row) await removeShareFiles(shareId, row.previewPath, row.originalPath);
    return { ok: true as const };
  }

  async shareMedia(shareId: string, kind: "preview" | "original") {
    const row = await this.prisma.share.findUnique({
      where: { id: shareId },
      select: { previewPath: true, originalPath: true },
    });
    const stored = kind === "preview" ? row?.previewPath : row?.originalPath;
    const file = safeFile(loadConfig().dataDir, stored);
    if (!file) throw new HttpException("Not Found", 404);
    return {
      file,
      type: shareMediaType(file),
      suffix: path.extname(file).toLowerCase(),
    };
  }

  async users(page: number, pageSize: number) {
    const offset = (page - 1) * pageSize;
    const [total, rows] = await Promise.all([
      this.prisma.device.count({
        where: { installId: { not: LIBRARY_INSTALL } },
      }),
      this.prisma.$queryRaw<UserRow[]>`
        SELECT devices.id, devices.internal_name, devices.device_model, devices.device_machine,
               devices.ios_version, devices.app_version, devices.first_seen, devices.last_seen,
               CASE
                 WHEN EXISTS (
                   SELECT 1 FROM events WHERE events.device_id = devices.id AND events.type = 'apply_result' AND events.ok = 1
                 ) THEN '成功'
                 WHEN EXISTS (
                   SELECT 1 FROM events WHERE events.device_id = devices.id AND events.type = 'apply_result'
                 ) THEN '失败'
                 ELSE '未尝试'
               END AS apply_status,
               (SELECT COUNT(*) FROM works WHERE works.device_id = devices.id) AS work_count,
               (SELECT COUNT(*) FROM reports WHERE reports.device_id = devices.id) AS report_count,
               (SELECT COUNT(*) FROM shares WHERE shares.device_id = devices.id) AS share_count,
               (SELECT COUNT(*) FROM events WHERE events.device_id = devices.id AND events.ok = 0) AS failure_count
        FROM devices
        WHERE devices.install_id != ${LIBRARY_INSTALL}
        ORDER BY devices.last_seen DESC, devices.id ASC
        LIMIT ${pageSize} OFFSET ${offset}
      `,
    ]);
    return { ...pageBody(total, page, pageSize), items: rows.map(userJson) };
  }

  async user(deviceId: string) {
    const row = await this.userRow(deviceId);
    const install = await this.prisma.device.findUnique({
      where: { id: deviceId },
      select: { installId: true },
    });
    const profiles = await this.prisma.$queryRaw<
      Array<{ ios_build: string; system_label: string }>
    >`
      SELECT COALESCE(p.ios_build,'') AS ios_build,
      CASE WHEN v.build IS NOT NULL THEN v.version || CASE v.stage WHEN 'beta' THEN ' Beta ' || v.sequence WHEN 'rc' THEN ' RC' || CASE WHEN v.sequence > 0 THEN ' ' || v.sequence ELSE '' END ELSE ' 正式版' END
      ELSE COALESCE(NULLIF(d.ios_version,''),'未知版本') || ' · 阶段未知' END AS system_label
      FROM devices d LEFT JOIN v2_device_profiles p ON p.device_id = d.id LEFT JOIN v2_system_versions v ON v.build = p.ios_build WHERE d.id = ${deviceId}`;
    const latest = await this.prisma.event.findFirst({
      where: { deviceId, type: "apply_result" },
      orderBy: [{ at: "desc" }, { id: "desc" }],
      select: { ok: true },
    });
    return {
      ...row,
      ...profiles[0],
      apply_status: !latest
        ? "未尝试"
        : latest.ok === 1
          ? "成功"
          : latest.ok === 0
            ? "失败"
            : "未知",
      install_id: install?.installId ?? "",
    };
  }

  async userWorks(deviceId: string, page: number, pageSize: number) {
    await this.userRow(deviceId);
    const where = { deviceId };
    const [total, rows] = await Promise.all([
      this.prisma.work.count({ where }),
      this.prisma.work.findMany({
        where,
        orderBy: { createdAt: "desc" },
        skip: (page - 1) * pageSize,
        take: pageSize,
      }),
    ]);
    return {
      ...pageBody(total, page, pageSize),
      items: rows.map((row) => ({
        id: row.id,
        width: row.width,
        height: row.height,
        mode: row.mode,
        source: row.source,
        source_asset_id: row.sourceAssetId,
        created_at: row.createdAt,
        preview_url: `/api/admin/works/${row.id}/preview`,
        original_url: row.originalPath
          ? `/api/admin/works/${row.id}/original`
          : null,
      })),
    };
  }

  async userReports(deviceId: string, page: number, pageSize: number) {
    await this.userRow(deviceId);
    const where = { deviceId };
    const [total, rows] = await Promise.all([
      this.prisma.report.count({ where }),
      this.prisma.report.findMany({
        where,
        orderBy: { createdAt: "desc" },
        skip: (page - 1) * pageSize,
        take: pageSize,
      }),
    ]);
    return {
      ...pageBody(total, page, pageSize),
      items: rows.map((row) => ({
        id: row.id,
        summary: row.summary,
        app_version: row.appVersion,
        ios_version: row.iosVersion,
        bytes: row.bytes,
        created_at: row.createdAt,
      })),
    };
  }

  async report(deviceId: string, reportId: string) {
    await this.userRow(deviceId);
    const row = await this.prisma.report.findFirst({
      where: { id: reportId, deviceId },
    });
    if (!row) throw new HttpException("Not Found", 404);
    const meta = {
      id: row.id,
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

  async userEvents(
    deviceId: string,
    page: number,
    pageSize: number,
    type: string | undefined,
    ok: string | undefined,
  ) {
    await this.userRow(deviceId);
    const where = {
      deviceId,
      ...(type ? { type } : {}),
      ...(ok === "1"
        ? { ok: 1 }
        : ok === "0"
          ? { ok: 0 }
          : ok === "null"
            ? { ok: null }
            : {}),
    };
    const [total, rows] = await Promise.all([
      this.prisma.event.count({ where }),
      this.prisma.event.findMany({
        where,
        orderBy: { at: "desc" },
        skip: (page - 1) * pageSize,
        take: pageSize,
      }),
    ]);
    return {
      ...pageBody(total, page, pageSize),
      items: rows.map((row) => ({
        id: row.id,
        type: row.type,
        ok: row.ok,
        at: row.at,
        app_version: row.appVersion,
        ios_version: row.iosVersion,
        payload: parsePayload(row.payload),
      })),
    };
  }

  async userShares(deviceId: string, page: number, pageSize: number) {
    await this.userRow(deviceId);
    return this.deviceShares(deviceId, page, pageSize, false);
  }

  async userLikes(deviceId: string, page: number, pageSize: number) {
    await this.userRow(deviceId);
    const offset = (page - 1) * pageSize;
    const [total, rows] = await Promise.all([
      this.prisma.shareLike.count({ where: { deviceId } }),
      this.prisma.$queryRaw<LikedShareRow[]>`
        SELECT shares.id, shares.title, shares.published, share_likes.created_at,
               max(0, shares.likes_offset + (SELECT count(*) FROM share_likes AS all_likes WHERE all_likes.share_id = shares.id)) AS likes
        FROM share_likes JOIN shares ON shares.id = share_likes.share_id
        WHERE share_likes.device_id = ${deviceId}
        ORDER BY share_likes.created_at DESC
        LIMIT ${pageSize} OFFSET ${offset}
      `,
    ]);
    return {
      ...pageBody(total, page, pageSize),
      items: rows.map((row) => ({
        id: row.id,
        title: row.title,
        published: Number(row.published),
        likes: Number(row.likes),
        created_at: row.created_at,
      })),
    };
  }

  async works(page: number, pageSize: number, author = "", dateFrom = "", dateTo = "") {
    const dateBoundary = (value: string, nextDay: boolean): string | undefined => {
      if (!value) return undefined;
      if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) throw new HttpException("日期格式无效", 400);
      const timestamp = Date.parse(`${value}T00:00:00+08:00`);
      if (!Number.isFinite(timestamp) || new Date(timestamp + 8 * 3600000).toISOString().slice(0, 10) !== value)
        throw new HttpException("日期无效", 400);
      return new Date(timestamp + (nextDay ? 86400000 : 0)).toISOString().replace(".000Z", "Z");
    };
    if (dateFrom && dateTo && dateFrom > dateTo) throw new HttpException("开始日期不能晚于结束日期", 400);
    const start = dateBoundary(dateFrom, false), end = dateBoundary(dateTo, true);
    const search = author.trim().slice(0, 100);
    const where = {
      ...(search ? { device: { internalName: { contains: search } } } : {}),
      ...(start || end ? { createdAt: { ...(start ? { gte: start } : {}), ...(end ? { lt: end } : {}) } } : {}),
    };
    const [total, rows] = await Promise.all([
      this.prisma.work.count({ where }),
      this.prisma.work.findMany({
        where,
        orderBy: [{ createdAt: "desc" }, { id: "desc" }],
        skip: (page - 1) * pageSize,
        take: pageSize,
        include: { device: { select: { internalName: true } } },
      }),
    ]);
    return {
      ...pageBody(total, page, pageSize),
      items: rows.map((row) => ({
        id: row.id,
        internal_name: row.device.internalName,
        width: row.width,
        height: row.height,
        mode: row.mode,
        source: row.source,
        created_at: row.createdAt,
        preview_url: `/api/admin/works/${row.id}/preview`,
        original_url: row.originalPath
          ? `/api/admin/works/${row.id}/original`
          : null,
      })),
    };
  }

  async workMedia(workId: string, kind: "preview" | "original") {
    const row = await this.prisma.work.findUnique({
      where: { id: workId },
      select: {
        previewPath: true,
        originalPath: true,
        width: true,
        height: true,
      },
    });
    const stored = kind === "preview" ? row?.previewPath : row?.originalPath;
    const file = safeFile(loadConfig().dataDir, stored);
    if (!file || !row) throw new HttpException("Not Found", 404);
    const suffix = path.extname(file).toLowerCase();
    return {
      file,
      type: kind === "preview" ? "image/jpeg" : shareMediaType(file),
      filename: `carvista-${row.width ?? 0}x${row.height ?? 0}${suffix || ".jpg"}`,
    };
  }

  private async deviceShares(
    deviceId: string,
    page: number,
    pageSize: number,
    likedOnly: boolean,
  ) {
    void likedOnly;
    const where = { deviceId };
    const offset = (page - 1) * pageSize;
    const [total, rows] = await Promise.all([
      this.prisma.share.count({ where }),
      this.prisma.$queryRaw<ShareListRow[]>`
        SELECT shares.id, shares.title, shares.description, shares.author, shares.published, shares.created_at,
               devices.internal_name,
               max(0, shares.likes_offset + (SELECT count(*) FROM share_likes WHERE share_id = shares.id)) AS likes
        FROM shares JOIN devices ON devices.id = shares.device_id
        WHERE shares.device_id = ${deviceId}
        ORDER BY shares.created_at DESC
        LIMIT ${pageSize} OFFSET ${offset}
      `,
    ]);
    return {
      ...pageBody(total, page, pageSize),
      items: rows.map((row) => ({
        id: row.id,
        title: row.title,
        description: row.description || "",
        author: row.author || "",
        published: Number(row.published),
        likes: Number(row.likes),
        created_at: row.created_at,
        preview_url: `/api/admin/shares/${row.id}/preview`,
      })),
    };
  }

  private async userRow(deviceId: string) {
    const rows = await this.prisma.$queryRaw<UserRow[]>`
      SELECT devices.id, devices.internal_name, devices.device_model, devices.device_machine,
             devices.ios_version, devices.app_version, devices.first_seen, devices.last_seen,
             CASE
               WHEN EXISTS (
                 SELECT 1 FROM events WHERE events.device_id = devices.id AND events.type = 'apply_result' AND events.ok = 1
               ) THEN '成功'
               WHEN EXISTS (
                 SELECT 1 FROM events WHERE events.device_id = devices.id AND events.type = 'apply_result'
               ) THEN '失败'
               ELSE '未尝试'
             END AS apply_status,
             (SELECT COUNT(*) FROM works WHERE works.device_id = devices.id) AS work_count,
             (SELECT COUNT(*) FROM reports WHERE reports.device_id = devices.id) AS report_count,
             (SELECT COUNT(*) FROM shares WHERE shares.device_id = devices.id) AS share_count,
             (SELECT COUNT(*) FROM events WHERE events.device_id = devices.id AND events.ok = 0) AS failure_count
      FROM devices
      WHERE devices.id = ${deviceId} AND devices.install_id != ${LIBRARY_INSTALL}
    `;
    if (!rows.length) throw new HttpException("Not Found", 404);
    return userJson(rows[0]);
  }

  private async mustShare(shareId: string) {
    const row = await this.prisma.share.findUnique({
      where: { id: shareId },
      select: { id: true },
    });
    if (!row) throw new HttpException("精选壁纸不存在", 404);
  }
}

type ShareListRow = {
  id: string;
  title: string;
  description?: string | null;
  author?: string | null;
  width?: number | bigint | null;
  height?: number | bigint | null;
  created_at: string;
  published: number | bigint;
  internal_name?: string;
  likes: number | bigint;
  comments: number | bigint;
  pinned?: number | bigint;
};

type LikedShareRow = {
  id: string;
  title: string;
  published: number | bigint;
  created_at: string;
  likes: number | bigint;
};

export function paging(
  pageRaw?: string,
  sizeRaw?: string,
): { page: number; pageSize: number } {
  const page = Number(pageRaw);
  const pageSize = Number(sizeRaw);
  return {
    page: Number.isInteger(page) && page > 0 ? page : 1,
    pageSize:
      Number.isInteger(pageSize) && pageSize > 0 ? Math.min(pageSize, 100) : 50,
  };
}

function pageBody(total: number, page: number, pageSize: number) {
  return { total, page, page_size: pageSize };
}

function userJson(row: UserRow) {
  return {
    id: row.id,
    internal_name: row.internal_name,
    device_model: row.device_model,
    device_machine: row.device_machine,
    ios_version: row.ios_version,
    app_version: row.app_version,
    first_seen: row.first_seen,
    last_seen: row.last_seen,
    apply_status: row.apply_status,
    work_count: Number(row.work_count),
    report_count: Number(row.report_count),
    share_count: Number(row.share_count),
    failure_count: Number(row.failure_count),
  };
}

function displayLikes(value: unknown): number {
  const likes =
    typeof value === "number"
      ? value
      : typeof value === "string" && /^-?\d+$/.test(value)
        ? Number(value)
        : Number.NaN;
  if (!Number.isInteger(likes) || likes < 0 || likes > 1_000_000_000) {
    throw new HttpException("点赞数需在 0 到 1000000000 之间", 400);
  }
  return likes;
}

function parsePayload(raw: string): unknown {
  try {
    return JSON.parse(raw) as unknown;
  } catch {
    return raw;
  }
}

function safeId(value: string): boolean {
  return (
    value.length > 0 &&
    !value.includes("/") &&
    !value.includes("\\") &&
    !value.includes("..")
  );
}

async function removeShareFiles(
  shareId: string,
  preview: string,
  original: string,
): Promise<void> {
  for (const stored of [preview, original]) {
    const file = safeFile(loadConfig().dataDir, stored);
    if (file) await unlink(file).catch(() => undefined);
  }
  await rmdir(path.join(loadConfig().dataDir, "shares", shareId)).catch(
    (error: NodeJS.ErrnoException) => {
      if (error.code !== "ENOENT") throw error;
    },
  );
}
