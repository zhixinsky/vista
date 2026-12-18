import type { Prisma } from "@prisma/client";
import { createHash, randomUUID } from "node:crypto";
import { mkdir, rm, writeFile } from "node:fs/promises";
import path from "node:path";
import { HttpException, Inject, Injectable } from "@nestjs/common";
import { loadConfig } from "@carvista/config";
import type { FastifyRequest } from "fastify";
import { readForm, readMultipartList } from "../common/form";
import { safeFile } from "../common/files";
import { ImageRejected, inspectUpload, writePreview } from "../common/images";
import { clip, missingField } from "../common/text";
import { nowStamp } from "../common/time";
import { ensureDefaultSeries, findDefaultSeries } from "../common/series";
import { PrismaService } from "../prisma/prisma.module";

const UPLOAD_KINDS = ["catalog", "buick", "test", "stock", "series"];

@Injectable()
export class GalleryAdminService {
  constructor(@Inject(PrismaService) private readonly prisma: PrismaService) {}

  async list(collection: string) {
    const category = await this.catalogCategory(collection, false);
    if (!category && collection !== "builtin") throw new HttpException("Not Found", 404);
    const rows = await this.prisma.asset.findMany({
      where: { collection },
      orderBy: [{ sortOrder: "asc" }, { createdAt: "asc" }],
    });
    const groups = category ? await this.groups(collection) : [];
    const parent = category?.parentId
      ? await this.prisma.galleryCategory.findUnique({ where: { id: category.parentId } })
      : null;
    return {
      collection: category ? categoryJson(category) : builtinCollection(),
      parent: parent ? categoryJson(parent) : null,
      can_folders: Boolean(category && (!category.parentId
        ? category.kind === "catalog" || category.kind === "series"
        : (await findDefaultSeries(this.prisma, category.parentId))?.id === category.id)),
      groups,
      items: rows.map((row) => ({
        id: row.id,
        title: row.title,
        sort_order: row.sortOrder,
        published: row.published,
        width: row.width,
        height: row.height,
        bytes: row.bytes,
        content_hash: row.contentHash,
        created_at: row.createdAt,
        updated_at: row.updatedAt,
        preview_url: `/api/admin/assets/${row.id}/preview`,
        original_url: `/api/admin/assets/${row.id}/original`,
      })),
    };
  }

  async create(request: FastifyRequest) {
    const form = await readForm(request);
    if (form.fields.collection === undefined) throw missingField("collection");
    if (form.fields.title === undefined) throw missingField("title");
    if (!form.files.file) throw missingField("file");
    const collection = form.fields.collection;
    const allowed = await this.catalogCategory(collection, true);
    if (!allowed && collection !== "builtin") throw new HttpException("分类不存在或不支持上传", 400);
    const title = clip(form.fields.title, 60);
    if (!title) throw new HttpException("请填写名称", 400);
    const published = publishedFlag(form.fields.published);
    try {
      const target = allowed?.kind === "series" && !allowed.parentId
        ? (await ensureDefaultSeries(this.prisma, collection)).id : collection;
      return await this.insertAsset(target, title, form.files.file.filename, form.files.file.data, published, false);
    } catch (error) {
      if (error instanceof ImageRejected) throw new HttpException(error.message, 400);
      throw error;
    }
  }

  async batch(request: FastifyRequest) {
    const form = await readMultipartList(request);
    const collection = form.fields.collection?.[0] ?? "";
    const mode = form.fields.mode?.[0] ?? "files";
    const uploads = form.files.filter((file) => file.fieldname === "files");
    const paths = form.fields.paths ?? [];
    if (uploads.length > 40) throw new HttpException("一次最多上传 40 张", 400);
    const category = collection === "builtin" ? null : await this.prisma.galleryCategory.findUnique({ where: { id: collection } });
    if (!category && collection !== "builtin") throw new HttpException("分类不存在", 400);
    let added = 0;
    let skipped = 0;
    let failed = 0;
    const defaults = category?.kind === "series" && !category.parentId
      ? await ensureDefaultSeries(this.prisma, collection) : null;
    const folderParent = defaults?.id ?? collection;
    const canFolders = category && (!category.parentId
      ? category.kind === "catalog" || category.kind === "series"
      : (await findDefaultSeries(this.prisma, category.parentId))?.id === collection);
    for (const [index, upload] of uploads.entries()) {
      const relative = paths[index] ?? upload.filename;
      const filename = upload.filename || relative.split("/").pop() || "";
      if (![".jpg", ".jpeg", ".png"].includes(path.extname(filename).toLowerCase())) {
        failed += 1;
        continue;
      }
      let target = folderParent;
      if (mode === "folders" && canFolders) {
        const folder = seriesFolder(relative);
        if (folder === null) {
          failed += 1;
          continue;
        }
        if (folder) target = await this.ensureSeries(folderParent, folder);
      }
      const title = clip(path.parse(filename).name, 60) || "壁纸";
      try {
        const outcome = await this.insertAsset(target, title, filename, upload.data, 1, true);
        if (outcome === "skipped") skipped += 1;
        else added += 1;
      } catch (error) {
        if (error instanceof ImageRejected) {
          failed += 1;
          continue;
        }
        throw error;
      }
    }
    return { added, skipped, failed };
  }

  async update(assetId: string, body: { title?: unknown; published?: unknown }) {
    const title = clip(body.title, 60);
    if (!title) throw new HttpException("请填写名称", 400);
    const row = await this.prisma.asset.findUnique({ where: { id: assetId }, select: { id: true } });
    if (!row) throw new HttpException("Not Found", 404);
    await this.prisma.asset.update({
      where: { id: assetId },
      data: { title, published: publishedFlag(body.published), updatedAt: nowStamp() },
    });
    return { ok: true as const };
  }

  async edit(assetId: string, request: FastifyRequest) {
    const form = await readForm(request);
    if (form.fields.title === undefined) throw missingField("title");
    const title = clip(form.fields.title, 60);
    const row = await this.prisma.asset.findUnique({ where: { id: assetId } });
    if (!row) throw new HttpException("Not Found", 404);
    if (!title) throw new HttpException("请填写名称", 400);
    await this.prisma.asset.update({ where: { id: assetId }, data: { title, updatedAt: nowStamp() } });
    if (form.files.file) {
      try {
        await this.replaceFiles(assetId, form.files.file.filename, form.files.file.data);
      } catch (error) {
        if (error instanceof ImageRejected) throw new HttpException(error.message, 400);
        throw error;
      }
    }
    return { ok: true as const };
  }

  async replace(assetId: string, request: FastifyRequest) {
    const form = await readForm(request);
    if (!form.files.file) throw missingField("file");
    const row = await this.prisma.asset.findUnique({ where: { id: assetId }, select: { id: true } });
    if (!row) throw new HttpException("Not Found", 404);
    try {
      await this.replaceFiles(assetId, form.files.file.filename, form.files.file.data);
    } catch (error) {
      if (error instanceof ImageRejected) throw new HttpException(error.message, 400);
      throw error;
    }
    return { ok: true as const };
  }

  async move(assetId: string, direction: unknown) {
    if (direction !== "up" && direction !== "down") throw new HttpException("方向无效", 400);
    const row = await this.prisma.asset.findUnique({ where: { id: assetId } });
    if (!row) throw new HttpException("Not Found", 404);
    const neighbor = await this.prisma.asset.findFirst({
      where: {
        collection: row.collection,
        sortOrder: direction === "up" ? { lt: row.sortOrder } : { gt: row.sortOrder },
      },
      orderBy: { sortOrder: direction === "up" ? "desc" : "asc" },
      select: { id: true, sortOrder: true },
    });
    if (neighbor) {
      await this.prisma.asset.update({ where: { id: row.id }, data: { sortOrder: neighbor.sortOrder } });
      await this.prisma.asset.update({ where: { id: neighbor.id }, data: { sortOrder: row.sortOrder } });
    }
    return { ok: true as const };
  }

  async remove(assetId: string, collection?: string) {
    if (!safeId(assetId)) throw new HttpException("Not Found", 404);
    const row = await this.prisma.asset.findUnique({ where: { id: assetId, collection }, select: { collection: true } });
    const removed = await this.prisma.asset.deleteMany({ where: { id: assetId, collection } });
    if (collection && !removed.count) throw new HttpException("壁纸不存在", 404);
    await removeAssetFiles(assetId);
    return { ok: true as const, collection: row?.collection ?? "builtin" };
  }

  async media(assetId: string, kind: "preview" | "original") {
    const row = await this.prisma.asset.findUnique({
      where: { id: assetId },
      select: { previewPath: true, originalPath: true },
    });
    const stored = kind === "preview" ? row?.previewPath : row?.originalPath;
    const file = safeFile(loadConfig().dataDir, stored);
    if (!file) throw new HttpException("Not Found", 404);
    const extension = path.extname(file).toLowerCase();
    return { file, type: kind === "preview" || extension !== ".png" ? "image/jpeg" : "image/png" };
  }

  async categories() {
    const rows = await this.prisma.galleryCategory.findMany({ orderBy: [{ sortOrder: "asc" }, { id: "asc" }], include: { seriesOwner: true } });
    const items = [];
    for (const row of rows) {
      items.push({
        ...categoryJson(row), author: row.seriesOwner?.author, owner_id: row.seriesOwner?.ownerId,
        owner_published: row.seriesOwner?.ownerPublished,
        count: await this.prisma.asset.count({ where: { collection: row.id } }),
        unpublished: await this.prisma.asset.count({ where: { collection: row.id, published: 0 } }),
      });
    }
    return { items };
  }

  private validOrder(ids: unknown): string[] {
    if (!Array.isArray(ids) || ids.length > 10000 || ids.some(id => typeof id !== "string" || !id) || new Set(ids).size !== ids.length)
      throw new HttpException("排序列表无效", 400);
    return ids;
  }

  async reorderCategories(body: { parent_id?: unknown; ids?: unknown }) {
    const ids = this.validOrder(body.ids);
    if (body.parent_id !== null && typeof body.parent_id !== "string") throw new HttpException("分类无效", 400);
    const parentId = body.parent_id as string | null;
    await this.prisma.$transaction(async tx => {
      const rows = await tx.galleryCategory.findMany({ where: { parentId }, select: { id: true } });
      if (rows.length !== ids.length || rows.some(row => !ids.includes(row.id))) throw new HttpException("分类已变化，请刷新后重试", 409);
      for (const [index, id] of ids.entries()) await tx.galleryCategory.update({ where: { id }, data: { sortOrder: index } });
    });
    return { ok: true };
  }

  async reorderAssets(body: { collection?: unknown; ids?: unknown }) {
    const ids = this.validOrder(body.ids);
    if (typeof body.collection !== "string" || !body.collection) throw new HttpException("分类无效", 400);
    const collection = body.collection;
    await this.prisma.$transaction(async tx => {
      const rows = await tx.asset.findMany({ where: { collection }, select: { id: true } });
      if (rows.length !== ids.length || rows.some(row => !ids.includes(row.id))) throw new HttpException("壁纸已变化，请刷新后重试", 409);
      for (const [index, id] of ids.entries()) await tx.asset.update({ where: { id }, data: { sortOrder: index } });
    });
    return { ok: true };
  }

  async addCategory(body: { title?: unknown; hidden?: unknown; published?: unknown; parent_id?: unknown }) {
    const title = clip(body.title, 60);
    if (!title) throw new HttpException("请输入分类名称", 400);
    if (body.parent_id != null) {
      if (typeof body.parent_id !== "string") throw new HttpException("父分类无效", 400);
      const parent = await this.prisma.galleryCategory.findFirst({
        where: { id: body.parent_id },
      });
      const target = parent && (!parent.parentId && parent.kind === "series"
        ? await ensureDefaultSeries(this.prisma, parent.id)
        : parent.parentId && (await findDefaultSeries(this.prisma, parent.parentId))?.id === parent.id ? parent : null);
      if (!target) throw new HttpException("系列壁纸分类不存在", 404);
      const duplicate = await this.prisma.galleryCategory.findFirst({ where: { parentId: target.id, title } });
      if (duplicate) throw new HttpException("同一分类下已存在该名称", 409);
      return { id: await this.ensureSeries(target.id, title), parent_id: target.id };
    }
    const flags = categoryFlags(body.hidden ?? "0", body.published ?? "1");
    const id = `custom-${randomUUID().replaceAll("-", "")}`;
    const order = await this.prisma.galleryCategory.aggregate({ _max: { sortOrder: true } });
    await this.prisma.galleryCategory.create({
      data: {
        id,
        title,
        kind: "catalog",
        sortOrder: (order._max.sortOrder ?? 0) + 1,
        hidden: flags.hidden,
        published: flags.published,
      },
    });
    return { id, title, kind: "catalog", sort_order: (order._max.sortOrder ?? 0) + 1, hidden: flags.hidden, published: flags.published, parent_id: null };
  }

  async editCategory(categoryId: string, body: { title?: unknown; sort_order?: unknown; hidden?: unknown; published?: unknown }) {
    const title = clip(body.title, 60);
    const sortOrder = typeof body.sort_order === "number" ? body.sort_order : Number(body.sort_order);
    if (!title || !Number.isInteger(sortOrder) || sortOrder < 0 || sortOrder > 1_000_000) {
      throw new HttpException("请填写名称和有效顺序", 400);
    }
    const flags = categoryFlags(body.hidden, body.published);
    const existing = await this.prisma.galleryCategory.findUnique({
      where: { id: categoryId }, select: { id: true, title: true, parentId: true },
    });
    if (!existing) throw new HttpException("Not Found", 404);
    if (title !== existing.title && existing.parentId &&
        (await findDefaultSeries(this.prisma, existing.parentId))?.id === categoryId) {
      throw new HttpException("默认系列不能重命名", 409);
    }
    await this.prisma.galleryCategory.update({
      where: { id: categoryId },
      data: { title, sortOrder, hidden: flags.hidden, published: flags.published },
    });
    return { ok: true as const };
  }

  async renameCategory(id: string, value: unknown) {
    const title = clip(value, 60);
    if (!title) throw new HttpException("请输入系列名称", 400);
    const row = await this.prisma.galleryCategory.findUnique({ where: { id } });
    if (!row) throw new HttpException("分类不存在", 404);
    if (title !== row.title && row.parentId && (await findDefaultSeries(this.prisma, row.parentId))?.id === id) {
      throw new HttpException("默认系列不能重命名", 409);
    }
    const duplicate = await this.prisma.galleryCategory.findFirst({ where: { parentId: row.parentId, title, id: { not: id } } });
    if (duplicate) throw new HttpException("同一分类下已存在该名称", 409);
    await this.prisma.galleryCategory.update({ where: { id }, data: { title } });
    return { ok: true };
  }

  async deleteCategory(categoryId: string, ownerId?: string) {
    const { row, assets } = await this.prisma.$transaction(async tx => {
      const row = await tx.galleryCategory.findFirst({
        where: { id: categoryId, ...(ownerId ? { seriesOwner: { is: { ownerId } } } : {}) },
      });
      if (!row?.parentId) throw new HttpException("分类不存在", 404);
      if (!ownerId && (await findDefaultSeries(tx, row.parentId))?.id === categoryId) {
        throw new HttpException("默认系列不能删除", 409);
      }
      if (await tx.galleryCategory.count({ where: { parentId: categoryId } })) {
        throw new HttpException("请先处理该分类下的子系列", 409);
      }
      const assets = await tx.asset.findMany({ where: { collection: categoryId }, select: { id: true } });
      await tx.asset.deleteMany({ where: { collection: categoryId } });
      await tx.galleryCategory.delete({ where: { id: categoryId } });
      return { row, assets };
    });
    for (const asset of assets) {
      if (safeId(asset.id)) await removeAssetFiles(asset.id);
    }
    return { ok: true as const, parent_id: row.parentId };
  }

  private async catalogCategory(collection: string, anyExisting: boolean) {
    if (collection === "builtin") return null;
    return this.prisma.galleryCategory.findFirst({
      where: anyExisting ? { id: collection, kind: { in: UPLOAD_KINDS } } : { id: collection, kind: { in: UPLOAD_KINDS } },
    });
  }

  private async groups(parentId: string) {
    const rows = await this.prisma.galleryCategory.findMany({
      where: { parentId },
      orderBy: [{ sortOrder: "asc" }, { id: "asc" }],
    });
    const items = [];
    for (const row of rows) {
      const count = await this.prisma.asset.count({ where: { collection: row.id } });
      const cover = await this.prisma.asset.findFirst({
        where: { collection: row.id, published: 1 },
        orderBy: [{ sortOrder: "asc" }, { createdAt: "asc" }],
        select: { id: true },
      });
      items.push({ ...categoryJson(row), count, cover: cover?.id ?? "" });
    }
    return items;
  }

  private async ensureSeries(parentId: string, title: string): Promise<string> {
    const existing = await this.prisma.galleryCategory.findFirst({ where: { parentId, title, seriesOwner: { is: null } }, select: { id: true } });
    if (existing) return existing.id;
    const id = `series-${randomUUID().replaceAll("-", "").slice(0, 12)}`;
    const order = await this.prisma.galleryCategory.aggregate({ where: { parentId }, _max: { sortOrder: true } });
    await this.prisma.galleryCategory.create({
      data: { id, title, kind: "catalog", sortOrder: (order._max.sortOrder ?? 0) + 1, hidden: 0, published: 1, parentId },
    });
    await this.prisma.galleryCategory.updateMany({ where: { id: parentId, kind: "catalog", parentId: null }, data: { kind: "series" } });
    return id;
  }

  async insertAsset(
    collection: string,
    title: string,
    filename: string,
    data: Buffer,
    published: number,
    skipDuplicate: boolean,
    db: Prisma.TransactionClient = this.prisma,
  ): Promise<"added" | "skipped" | { id: string }> {
    const digest = createHash("sha256").update(data).digest("hex");
    if (skipDuplicate) {
      const duplicate = await db.asset.findFirst({ where: { collection, contentHash: digest }, select: { id: true } });
      if (duplicate) return "skipped";
    }
    const size = await inspectUpload(data);
    const assetId = randomUUID();
    const suffix = path.extname(filename).toLowerCase() === ".png" ? ".png" : ".jpg";
    const folder = path.join(loadConfig().dataDir, "media", assetId);
    await mkdir(folder, { recursive: true });
    const original = path.join(folder, `original${suffix}`);
    const preview = path.join(folder, "preview.jpg");
    try {
      await writeFile(original, data);
      await writePreview(data, preview);
      const stamp = nowStamp();
      const order = await db.asset.aggregate({ where: { collection }, _max: { sortOrder: true } });
      await db.asset.create({
        data: {
          id: assetId,
          collection,
          title,
          sortOrder: (order._max.sortOrder ?? 0) + 1,
          published,
          originalPath: original,
          previewPath: preview,
          width: size.width,
          height: size.height,
          bytes: data.length,
          contentHash: digest,
          createdAt: stamp,
          updatedAt: stamp,
        },
      });
    } catch (error) {
      await removeAssetFiles(assetId);
      throw error;
    }
    return skipDuplicate ? "added" : { id: assetId };
  }

  private async replaceFiles(assetId: string, filename: string, data: Buffer) {
    const size = await inspectUpload(data);
    const suffix = path.extname(filename).toLowerCase() === ".png" ? ".png" : ".jpg";
    const folder = path.join(loadConfig().dataDir, "media", assetId);
    await mkdir(folder, { recursive: true });
    const original = path.join(folder, `original${suffix}`);
    const preview = path.join(folder, "preview.jpg");
    await writeFile(original, data);
    await writePreview(data, preview);
    await this.prisma.asset.update({
      where: { id: assetId },
      data: {
        originalPath: original,
        previewPath: preview,
        width: size.width,
        height: size.height,
        bytes: data.length,
        contentHash: createHash("sha256").update(data).digest("hex"),
        updatedAt: nowStamp(),
      },
    });
  }
}

function categoryJson(row: { id: string; title: string; kind: string; sortOrder: number; hidden: number; published: number; parentId: string | null }) {
  return {
    id: row.id,
    title: row.title,
    kind: row.kind,
    sort_order: row.sortOrder,
    hidden: row.hidden,
    published: row.published,
    parent_id: row.parentId,
  };
}

function builtinCollection() {
  return { id: "builtin", title: "内置壁纸（别克专用）", kind: "builtin", sort_order: 0, hidden: 0, published: 1, parent_id: null };
}

function publishedFlag(value: unknown): number {
  if (value === true || value === 1 || value === "1" || value === "on" || value === "true") return 1;
  return 0;
}

function categoryFlags(hidden: unknown, published: unknown): { hidden: number; published: number } {
  const hiddenText = String(hidden ?? "");
  const publishedText = String(published ?? "");
  if (!["0", "1"].includes(hiddenText) || !["0", "1"].includes(publishedText)) {
    throw new HttpException("请选择显示和上下架状态", 400);
  }
  return { hidden: Number(hiddenText), published: Number(publishedText) };
}

function seriesFolder(value: string): string | null {
  const parts = value.replaceAll("\\", "/").split("/").filter((part) => part !== "" && part !== "." && part !== "..");
  if (parts.some((part) => part === "__MACOSX" || part.startsWith("."))) return null;
  if (parts.length < 2) return "";
  return clip(parts.at(-2) ?? "", 60);
}

function safeId(assetId: string): boolean {
  return assetId.length > 0 && !assetId.includes("/") && !assetId.includes("\\") && !assetId.includes("..");
}

async function removeAssetFiles(assetId: string): Promise<void> {
  const folder = path.join(loadConfig().dataDir, "media", assetId);
  await rm(folder, { recursive: true, force: true });
}
