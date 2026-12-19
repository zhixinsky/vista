import { createHash, randomBytes, randomInt, timingSafeEqual } from "node:crypto";
import { mkdir, rm, writeFile } from "node:fs/promises";
import { createReadStream } from "node:fs";
import path from "node:path";
import { Controller, Delete, Get, HttpException, Inject, Logger, OnModuleDestroy, OnModuleInit, Param, Post, Req, Res } from "@nestjs/common";
import { loadConfig } from "@carvista/config";
import type { FastifyReply, FastifyRequest } from "fastify";
import sharp from "sharp";
import { RateLimiter } from "../common/rate-limit";
import { PrismaService } from "../prisma/prisma.module";
import { DeviceService } from "./device.service";

const MAX_BYTES = 20 * 1024 * 1024;
const CODE = /^[A-HJ-NP-Z2-9]{8}$/;
const SECRET = /^[A-Za-z0-9_-]{43}$/;
const ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
const digest = (value: string | Buffer) => createHash("sha256").update(value).digest("hex");

type Mode = "single" | "light" | "dark";
type Image = { mode: Mode; width: number; height: number; bytes: number; sha256: string };
type Source = "ios" | "web";
type Manifest = { blob: string; images: Image[]; source: Source };
type Pair = { code: string; upload_hash: string; receive_hash: string; owner: string | null; claim_hash: string | null; claim_source: Source | null; manifest: string | null; expires: string };

@Controller("v1/car-wallpaper")
export class CarWallpaperController implements OnModuleInit, OnModuleDestroy {
  private readonly logger = new Logger(CarWallpaperController.name);
  private cleanupTimer?: NodeJS.Timeout;
  constructor(@Inject(PrismaService) private readonly db: PrismaService,
              @Inject(DeviceService) private readonly devices: DeviceService,
              @Inject(RateLimiter) private readonly limit: RateLimiter) {}

  onModuleInit() {
    this.cleanupTimer = setInterval(() => {
      this.cleanup().catch(() => this.logger.warn("无法清理过期车机壁纸"));
    }, 60_000);
    this.cleanupTimer.unref();
  }

  onModuleDestroy() {
    if (this.cleanupTimer) clearInterval(this.cleanupTimer);
  }

  @Post("pair")
  async pair(@Req() request: FastifyRequest, @Res({ passthrough: true }) reply: FastifyReply) {
    this.noCache(reply);
    if (this.limit.limited(`car-wallpair:${request.ip}`, 60, 300)) throw new HttpException("请稍后再生成配对码", 429);
    await this.cleanup();
    const upload = randomBytes(32).toString("base64url");
    const receive = randomBytes(32).toString("base64url");
    const expires = Date.now() + 5 * 60_000;
    for (let attempt = 0; attempt < 10; attempt++) {
      const code = Array.from({ length: 8 }, () => ALPHABET[randomInt(ALPHABET.length)]).join("");
      const inserted = await this.db.$executeRaw`INSERT OR IGNORE INTO v2_car_wallpaper_pairs
        (code, upload_hash, receive_hash, expires) VALUES (${code}, ${digest(upload)}, ${digest(receive)}, ${expires})`;
      if (inserted) {
        const link = new URL("car-wallpaper/upload", loadConfig().publicUrl + "/");
        link.hash = new URLSearchParams({ code, upload }).toString();
        return { code, receive_token: receive, upload_url: link.toString(), expires_at: expires };
      }
    }
    throw new HttpException("无法生成配对码", 503);
  }

  @Post(":code/claim/:source")
  async claim(@Param("code") code: string, @Param("source") source: string, @Req() request: FastifyRequest,
              @Res({ passthrough: true }) reply: FastifyReply) {
    this.noCache(reply);
    if (source !== "ios" && source !== "web") throw new HttpException("配对方式无效", 404);
    if (this.limit.limited(`car-wallclaim:${request.ip}`, 90, 300)) throw new HttpException("配对过于频繁", 429);
    const owner = source === "ios" ? (await this.devices.require(request)).id : null;
    const row = await this.pairRow(code);
    if (row.claim_hash) {
      this.authorizeUpload(row, request, source, owner);
      return { state: row.manifest ? "ready" : "claimed" };
    }
    this.checkToken(request.headers["x-wallpaper-qr"], row.upload_hash);
    const claimHash = this.sessionHash(request);
    const now = Date.now();
    const claimed = await this.db.$executeRaw`UPDATE v2_car_wallpaper_pairs
      SET claim_hash = ${claimHash}, claim_source = ${source}, owner = ${owner}, expires = ${now + 20 * 60_000}
      WHERE code = ${row.code} AND upload_hash = ${row.upload_hash} AND expires > ${now}
        AND claim_hash IS NULL AND manifest IS NULL`;
    if (!claimed) {
      const current = await this.pairRow(code);
      this.authorizeUpload(current, request, source, owner);
      return { state: current.manifest ? "ready" : "claimed" };
    }
    return { state: "claimed" };
  }

  @Post(":code/upload/ios")
  async uploadIOS(@Param("code") code: string, @Req() request: FastifyRequest,
                  @Res({ passthrough: true }) reply: FastifyReply) {
    this.noCache(reply);
    const owner = (await this.devices.require(request)).id;
    if (this.limit.limited(`car-wallios:${owner}`, 15, 300)) throw new HttpException("上传过于频繁", 429);
    return this.upload(await this.pairRow(code), request, "ios", owner);
  }

  @Post(":code/upload/web")
  async uploadWeb(@Param("code") code: string, @Req() request: FastifyRequest,
                  @Res({ passthrough: true }) reply: FastifyReply) {
    this.noCache(reply);
    const row = await this.pairRow(code);
    if (this.limit.limited(`car-wallweb:${row.code}`, 10, 300)) throw new HttpException("上传过于频繁", 429);
    return this.upload(row, request, "web", null);
  }

  @Get(":code/inbox")
  async inbox(@Param("code") code: string, @Req() request: FastifyRequest,
              @Res({ passthrough: true }) reply: FastifyReply) {
    this.noCache(reply);
    const row = await this.receiver(code, request);
    const manifest = this.manifest(row);
    return manifest ? { state: "ready", source: manifest.source, images: manifest.images, expires_at: Number(row.expires) }
      : { state: "waiting", claimed: Boolean(row.claim_hash), expires_at: Number(row.expires) };
  }

  @Get(":code/inbox/:mode")
  async image(@Param("code") code: string, @Param("mode") mode: string,
              @Req() request: FastifyRequest, @Res() reply: FastifyReply) {
    this.noCache(reply);
    const manifest = this.manifest(await this.receiver(code, request));
    const image = manifest?.images.find(item => item.mode === mode);
    if (!image || !manifest) throw new HttpException("图片不存在", 404);
    return reply.type("image/jpeg").header("Content-Length", image.bytes)
      .send(createReadStream(path.join(this.folder(manifest.blob), `${image.mode}.jpg`)));
  }

  @Delete(":code/inbox")
  async finish(@Param("code") code: string, @Req() request: FastifyRequest,
               @Res({ passthrough: true }) reply: FastifyReply) {
    this.noCache(reply);
    const row = await this.receiver(code, request);
    const [deleted] = await this.db.$queryRaw<Array<{ manifest: string | null }>>`DELETE FROM v2_car_wallpaper_pairs
      WHERE code = ${row.code} AND receive_hash = ${row.receive_hash} RETURNING manifest`;
    if (!deleted) throw new HttpException("配对已结束", 404);
    const manifest = deleted.manifest ? JSON.parse(deleted.manifest) as Manifest : null;
    if (manifest) await rm(this.folder(manifest.blob), { recursive: true, force: true });
    return { ok: true };
  }

  private async upload(row: Pair, request: FastifyRequest, source: Manifest["source"], owner: string | null) {
    this.authorizeUpload(row, request, source, owner);
    const existing = this.manifest(row);
    if (existing) {
      if (existing.source !== source || row.owner !== owner) throw new HttpException("该配对已提交", 409);
      return { state: "ready", images: existing.images };
    }
    if (!request.isMultipart()) throw new HttpException("请上传图片文件", 400);
    const files = new Map<Mode, Buffer>();
    try {
      for await (const part of request.parts({ limits: { files: 2, fields: 0, parts: 2, fileSize: MAX_BYTES } })) {
        if (part.type !== "file" || !["single", "light", "dark"].includes(part.fieldname) ||
            files.has(part.fieldname as Mode)) throw new HttpException("请选择单图或一组浅色和深色图片", 400);
        const data = await part.toBuffer();
        if (part.file.truncated || !data.length || data.length > MAX_BYTES) throw new HttpException("每张图片上限 20 MB", 413);
        files.set(part.fieldname as Mode, data);
      }
    } catch (error) {
      const code = (error as { code?: string }).code ?? "";
      if (code === "FST_REQ_FILE_TOO_LARGE") throw new HttpException("每张图片上限 20 MB", 413);
      if (["FST_FILES_LIMIT", "FST_FIELDS_LIMIT", "FST_PARTS_LIMIT"].includes(code)) {
        throw new HttpException("请选择单图或一组浅色和深色图片", 400);
      }
      throw error;
    }
    if (!(files.size === 1 && files.has("single")) && !(files.size === 2 && files.has("light") && files.has("dark"))) {
      throw new HttpException("浅色和深色图片必须一起上传", 400);
    }
    const blob = randomBytes(16).toString("hex");
    const folder = this.folder(blob);
    await mkdir(folder, { recursive: true, mode: 0o700 });
    let committed = false;
    try {
      const images: Image[] = [];
      for (const [mode, data] of files) {
        try {
          const image = sharp(data, { failOn: "error", limitInputPixels: 40_000_000 });
          const meta = await image.metadata();
          if (!meta.format || !["png", "jpeg", "webp", "heif"].includes(meta.format) || (meta.pages ?? 1) !== 1) {
            throw new Error("invalid picture");
          }
          const { data: normalized, info } = await image.rotate()
            .resize({ width: 6200, height: 6200, fit: "inside", withoutEnlargement: true })
            .flatten({ background: "#000" }).jpeg({ quality: 94 }).toBuffer({ resolveWithObject: true });
          await writeFile(path.join(folder, `${mode}.jpg`), normalized, { flag: "wx", mode: 0o600 });
          images.push({ mode, width: info.width, height: info.height, bytes: normalized.length, sha256: digest(normalized) });
        } catch {
          throw new HttpException("无法读取图片，请试试 JPEG、PNG 或 WebP", 400);
        }
      }
      const manifest = JSON.stringify({ blob, images, source } satisfies Manifest);
      committed = (await this.db.$executeRaw`UPDATE v2_car_wallpaper_pairs
        SET manifest = ${manifest}, owner = ${owner}, expires = ${Date.now() + 20 * 60_000}
        WHERE code = ${row.code} AND claim_hash = ${row.claim_hash} AND expires > ${Date.now()} AND manifest IS NULL`) === 1;
      if (!committed) {
        const current = await this.pairRow(row.code);
        this.authorizeUpload(current, request, source, owner);
        const previous = this.manifest(current);
        if (previous?.source === source && current.owner === owner) return { state: "ready", images: previous.images };
        throw new HttpException("该配对已提交或失效", 409);
      }
      return { state: "ready", images };
    } finally {
      if (!committed) await rm(folder, { recursive: true, force: true });
    }
  }

  private async receiver(code: string, request: FastifyRequest) {
    const row = await this.pairRow(code);
    this.checkToken(/^Bearer (\S+)$/i.exec(request.headers.authorization ?? "")?.[1], row.receive_hash);
    if (this.limit.limited(`car-wallread:${row.code}`, 300, 300)) throw new HttpException("请求过于频繁", 429);
    return row;
  }

  private async pairRow(raw: string): Promise<Pair> {
    const code = raw.trim().toUpperCase();
    if (!CODE.test(code)) throw new HttpException("配对码无效", 404);
    const [row] = await this.db.$queryRaw<Pair[]>`SELECT code, upload_hash, receive_hash, owner, claim_hash, claim_source, manifest,
      CAST(expires AS TEXT) AS expires FROM v2_car_wallpaper_pairs WHERE code = ${code}`;
    if (!row || Number(row.expires) <= Date.now()) throw new HttpException("配对已过期，请重新扫码", 404);
    return row;
  }

  private sessionHash(request: FastifyRequest) {
    const session = request.headers["x-wallpaper-session"];
    if (typeof session !== "string" || !/^[a-f0-9]{64}$/.test(session)) {
      throw new HttpException("请重新扫描车机二维码配对", 403);
    }
    return digest(session);
  }

  private authorizeUpload(row: Pair, request: FastifyRequest, source: Source, owner: string | null) {
    const hash = this.sessionHash(request);
    if (!row.claim_hash) throw new HttpException("请先扫描车机二维码配对", 403);
    if (source !== row.claim_source || owner !== row.owner ||
        !timingSafeEqual(Buffer.from(row.claim_hash, "hex"), Buffer.from(hash, "hex"))) {
      throw new HttpException("这个二维码已被使用，请在车机上重新配对", 409);
    }
  }

  private checkToken(token: unknown, hash: string) {
    if (typeof token !== "string" || !SECRET.test(token) ||
        !timingSafeEqual(Buffer.from(hash, "hex"), Buffer.from(digest(token), "hex"))) {
      throw new HttpException("配对凭证无效", 403);
    }
  }

  private manifest(row: Pair): Manifest | null {
    return row.manifest ? JSON.parse(row.manifest) as Manifest : null;
  }

  private folder(blob: string): string {
    if (!/^[a-f0-9]{32}$/.test(blob)) throw new Error("invalid blob id");
    return path.join(loadConfig().dataDir, "car-wallpaper-inbox", blob);
  }

  private noCache(reply: FastifyReply) {
    reply.header("Cache-Control", "no-store").header("X-Content-Type-Options", "nosniff");
  }

  private async cleanup() {
    const expired = await this.db.$queryRaw<Pair[]>`SELECT code, upload_hash, receive_hash, owner, claim_hash, claim_source, manifest,
      CAST(expires AS TEXT) AS expires FROM v2_car_wallpaper_pairs WHERE expires <= ${Date.now()} LIMIT 50`;
    for (const item of expired) {
      const deleted = await this.db.$executeRaw`DELETE FROM v2_car_wallpaper_pairs
        WHERE code = ${item.code} AND upload_hash = ${item.upload_hash} AND expires <= ${Date.now()}`;
      const manifest = this.manifest(item);
      if (deleted && manifest) await rm(this.folder(manifest.blob), { recursive: true, force: true });
    }
  }
}
