import { createHash, randomBytes, randomInt, randomUUID } from "node:crypto";
import { Controller, Get, HttpException, Inject, Param, Post, Req, Res } from "@nestjs/common";
import type { FastifyReply, FastifyRequest } from "fastify";
import sharp from "sharp";
import { RateLimiter } from "../common/rate-limit";
import { PrismaService } from "../prisma/prisma.module";
import { DeviceService } from "./device.service";

const alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
const hash = (value: string | Buffer) => createHash("sha256").update(value).digest("hex");
const maxBytes = 12 * 1024 * 1024;
type Mode = "single" | "light" | "dark";
type Image = { mode: Mode; width: number; height: number; bytes: number; sha256: string };
type Work = { id: string; images: string; saved: number };

@Controller("v1/car-wallpaper/sync")
export class CarWallpaperSyncController {
  constructor(@Inject(PrismaService) private readonly db: PrismaService,
              @Inject(DeviceService) private readonly devices: DeviceService,
              @Inject(RateLimiter) private readonly limit: RateLimiter) {}

  @Post("cars")
  async createCar(@Req() request: FastifyRequest, @Res({ passthrough: true }) reply: FastifyReply) {
    reply.header("Cache-Control", "no-store");
    if (this.limit.limited(`car-sync-create:${request.ip}`, 15, 300)) throw new HttpException("请稍后重试", 429);
    const id = randomUUID();
    const token = randomBytes(32).toString("base64url");
    const now = Date.now();
    await this.db.$executeRaw`DELETE FROM v2_car_sync_cars WHERE owner IS NULL AND expires <= ${now}`;
    for (let attempt = 0; attempt < 8; attempt++) {
      const code = Array.from({ length: 8 }, () => alphabet[randomInt(alphabet.length)]).join("");
      if (await this.db.$executeRaw`INSERT OR IGNORE INTO v2_car_sync_cars (id, token_hash, code, expires)
        VALUES (${id}, ${hash(token)}, ${code}, ${now + 300_000})`) return { id, token, code };
    }
    throw new HttpException("无法生成绑定码", 503);
  }

  @Post("bind/:code")
  async bind(@Param("code") rawCode: string, @Req() request: FastifyRequest) {
    const owner = (await this.devices.require(request)).id;
    if (this.limit.limited(`car-sync-bind:${owner}`, 10, 300) ||
        this.limit.limited(`car-sync-bind-ip:${request.ip}`, 45, 300)) throw new HttpException("请稍后重试", 429);
    const code = rawCode.trim().toUpperCase();
    const [car] = await this.db.$queryRaw<Array<{ id: string }>>`UPDATE v2_car_sync_cars SET owner = ${owner}
      WHERE code = ${code} AND expires > ${Date.now()} AND (owner IS NULL OR owner = ${owner}) RETURNING id`;
    if (!car) throw new HttpException("绑定码无效或已过期", 404);
    return car;
  }

  @Post("cars/:car/works/:work")
  async publish(@Param("car") car: string, @Param("work") work: string, @Req() request: FastifyRequest) {
    const owner = (await this.devices.require(request)).id;
    await this.requireOwner(car, owner);
    if (!/^[a-f0-9-]{36}$/i.test(work) || !request.isMultipart()) throw new HttpException("作品格式无效", 400);
    if (this.limit.limited(`car-sync-publish:${owner}`, 15, 300)) throw new HttpException("请稍后重试", 429);
    const files = new Map<Mode, Buffer>();
    for await (const part of request.parts({ limits: { files: 2, fields: 0, fileSize: maxBytes } })) {
      const mode = part.fieldname as Mode;
      if (part.type !== "file" || !["single", "light", "dark"].includes(mode) || files.has(mode)) {
        throw new HttpException("请选择单图或一组浅色与深色图片", 400);
      }
      try {
        const data = await part.toBuffer();
        const image = sharp(data, { failOn: "warning", limitInputPixels: 6008 * 934 });
        const info = await image.metadata();
        if (!["jpeg", "png"].includes(info.format ?? "") || info.width !== 6008 || info.height !== 934 ||
            (info.pages ?? 1) !== 1 || (info.orientation ?? 1) !== 1) throw new Error("invalid image");
        files.set(mode, await image.flatten({ background: "#000" }).jpeg({ quality: 95 }).toBuffer());
      } catch (error) {
        if ((error as { code?: string }).code === "FST_REQ_FILE_TOO_LARGE") throw new HttpException("每张图片上限 12 MB", 413);
        throw new HttpException("请选择 6008 × 934 的 JPEG 或 PNG 成品", 400);
      }
    }
    if (!(files.size === 1 && files.has("single")) && !(files.size === 2 && files.has("light") && files.has("dark"))) {
      throw new HttpException("浅色与深色图片必须一起提交", 400);
    }
    const first = files.get("single") ?? files.get("light")!;
    const dark = files.get("dark") ?? null;
    const images = Array.from(files, ([mode, data]) => ({ mode, width: 6008, height: 934, bytes: data.length, sha256: hash(data) }));
    const manifest = JSON.stringify(images);
    await this.db.$executeRaw`INSERT OR IGNORE INTO v2_car_sync_works (car, id, images, first_image, dark_image, created)
      VALUES (${car}, ${work}, ${manifest}, ${first}, ${dark}, ${Date.now()})`;
    return this.workStatus(car, work);
  }

  @Get("cars/:car/works/:work/status")
  async status(@Param("car") car: string, @Param("work") work: string, @Req() request: FastifyRequest,
               @Res({ passthrough: true }) reply: FastifyReply) {
    reply.header("Cache-Control", "no-store");
    await this.requireOwner(car, (await this.devices.require(request)).id);
    return this.workStatus(car, work);
  }

  @Get("cars/:car/works")
  async list(@Param("car") car: string, @Req() request: FastifyRequest, @Res({ passthrough: true }) reply: FastifyReply) {
    reply.header("Cache-Control", "no-store");
    await this.requireCar(car, request);
    const rows = await this.db.$queryRaw<Work[]>`SELECT id, images, saved FROM v2_car_sync_works
      WHERE car = ${car} AND saved = 0 ORDER BY created, id LIMIT 20`;
    return { items: rows.map(row => ({ id: row.id, images: JSON.parse(row.images) as Image[] })) };
  }

  @Get("cars/:car/works/:work/images/:mode")
  async image(@Param("car") car: string, @Param("work") work: string, @Param("mode") mode: string,
              @Req() request: FastifyRequest, @Res() reply: FastifyReply) {
    await this.requireCar(car, request);
    const [row] = await this.db.$queryRaw<Array<{ image: Uint8Array | null; images: string }>>`
      SELECT CASE WHEN ${mode} = 'dark' THEN dark_image ELSE first_image END AS image, images
      FROM v2_car_sync_works WHERE car = ${car} AND id = ${work} AND saved = 0`;
    if (!row?.image || !(JSON.parse(row.images) as Image[]).some(image => image.mode === mode)) {
      throw new HttpException("图片不存在", 404);
    }
    return reply.header("Cache-Control", "no-store").type("image/jpeg").send(Buffer.from(row.image));
  }

  @Post("cars/:car/works/:work/receipt")
  async receipt(@Param("car") car: string, @Param("work") work: string, @Req() request: FastifyRequest) {
    await this.requireCar(car, request);
    await this.db.$executeRaw`UPDATE v2_car_sync_works SET saved = 1, first_image = NULL, dark_image = NULL
      WHERE car = ${car} AND id = ${work} AND saved = 0`;
    return this.workStatus(car, work);
  }

  private async workStatus(car: string, work: string) {
    const [row] = await this.db.$queryRaw<Work[]>`SELECT id, saved FROM v2_car_sync_works WHERE car = ${car} AND id = ${work}`;
    if (!row) throw new HttpException("作品不存在", 404);
    return { id: row.id, state: row.saved ? "saved" : "pending" };
  }

  private async requireOwner(car: string, owner: string) {
    const [row] = await this.db.$queryRaw<Array<{ id: string }>>`SELECT id FROM v2_car_sync_cars WHERE id = ${car} AND owner = ${owner}`;
    if (!row) throw new HttpException("请先绑定车机", 403);
  }

  private async requireCar(car: string, request: FastifyRequest) {
    const token = /^Bearer ([A-Za-z0-9_-]{43})$/i.exec(request.headers.authorization ?? "")?.[1];
    if (!token) throw new HttpException("车机凭证无效", 403);
    const [row] = await this.db.$queryRaw<Array<{ owner: string | null; expired: number }>>`
      SELECT owner, expires <= ${Date.now()} AS expired FROM v2_car_sync_cars WHERE id = ${car} AND token_hash = ${hash(token)}`;
    if (!row || (!row.owner && row.expired)) throw new HttpException("车机凭证无效", 403);
    if (!row.owner) throw new HttpException("等待手机绑定", 409);
  }
}
