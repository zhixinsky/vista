import { createHash, randomInt } from "node:crypto";
import { mkdir, readFile, rm, writeFile } from "node:fs/promises";
import path from "node:path";
import { HttpException, Inject, Injectable } from "@nestjs/common";
import { loadConfig } from "@carvista/config";
import type { FastifyRequest } from "fastify";
import { readForm } from "../common/form";
import { RateLimiter } from "../common/rate-limit";
import { PrismaService } from "../prisma/prisma.module";
type Entry = { mode: string; bytes: number; sha256: string };
type Row = { code: string; owner: string; title: string; manifest: string; expires_at: string };
@Injectable()
export class WallpaperCodeService {
  constructor(@Inject(PrismaService) private readonly db: PrismaService, @Inject(RateLimiter) private readonly limiter: RateLimiter) {}
  private normalize(code: string): string {
    const value = code.replace(/[-\s]/g, "").toUpperCase();
    if (!/^(?:[A-Z2-9]{8}|CV[A-F0-9]{20})$/.test(value)) throw new HttpException("分享码无效", 400);
    return value;
  }
  private async row(code: string, ip: string): Promise<Row> {
    if (this.limiter.limited(`wallpaper-code:${ip}`, 150, 3600)) throw new HttpException("请求过于频繁", 429);
    const key = this.normalize(code);
    const rows = await this.db.$queryRaw<Row[]>`SELECT code, owner, title, manifest, CAST(expires_at AS TEXT) AS expires_at FROM v2_wallpaper_codes WHERE code = ${key}`;
    if (!rows.length || Number(rows[0].expires_at) <= Date.now()) throw new HttpException("分享码不存在或已过期", 404);
    return rows[0];
  }
  async create(owner: string, request: FastifyRequest) {
    if (this.limiter.limited(`wallpaper-create:${owner}`, 20, 3600)) throw new HttpException("生成过于频繁", 429);
    // Reclaim expired snapshots opportunistically; active codes are untouched.
    const expired = await this.db.$queryRaw<{ code: string }[]>`SELECT code FROM v2_wallpaper_codes WHERE expires_at <= ${Date.now()} LIMIT 100`;
    for (const item of expired) {
      if (!/^(?:[A-Z2-9]{8}|CV[A-F0-9]{20})$/.test(item.code)) continue;
      await this.db.$executeRaw`DELETE FROM v2_wallpaper_codes WHERE code = ${item.code} AND expires_at <= ${Date.now()}`;
      await rm(path.join(loadConfig().dataDir, "wallpaper-codes", item.code), { recursive: true, force: true });
    }
    const form = await readForm(request);
    let modes: unknown;
    try { modes = JSON.parse(form.fields.modes || ""); } catch { throw new HttpException("壁纸信息无效", 400); }
    if (!Array.isArray(modes) || modes.length !== 1 || modes.some(m => !["深色", "浅色", "导入", "原图", "车机", "CarPlay"].includes(m)) || new Set(modes).size !== modes.length) throw new HttpException("壁纸类型无效", 400);
    const files = modes.map((_, i) => form.files[`file${i}`]?.data);
    if (files.some(f => !f || f.length < 1 || f.length > 45 * 1024 * 1024) || Object.keys(form.files).length !== files.length) throw new HttpException("壁纸文件无效", 400);
    const alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
    let code = "", folder = "";
    await mkdir(path.join(loadConfig().dataDir, "wallpaper-codes"), { recursive: true });
    for (let attempt = 0; attempt < 10; attempt++) {
      code = Array.from({ length: 8 }, () => alphabet[randomInt(alphabet.length)]).join("");
      folder = path.join(loadConfig().dataDir, "wallpaper-codes", code);
      try { await mkdir(folder); break; }
      catch (error) { if ((error as NodeJS.ErrnoException).code !== "EEXIST" || attempt === 9) throw error; }
    }
    const manifest: Entry[] = files.map((data, i) => ({ mode: modes[i], bytes: data.length, sha256: createHash("sha256").update(data).digest("hex") }));
    const source = form.fields.source_id?.toLowerCase() || "";
    const shared = await this.db.share.findFirst({ where: { id: source, deviceId: owner }, select: { author: true } });
    const author = shared?.author?.trim() || "车友";
    const expires = Date.now() + 30 * 24 * 60 * 60 * 1000;
    try {
      for (let i = 0; i < files.length; i++) await writeFile(path.join(folder, `${i}.cpbitmap`), files[i], { flag: "wx" });
      await this.db.$executeRaw`INSERT INTO v2_wallpaper_codes (code, owner, title, manifest, expires_at, created_at) VALUES (${code}, ${owner}, ${(form.fields.title || "分享壁纸").slice(0, 60)}, ${JSON.stringify({ author, entries: manifest })}, ${expires}, ${Date.now()})`;
    } catch (error) { await rm(folder, { recursive: true, force: true }); throw error; }
    return { code, expires_at: expires };
  }
  async lookup(code: string, ip: string) {
    const row = await this.row(code, ip);
    const snapshot = JSON.parse(row.manifest) as Entry[] | { author: string; entries: Entry[] };
    return { title: row.title, author: Array.isArray(snapshot) ? "车友" : snapshot.author,
      expires_at: Number(row.expires_at), entries: Array.isArray(snapshot) ? snapshot : snapshot.entries };
  }
  async file(code: string, index: string, ip: string) {
    const row = await this.row(code, ip);
    const snapshot = JSON.parse(row.manifest) as Entry[] | { author: string; entries: Entry[] };
    const manifest = Array.isArray(snapshot) ? snapshot : snapshot.entries;
    if (index !== "0" || !manifest[Number(index)]) throw new HttpException("文件不存在", 404);
    const data = await readFile(path.join(loadConfig().dataDir, "wallpaper-codes", row.code, `${index}.cpbitmap`));
    if (data.length !== manifest[Number(index)].bytes || createHash("sha256").update(data).digest("hex") !== manifest[Number(index)].sha256) throw new HttpException("壁纸文件校验失败", 500);
    return data;
  }
  async remove(owner: string, code: string) {
    const key = this.normalize(code);
    const rows = await this.db.$queryRaw<Row[]>`SELECT code, owner, title, manifest, CAST(expires_at AS TEXT) AS expires_at FROM v2_wallpaper_codes WHERE code = ${key}`;
    if (!rows.length) throw new HttpException("分享码不存在", 404);
    if (rows[0].owner !== owner) throw new HttpException("只能取消自己的分享码", 403);
    await this.db.$executeRaw`DELETE FROM v2_wallpaper_codes WHERE code = ${key} AND owner = ${owner}`;
    await rm(path.join(loadConfig().dataDir, "wallpaper-codes", key), { recursive: true, force: true });
    return { ok: true };
  }
}
