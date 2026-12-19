import { createHash } from "node:crypto";
import { lstat, readdir, readFile } from "node:fs/promises";
import path from "node:path";
import { Controller, Get, HttpException, Param, Req, Res } from "@nestjs/common";
import type { FastifyReply, FastifyRequest } from "fastify";
import sharp from "sharp";
import { publicBase } from "../common/public-url";

const directory = () => process.env.CARVISTA_CAR_WALLPAPER_DIR;
const extension = /\.(jpg|jpeg|png)$/i;
const idFor = (name: string) => createHash("sha256").update(name).digest("hex");

@Controller("v1/car-wallpaper/gallery")
export class CarWallpaperGalleryController {
  @Get()
  async catalog(@Req() request: FastifyRequest) {
    const base = publicBase(request);
    const items = [];
    for (const name of await this.names()) {
      try {
        const { data, updated } = await this.read(name);
        const info = await sharp(data, { limitInputPixels: 40_000_000 }).metadata();
        if (!["jpeg", "png"].includes(info.format ?? "") || (info.pages ?? 1) !== 1) continue;
        const id = idFor(name);
        const url = `${base}/v1/car-wallpaper/gallery/${id}`;
        items.push({ id, title: name.replace(extension, ""), width: info.autoOrient.width, height: info.autoOrient.height,
          preview_url: `${url}/preview?v=${updated}`, original_url: `${url}/original?v=${updated}`, updated_at: new Date(updated).toISOString() });
      } catch {
        // A removed or unreadable file does not take down the catalog.
      }
    }
    return { items };
  }

  @Get(":id/:kind")
  async media(@Param("id") id: string, @Param("kind") kind: string, @Res() reply: FastifyReply) {
    if (!/^[a-f0-9]{64}$/.test(id) || !["preview", "original"].includes(kind)) throw new HttpException("图片不存在", 404);
    const name = (await this.names()).find(item => idFor(item) === id);
    if (!name) throw new HttpException("图片不存在", 404);
    let result: Buffer;
    try {
      const { data } = await this.read(name);
      const image = sharp(data, { failOn: "error", limitInputPixels: 40_000_000 });
      const info = await image.metadata();
      if (!["jpeg", "png"].includes(info.format ?? "") || (info.pages ?? 1) !== 1) throw new Error("invalid image");
      image.rotate().flatten({ background: "#000" });
      if (kind === "preview") image.resize({ width: 640, height: 360, fit: "inside", withoutEnlargement: true });
      result = await image.jpeg({ quality: kind === "preview" ? 80 : 95 }).toBuffer();
    } catch {
      throw new HttpException("图片不存在或无法读取", 404);
    }
    return reply.header("Cache-Control", "public, max-age=300").type("image/jpeg").send(result);
  }

  private async names() {
    const root = directory();
    if (!root) return [];
    try {
      const entries = await readdir(root, { withFileTypes: true });
      return entries.filter(entry => entry.isFile() && !entry.name.startsWith(".") && extension.test(entry.name))
        .map(entry => entry.name).sort((a, b) => a.localeCompare(b));
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code === "ENOENT") return [];
      throw error;
    }
  }

  private async read(name: string) {
    const file = path.join(directory()!, name);
    const stat = await lstat(file);
    if (!stat.isFile() || stat.size > 20 * 1024 * 1024) throw new Error("invalid image");
    return { data: await readFile(file), updated: Math.trunc(stat.mtimeMs) };
  }
}
