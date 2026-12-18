import { createHash } from "node:crypto";
import { Prisma } from "@prisma/client";
import { mkdir, writeFile, unlink } from "node:fs/promises";
import path from "node:path";
import { HttpException, Inject, Injectable } from "@nestjs/common";
import { loadConfig } from "@carvista/config";
import type { FastifyRequest } from "fastify";
import { readForm, formInt } from "../common/form";
import { shareMediaType, safeFile } from "../common/files";
import { ImageRejected, validOriginal, validPreview } from "../common/images";
import { RateLimiter } from "../common/rate-limit";
import { canonicalUuid, clip, missingField } from "../common/text";
import { nowStamp } from "../common/time";
import { PrismaService } from "../prisma/prisma.module";

type ShareListRow = {
  id: string;
  title: string;
  description: string | null;
  author: string | null;
  width: number | bigint | null;
  height: number | bigint | null;
  likes: number | bigint;
  liked: number | bigint;
  comments: number | bigint;
  created_at: string;
  pinned: number | bigint;
};

@Injectable()
export class ShareService {
  constructor(
    @Inject(PrismaService) private readonly prisma: PrismaService,
    @Inject(RateLimiter) private readonly limiter: RateLimiter,
  ) {}

  async list(deviceId: string, base: string, sort = "likes") {
    if (!["likes", "latest", "comments"].includes(sort)) throw new HttpException("排序方式无效", 400);
    const ordering = sort === "latest" ? Prisma.sql`shares.created_at DESC, shares.id DESC`
      : sort === "comments" ? Prisma.sql`comments DESC, shares.created_at DESC, shares.id DESC`
      : Prisma.sql`likes DESC, shares.created_at DESC, shares.id DESC`;
    const rows = await this.prisma.$queryRaw<ShareListRow[]>`
      SELECT shares.id, shares.title, shares.description, shares.author, shares.width, shares.height, shares.created_at,
             EXISTS(SELECT 1 FROM v2_share_pins WHERE share_id = shares.id) AS pinned,
             max(0, shares.likes_offset + (SELECT count(*) FROM share_likes WHERE share_id = shares.id)) AS likes,
             EXISTS(SELECT 1 FROM share_likes WHERE share_id = shares.id AND device_id = ${deviceId}) AS liked,
             (SELECT count(*) FROM v2_share_comments WHERE share_id = shares.id) AS comments
      FROM shares
      WHERE shares.published = 1
      ORDER BY pinned DESC, (SELECT rowid FROM v2_share_pins WHERE share_id = shares.id) DESC, ${ordering}
      LIMIT 100
    `;
    return rows.map((row) => ({
      id: row.id,
      title: row.title,
      description: row.description || "",
      author: row.author || "",
      width: Number(row.width || 0),
      height: Number(row.height || 0),
      likes: Number(row.likes),
      comments: Number(row.comments),
      liked: Boolean(Number(row.liked)),
      pinned: Boolean(Number(row.pinned)),
      preview_url: `${base}/v1/shares/${row.id}/preview`,
      original_url: `${base}/v1/shares/${row.id}/original`,
      created_at: row.created_at,
    }));
  }

  async create(deviceId: string, request: FastifyRequest): Promise<{ ok: true; duplicate?: true }> {
    const form = await readForm(request);
    if (form.fields.id === undefined) throw missingField("id");
    if (!form.files.preview) throw missingField("preview");
    if (!form.files.original) throw missingField("original");
    if (this.limiter.limited(`shares:${deviceId}`, 30, 3600)) throw new HttpException("共享过于频繁", 429);
    let shareId = "";
    try {
      shareId = canonicalUuid(form.fields.id);
    } catch {
      throw new HttpException("共享信息不完整", 400);
    }
    const width = formInt(form.fields.width, 0);
    const height = formInt(form.fields.height, 0);
    if (width === null || height === null) {
      throw new HttpException(
        { detail: [{ type: "int_parsing", loc: ["body", width === null ? "width" : "height"], msg: "Input should be a valid integer" }] },
        422,
      );
    }
    if (width < 1 || height < 1 || width > 20000 || height > 20000) throw new HttpException("尺寸无效", 400);
    const existing = await this.prisma.share.findUnique({ where: { id: shareId }, select: { deviceId: true } });
    if (existing) {
      if (existing.deviceId !== deviceId) throw new HttpException("只能编辑自己共享的壁纸", 403);
      return { ok: true, duplicate: true };
    }
    try {
      await validPreview(form.files.preview.data);
      const suffix = await validOriginal(form.files.original.data);
      const folder = path.join(loadConfig().dataDir, "shares", shareId);
      await mkdir(folder, { recursive: true });
      const previewPath = path.join(folder, "preview.jpg");
      const originalPath = path.join(folder, `original${suffix}`);
      await writeFile(previewPath, form.files.preview.data);
      await writeFile(originalPath, form.files.original.data);
      await this.prisma.$executeRaw`
        INSERT OR IGNORE INTO shares
          (id, device_id, title, description, author, width, height, preview_path, original_path, created_at)
        VALUES (
          ${shareId}, ${deviceId}, ${clip(form.fields.title, 60) || "精选壁纸"}, ${clip(form.fields.description, 200)},
          ${clip(form.fields.author, 60)}, ${width}, ${height}, ${previewPath}, ${originalPath}, ${nowStamp()}
        )
      `;
      return { ok: true };
    } catch (error) {
      if (error instanceof ImageRejected) throw new HttpException(error.message, 400);
      throw error;
    }
  }

  async metadata(deviceId: string, shareId: string) {
    const row = await this.owned(deviceId, shareId);
    return { title: row.title, description: row.description || "", author: row.author || "" };
  }

  async update(deviceId: string, shareId: string, request: FastifyRequest): Promise<{ ok: true }> {
    const form = await readForm(request);
    if (form.fields.title === undefined) throw missingField("title");
    const title = clip(form.fields.title, 60);
    if (!title) throw new HttpException("请输入壁纸名称", 400);
    await this.owned(deviceId, shareId);
    await this.prisma.share.update({
      where: { id: shareId },
      data: {
        title,
        description: clip(form.fields.description, 200),
        author: clip(form.fields.author, 60),
      },
    });
    return { ok: true };
  }

  async remove(deviceId: string, shareId: string): Promise<{ ok: true }> {
    const paths = await this.prisma.$transaction(async (tx) => {
      const row = await tx.share.findUnique({ where: { id: shareId }, select: { deviceId: true, previewPath: true, originalPath: true } });
      if (!row) throw new HttpException("精选壁纸不存在", 404);
      if (row.deviceId !== deviceId) throw new HttpException("只能取消自己共享的壁纸", 403);
      await tx.$executeRaw`DELETE FROM v2_comment_likes WHERE comment_id IN (SELECT id FROM v2_share_comments WHERE share_id = ${shareId})`;
      await tx.$executeRaw`DELETE FROM v2_share_comments WHERE share_id = ${shareId}`;
      await tx.shareLike.deleteMany({ where: { shareId } });
      await tx.share.delete({ where: { id: shareId } });
      return [row.previewPath, row.originalPath];
    });
    for (const stored of paths) {
      const file = safeFile(loadConfig().dataDir, stored);
      if (file) await unlink(file).catch(() => undefined);
    }
    return { ok: true };
  }

  async like(deviceId: string, shareId: string): Promise<{ likes: number; liked: boolean }> {
    if (this.limiter.limited(`likes:${deviceId}`, 120, 3600)) throw new HttpException("点赞过于频繁", 429);
    return this.prisma.$transaction(async (tx) => {
      const rows = await tx.$queryRaw<{ likes_offset: number | bigint }[]>`
        SELECT likes_offset FROM shares WHERE id = ${shareId} AND published = 1
      `;
      if (!rows.length) throw new HttpException("Not Found", 404);
      const liked = await tx.shareLike.findUnique({ where: { shareId_deviceId: { shareId, deviceId } } });
      if (liked) {
        await tx.shareLike.delete({ where: { shareId_deviceId: { shareId, deviceId } } });
      } else {
        await tx.shareLike.create({ data: { shareId, deviceId, createdAt: nowStamp() } });
      }
      const count = await tx.shareLike.count({ where: { shareId } });
      return { likes: Math.max(0, count + Number(rows[0].likes_offset)), liked: !liked };
    });
  }

  async comments(shareId: string, offset = "0", deviceId = "") {
    const skip = Number(offset);
    if (!Number.isSafeInteger(skip) || skip < 0) throw new HttpException("分页参数无效", 400);
    if (!await this.prisma.share.findFirst({ where: { id: shareId, published: 1 } })) throw new HttpException("壁纸已下架或不存在", 404);
    const rows = await this.prisma.$queryRaw<{ id: string; device_id: string; body: string; created_at: string; likes: bigint; liked: bigint }[]>`
      SELECT c.id, c.device_id, c.body, c.created_at,
        (SELECT count(*) FROM v2_comment_likes l WHERE l.comment_id = c.id) AS likes,
        EXISTS(SELECT 1 FROM v2_comment_likes l WHERE l.comment_id = c.id AND l.device_id = ${deviceId}) AS liked
      FROM v2_share_comments c WHERE c.share_id = ${shareId}
      ORDER BY c.created_at DESC, c.rowid DESC LIMIT 51 OFFSET ${skip}`;
    return { items: rows.slice(0, 50).map(row => ({ id: row.id, body: row.body, created_at: row.created_at,
      author: `车友 ${createHash("sha256").update(row.device_id).digest("hex").slice(0, 8)}`,
      likes: Number(row.likes), liked: Boolean(Number(row.liked)) })),
      has_more: rows.length > 50 };
  }

  async likeComment(deviceId: string, shareId: string, commentId: string, desired: unknown) {
    if (typeof desired !== "boolean") throw new HttpException("点赞状态无效", 400);
    if (this.limiter.limited(`comment-likes:${deviceId}`, 120, 3600)) throw new HttpException("操作过于频繁，请稍后再试", 429);
    return this.prisma.$transaction(async tx => {
      const rows = await tx.$queryRaw<{id: string}[]>`SELECT c.id FROM v2_share_comments c JOIN shares s ON s.id = c.share_id WHERE c.id = ${commentId} AND c.share_id = ${shareId} AND s.published = 1`;
      if (!rows.length) throw new HttpException("评论不存在", 404);
      if (desired) await tx.$executeRaw`INSERT OR IGNORE INTO v2_comment_likes(comment_id, device_id, created_at) VALUES(${commentId}, ${deviceId}, ${nowStamp()})`;
      else await tx.$executeRaw`DELETE FROM v2_comment_likes WHERE comment_id = ${commentId} AND device_id = ${deviceId}`;
      const count = await tx.$queryRaw<{count: bigint}[]>`SELECT count(*) AS count FROM v2_comment_likes WHERE comment_id = ${commentId}`;
      return { likes: Number(count[0].count), liked: desired };
    });
  }

  async comment(deviceId: string, shareId: string, input: unknown) {
    const value = input as { id?: unknown; body?: unknown } | null;
    if (!value || typeof value.body !== "string" || !value.body.trim() || [...value.body.trim()].length > 500)
      throw new HttpException("请输入 1 至 500 字的评论", 400);
    let id: string;
    try { id = canonicalUuid(String(value.id ?? "")); } catch { throw new HttpException("评论标识无效", 400); }
    return this.prisma.$transaction(async tx => {
      if (!await tx.share.findFirst({ where: { id: shareId, published: 1 } })) throw new HttpException("壁纸已下架或不存在", 404);
      const existing = await tx.$queryRaw<{device_id: string; share_id: string; body: string}[]>`SELECT device_id, share_id, body FROM v2_share_comments WHERE id = ${id}`;
      if (existing.length) {
        if (existing[0].device_id !== deviceId || existing[0].share_id !== shareId || existing[0].body !== value.body!.toString().trim())
          throw new HttpException("评论标识已被使用", 409);
        return { ok: true };
      }
      if (this.limiter.limited(`comments:${deviceId}`, 30, 3600)) throw new HttpException("评论发送较频繁，请稍后再试", 429);
      await tx.$executeRaw`INSERT INTO v2_share_comments(id, share_id, device_id, body, created_at)
        VALUES(${id}, ${shareId}, ${deviceId}, ${value.body!.toString().trim()}, ${nowStamp()})`;
      return { ok: true };
    });
  }

  async media(shareId: string, kind: string): Promise<{ file: string; type: string }> {
    if (kind !== "preview" && kind !== "original") throw new HttpException("Not Found", 404);
    const row = await this.prisma.share.findFirst({
      where: { id: shareId, published: 1 },
      select: { previewPath: true, originalPath: true },
    });
    const stored = kind === "preview" ? row?.previewPath : row?.originalPath;
    const file = safeFile(loadConfig().dataDir, stored);
    if (!file) throw new HttpException("Not Found", 404);
    return { file, type: shareMediaType(file) };
  }

  private async owned(deviceId: string, shareId: string) {
    const row = await this.prisma.share.findUnique({
      where: { id: shareId },
      select: { title: true, description: true, author: true, deviceId: true },
    });
    if (!row) throw new HttpException("精选壁纸不存在", 404);
    if (row.deviceId !== deviceId) throw new HttpException("只能编辑自己共享的壁纸", 403);
    return row;
  }
}