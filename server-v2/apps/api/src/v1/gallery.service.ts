import { HttpException, Inject, Injectable } from "@nestjs/common";
import { loadConfig } from "@carvista/config";
import { assetMediaType, safeFile } from "../common/files";
import { findDefaultSeries } from "../common/series";
import { PrismaService } from "../prisma/prisma.module";

const API_COLLECTIONS: Record<string, string> = {
  builtin: "builtin",
  buick: "buick_gallery",
  buick_gallery: "buick_gallery",
};

const CATALOG_KINDS = ["catalog", "buick", "test", "stock", "series"];
const ownerAllowsPublication: import("@prisma/client").Prisma.GalleryCategoryWhereInput = {
  OR: [{ seriesOwner: { is: null } }, { seriesOwner: { is: { ownerPublished: 1 } } }],
};

@Injectable()
export class GalleryService {
  constructor(@Inject(PrismaService) private readonly prisma: PrismaService) {}

  categories() {
    return this.prisma.galleryCategory.findMany({
      where: { published: 1, parentId: null },
      orderBy: [{ sortOrder: "asc" }, { id: "asc" }],
      select: { id: true, title: true, kind: true, hidden: true, published: true },
    });
  }

  async groups(categoryId: string, base: string) {
    const parent = await this.prisma.galleryCategory.findFirst({
      where: { id: categoryId, published: 1, ...ownerAllowsPublication },
      select: { id: true, parentId: true, kind: true },
    });
    if (!parent || !await this.parentPublished(parent.parentId)) throw new HttpException("Not Found", 404);
    if (parent.parentId && (await findDefaultSeries(this.prisma, parent.parentId))?.id !== parent.id) {
      throw new HttpException("Not Found", 404);
    }
    const defaults = parent.kind === "series" && !parent.parentId ? await findDefaultSeries(this.prisma, parent.id) : null;
    const children = await this.prisma.galleryCategory.findMany({
      where: { parentId: categoryId, published: 1, ...ownerAllowsPublication },
      orderBy: [{ sortOrder: "asc" }, { id: "asc" }],
      select: { id: true, title: true, hidden: true, seriesOwner: { select: { author: true } } },
    });
    const items = [];
    for (const row of children) {
      if (row.id === defaults?.id) {
        const folders = await this.prisma.galleryCategory.findMany({
          where: { parentId: row.id, published: 1, hidden: 0 }, select: { id: true },
        });
        const group = await this.groupPayload(row.id, row.title, row.hidden, base, folders.map(folder => folder.id));
        items.unshift({ ...group, is_default: true });
        continue;
      }
      const group = await this.groupPayload(row.id, row.title, row.hidden, base);
      if (row.seriesOwner && !group.count) continue;
      items.push({ ...group, ...(row.seriesOwner ? { author: row.seriesOwner.author } : {}) });
    }
    const loose = await this.prisma.asset.count({ where: { collection: categoryId, published: 1 } });
    if (loose) items.push(await this.groupPayload(categoryId, "未分组", 0, base));
    return items;
  }

  async catalog(collection: string, base: string): Promise<Buffer> {
    const stored = API_COLLECTIONS[collection] ?? collection;
    const collections = [stored];
    if (stored !== "builtin") {
      const category = await this.prisma.galleryCategory.findFirst({
        where: { id: stored, published: 1, kind: { in: CATALOG_KINDS }, ...ownerAllowsPublication },
        select: { id: true, parentId: true, kind: true },
      });
      if (!category || !await this.parentPublished(category.parentId)) throw new HttpException("Not Found", 404);
      if (!category.parentId && category.kind === "series") {
        // Older clients can still request the parent collection after its images move to 默认.
        const defaults = await findDefaultSeries(this.prisma, stored);
        if (defaults?.published) collections.push(defaults.id);
      }
    }
    const rows = await this.prisma.asset.findMany({
      where: { collection: { in: collections }, published: 1 },
      orderBy: [{ sortOrder: "asc" }, { createdAt: "asc" }],
      select: { id: true, title: true, width: true, height: true, updatedAt: true },
    });
    const items = rows.map((row) => ({
      id: row.id,
      title: row.title,
      width: row.width || 0,
      height: row.height || 0,
      preview_url: `${base}/v1/media/${row.id}/preview`,
      original_url: `${base}/v1/media/${row.id}/original`,
      updated_at: row.updatedAt,
    }));
    const payload = { revision: items.at(-1)?.updated_at ?? "", items };
    return Buffer.from(JSON.stringify(payload), "utf8");
  }

  async media(assetId: string, kind: string): Promise<{ file: string; type: string }> {
    if (kind !== "preview" && kind !== "original") throw new HttpException("Not Found", 404);
    const row = await this.prisma.asset.findFirst({
      where: { id: assetId, published: 1 },
      select: { previewPath: true, originalPath: true, collection: true },
    });
    if (row) {
      const category = await this.prisma.galleryCategory.findUnique({
        where: { id: row.collection },
        select: { published: true, parentId: true, kind: true, seriesOwner: { select: { ownerPublished: true } } },
      });
      if (category && (category.parentId || category.kind === "series") &&
          (!category.published || category.seriesOwner?.ownerPublished === 0 || !await this.parentPublished(category.parentId))) {
        throw new HttpException("Not Found", 404);
      }
    }
    const stored = kind === "preview" ? row?.previewPath : row?.originalPath;
    const file = safeFile(loadConfig().dataDir, stored);
    if (!file) throw new HttpException("Not Found", 404);
    return { file, type: assetMediaType(file) };
  }

  private async parentPublished(parentId: string | null) {
    const visited = new Set<string>();
    while (parentId) {
      if (visited.has(parentId)) return false;
      visited.add(parentId);
      const parent = await this.prisma.galleryCategory.findFirst({
        where: { id: parentId, published: 1, ...ownerAllowsPublication }, select: { parentId: true },
      });
      if (!parent) return false;
      parentId = parent.parentId;
    }
    return true;
  }

  private async groupPayload(collection: string, title: string, hidden: number, base: string, children: string[] = []) {
    const where = { collection: { in: [collection, ...children] }, published: 1 };
    const count = await this.prisma.asset.count({ where });
    const cover = await this.prisma.asset.findFirst({
      where,
      orderBy: [{ sortOrder: "asc" }, { createdAt: "asc" }],
      select: { id: true },
    });
    return {
      id: collection,
      title,
      hidden,
      count,
      preview_url: cover ? `${base}/v1/media/${cover.id}/preview` : "",
    };
  }
}
