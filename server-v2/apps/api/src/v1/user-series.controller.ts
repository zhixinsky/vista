import type { Prisma } from "@prisma/client";
import { DEFAULT_SERIES_NAMES } from "../common/series";
import { createHash, randomUUID } from "node:crypto";
import { readFile, rm } from "node:fs/promises";
import path from "node:path";
import { Body, Controller, Delete, Get, Header, HttpException, Inject, Param, Patch, Post, Req, Res } from "@nestjs/common";
import { loadConfig } from "@carvista/config";
import type { FastifyReply, FastifyRequest } from "fastify";
import { GalleryAdminService } from "../admin/gallery-admin.service";
import { readForm } from "../common/form";
import { ImageRejected } from "../common/images";
import { clip } from "../common/text";
import { PrismaService } from "../prisma/prisma.module";
import { DeviceService } from "./device.service";

const seriesTitleLimit = 12;
const titleSegmenter = new Intl.Segmenter(undefined, { granularity: "grapheme" });

function checkTitleLength(title: string) {
  let length = 0;
  for (const { segment } of titleSegmenter.segment(title)) {
    length += /^[\x00-\x7F]+$/.test(segment) ? 1 : 2;
    if (length > seriesTitleLimit) throw new HttpException("系列名称最多 6 个中文或 12 个英文、数字", 400);
  }
}

@Controller("v1/my-series")
export class UserSeriesController {
  constructor(
    @Inject(PrismaService) private readonly db: PrismaService,
    @Inject(DeviceService) private readonly devices: DeviceService,
    @Inject(GalleryAdminService) private readonly assets: GalleryAdminService,
  ) {}

  @Get()
  @Header("Cache-Control", "no-store")
  async list(@Req() request: FastifyRequest) {
    const { id: ownerId } = await this.devices.require(request);
    const rows = await this.db.userSeries.findMany({ where: { ownerId }, orderBy: { slot: "asc" }, include: { category: true } });
    return { items: await Promise.all(rows.map(async ({ author, category, ownerPublished }) => ({
      id: category.id,
      title: category.title,
      author,
      parent_id: category.parentId,
      published: category.published,
      owner_published: ownerPublished,
      items: await this.db.asset.findMany({
        where: { collection: category.id },
        orderBy: [{ sortOrder: "asc" }, { id: "asc" }],
        select: { id: true, title: true, published: true, width: true, height: true },
      }),
    }))) };
  }

  @Post()
  async create(@Req() request: FastifyRequest, @Body() body: {
    title?: unknown; author?: unknown; parent_id?: unknown; upload_key?: unknown;
  }) {
    const { id: ownerId } = await this.devices.require(request);
    const parentId = typeof body?.parent_id === "string" ? body.parent_id : undefined;
    return this.db.$transaction(async tx => {
      await tx.$executeRaw`UPDATE devices SET id = id WHERE id = ${ownerId}`;
      const id = await this.createSeries(tx, ownerId, body?.title, body?.author, parentId, this.requestedId(body?.upload_key));
      return { id };
    });
  }

  @Post("upload")
  async upload(@Req() request: FastifyRequest) {
    const { id: ownerId } = await this.devices.require(request);
    const form = await readForm(request);
    const file = form.files.file;
    const title = clip(form.fields.title, 60);
    const author = clip(form.fields.author, 40);
    const parentId = form.fields.parent_id ?? "";
    const existingId = form.fields.series_id;
    const requestedId = this.requestedId(form.fields.upload_key);
    if (!file) throw new HttpException("请选择壁纸", 400);
    if (!existingId && !parentId) throw new HttpException("请选择系列壁纸分类", 400);
    let insertedId: string | undefined;
    try {
      return await this.db.$transaction(async tx => {
        // Start with a write so quota and ownership checks share the SQLite write lock.
        await tx.$executeRaw`UPDATE devices SET id = id WHERE id = ${ownerId}`;
        const previous = requestedId && await tx.userSeries.findFirst({ where: { categoryId: requestedId, ownerId } });
        let seriesId = existingId || (previous ? previous.categoryId : undefined);
        if (seriesId) {
          const series = await tx.userSeries.findFirst({ where: { categoryId: seriesId, ownerId } });
          if (!series) throw new HttpException("系列不存在", 404);
          const digest = createHash("sha256").update(file.data).digest("hex");
          const duplicate = await tx.asset.findFirst({ where: { collection: seriesId, contentHash: digest } });
          if (duplicate) return { id: seriesId };
        } else {
          seriesId = await this.createSeries(tx, ownerId, title, author, parentId, requestedId);
        }
        const name = path.parse(file.filename).name;
        const assetTitle = clip(name.replace(/^wallpaper-/, "壁纸-"), 60) || "壁纸";
        const result = await this.assets.insertAsset(seriesId, assetTitle, file.filename, file.data, 1, false, tx);
        if (typeof result === "object") insertedId = result.id;
        return { id: seriesId };
      }, { timeout: 20000 });
    } catch (error) {
      if (insertedId) await rm(path.join(loadConfig().dataDir, "media", insertedId), { recursive: true, force: true });
      if (error instanceof ImageRejected) throw new HttpException(error.message, 400);
      throw error;
    }
  }

  private requestedId(key: unknown) {
    return typeof key === "string" && /^[a-f0-9-]{36}$/.test(key) ? `user-series-${key}` : undefined;
  }

  private async createSeries(tx: Prisma.TransactionClient, ownerId: string, rawTitle: unknown, rawAuthor: unknown,
    parentId?: string, requestedId?: string) {
    const title = clip(rawTitle, 60);
    const author = clip(rawAuthor, 40);
    if (!title || !author) throw new HttpException("请填写作者和系列名称", 400);
    if (DEFAULT_SERIES_NAMES.includes(title)) throw new HttpException("请使用其他系列名称", 400);
    checkTitleLength(title);
    if (requestedId) {
      const previous = await tx.userSeries.findFirst({ where: { categoryId: requestedId, ownerId } });
      if (previous) return previous.categoryId;
    }
    const parent = await tx.galleryCategory.findFirst({
      where: { id: parentId, kind: "series", parentId: null, published: 1, hidden: 0 },
      orderBy: [{ sortOrder: "asc" }, { id: "asc" }],
    });
    if (!parent) throw new HttpException("系列壁纸分类暂不可投稿", 404);
    const slots = await tx.userSeries.findMany({ where: { ownerId }, select: { slot: true } });
    const slot = [1, 2, 3].find(value => !slots.some(entry => entry.slot === value));
    if (!slot) throw new HttpException("每个用户最多创建 3 个系列", 409);
    const duplicate = await tx.galleryCategory.findFirst({ where: { parentId: parent.id, title } });
    if (duplicate) throw new HttpException("该系列名称已存在", 409);
    const order = await tx.galleryCategory.aggregate({ where: { parentId: parent.id }, _max: { sortOrder: true } });
    const id = requestedId ?? `user-series-${randomUUID()}`;
    await tx.galleryCategory.create({
      data: { id, title, kind: "catalog", sortOrder: (order._max.sortOrder ?? 0) + 1, hidden: 0, published: 1,
        parentId: parent.id, seriesOwner: { create: { ownerId, slot, author, ownerPublished: 0 } } },
    });
    return id;
  }

  @Patch(":id/visibility")
  async setVisibility(@Req() request: FastifyRequest, @Param("id") id: string, @Body() body: { published?: unknown }) {
    const { id: ownerId } = await this.devices.require(request);
    if (typeof body?.published !== "boolean") throw new HttpException("请指定系列是否上架", 400);
    const result = await this.db.userSeries.updateMany({
      where: { categoryId: id, ownerId },
      data: { ownerPublished: body.published ? 1 : 0 },
    });
    if (!result.count) throw new HttpException("系列不存在", 404);
    return { ok: true };
  }

  @Patch(":id")
  async rename(@Req() request: FastifyRequest, @Param("id") id: string, @Body() body: { title?: unknown; author?: unknown }) {
    const { id: ownerId } = await this.devices.require(request);
    const title = clip(body?.title, 60);
    const author = clip(body?.author, 40);
    if (!title || !author) throw new HttpException("请填写作者和系列名称", 400);
    if (DEFAULT_SERIES_NAMES.includes(title)) throw new HttpException("请使用其他系列名称", 400);
    await this.db.$transaction(async tx => {
      await tx.$executeRaw`UPDATE devices SET id = id WHERE id = ${ownerId}`;
      const series = await tx.userSeries.findFirst({ where: { categoryId: id, ownerId }, include: { category: true } });
      if (!series) throw new HttpException("系列不存在", 404);
      if (series.category.title === title && series.author === author) return;
      if (series.category.title !== title) checkTitleLength(title);
      if (await tx.galleryCategory.findFirst({ where: { parentId: series.category.parentId, title, id: { not: id } } })) {
        throw new HttpException("该系列名称已存在", 409);
      }
      await tx.userSeries.update({ where: { categoryId: id }, data: { author, category: { update: { title } } } });
    });
    return { ok: true };
  }

  @Delete(":id")
  async deleteSeries(@Req() request: FastifyRequest, @Param("id") id: string) {
    const { id: ownerId } = await this.devices.require(request);
    return this.assets.deleteCategory(id, ownerId);
  }

  @Delete(":id/assets/:assetId")
  async deleteAsset(@Req() request: FastifyRequest, @Param("id") id: string, @Param("assetId") assetId: string) {
    const { id: ownerId } = await this.devices.require(request);
    if (!await this.db.userSeries.findFirst({ where: { categoryId: id, ownerId } })) throw new HttpException("系列不存在", 404);
    return this.assets.remove(assetId, id);
  }

  @Get(":id/assets/:assetId/preview")
  async preview(@Req() request: FastifyRequest, @Param("id") id: string, @Param("assetId") assetId: string, @Res() reply: FastifyReply) {
    const { id: ownerId } = await this.devices.require(request);
    const series = await this.db.userSeries.findFirst({ where: { categoryId: id, ownerId } });
    const asset = series && await this.db.asset.findFirst({
      where: { id: assetId, collection: id }, select: { id: true },
    });
    if (!asset) throw new HttpException("壁纸不存在", 404);
    const preview = await this.assets.media(asset.id, "preview");
    reply.header("cache-control", "private, no-store").header("content-type", preview.type).send(await readFile(preview.file));
  }
}
