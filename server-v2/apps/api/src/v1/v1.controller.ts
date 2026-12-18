import path from "node:path";
import { WallpaperCodeService } from "./wallpaper-code.service";
import { HttpException } from "@nestjs/common";
import { PrismaService } from "../prisma/prisma.module";
import { CompatibilityService } from "./compatibility.service";
import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import { Body, Controller, Delete, Get, Header, HttpCode, Inject, Param, Patch, Post, Query, Req, Res } from "@nestjs/common";
import type { FastifyReply, FastifyRequest } from "fastify";
import { publicBase } from "../common/public-url";
import { supportQrFile, supportQrUrl } from "../common/app-config";
import { DeviceService } from "./device.service";
import { GalleryService } from "./gallery.service";
import { ShareService } from "./share.service";
import { TelemetryService } from "./telemetry.service";

type RawRequest = FastifyRequest & { rawBody?: Buffer };

@Controller()
export class V1Controller {
  constructor(
    @Inject(PrismaService) private readonly db: PrismaService,
    @Inject(WallpaperCodeService) private readonly codes: WallpaperCodeService,
    @Inject(CompatibilityService) private readonly compatibility: CompatibilityService,
    @Inject(DeviceService) private readonly devices: DeviceService,
    @Inject(GalleryService) private readonly gallery: GalleryService,
    @Inject(TelemetryService) private readonly telemetry: TelemetryService,
    @Inject(ShareService) private readonly shares: ShareService,
  ) {}

  @Get("v1/default-wallpapers")
  @Header("Cache-Control", "no-store")
  async defaultWallpapers() {
    const rows = await this.db.$queryRaw<Array<{ groups_json: string; updated_at: string }>>`SELECT groups_json, updated_at FROM v2_restore_config WHERE id = 1`;
    return { groups: rows.length ? JSON.parse(rows[0].groups_json) : [], updated_at: rows[0]?.updated_at ?? null };
  }

  @Get("v1/default-wallpapers/:group/:mode")
  @Header("Cache-Control", "no-store")
  async defaultWallpaperImage(@Param("group") group: string, @Param("mode") mode: string, @Res() reply: FastifyReply) {
    const allowed = new Set(["Black", "Blue", "Brown", "DarkBlue", "Green", "Grey", "Hero", "Lilac", "Purple", "Red", "Teal"]);
    if (!allowed.has(group) || !["Dark", "Light"].includes(mode)) throw new HttpException("Not Found", 404);
    const config = await this.defaultWallpapers();
    if (!Array.isArray(config.groups) || !config.groups.includes(group)) throw new HttpException("Not Found", 404);
    try {
      const file = path.resolve(__dirname, "../../default-wallpapers", `CARWallpaper${group}-${mode}-16.jpg`);
      reply.header("content-type", "image/jpeg").send(await readFile(file));
    } catch { throw new HttpException("Not Found", 404); }
  }

  @Get("v1/app-config")
  @Header("Cache-Control", "no-store")
  appConfig() {
    return { supportQrUrl: supportQrUrl() };
  }

  @Get("v1/app-config/support-qr")
  async supportQr(@Res() reply: FastifyReply) {
    try {
      const data = await readFile(supportQrFile());
      reply.header("content-type", "image/png").header("cache-control", "public, max-age=60").send(data);
    } catch {
      throw new HttpException("Not Found", 404);
    }
  }

  @Get("v1/compatibility")
  @Header("Cache-Control", "no-store")
  supportedDevices() { return this.compatibility.list(); }

  @Post("v1/devices")
  @HttpCode(200)
  register(@Req() request: FastifyRequest, @Body() body: unknown) {
    return this.devices.register(request, body);
  }

  @Get("v1/gallery/categories")
  @Header("Cache-Control", "no-store")
  async categories() {
    return { items: await this.gallery.categories() };
  }

  @Get("v1/gallery/categories/:categoryId/groups")
  @Header("Cache-Control", "no-store")
  async groups(@Param("categoryId") categoryId: string, @Req() request: FastifyRequest) {
    return { items: await this.gallery.groups(categoryId, publicBase(request)) };
  }

  @Get("v1/catalog/:collection")
  async catalog(
    @Param("collection") collection: string,
    @Req() request: FastifyRequest,
    @Res() reply: FastifyReply,
  ) {
    const raw = await this.gallery.catalog(collection, publicBase(request));
    const etag = `"${createHash("sha256").update(raw).digest("hex")}"`;
    reply.header("etag", etag);
    if (request.headers["if-none-match"] === etag) {
      reply.status(304).send();
      return;
    }
    reply.header("content-type", "application/json").send(raw);
  }

  @Get("v1/media/:assetId/:kind")
  async media(@Param("assetId") assetId: string, @Param("kind") kind: string, @Res() reply: FastifyReply) {
    const found = await this.gallery.media(assetId, kind);
    reply.header("cache-control", "no-cache").header("content-type", found.type).send(await readFile(found.file));
  }

  @Post("v1/events")
  @HttpCode(200)
  async events(@Req() request: FastifyRequest, @Body() body: unknown) {
    const device = await this.devices.require(request);
    return this.telemetry.events(device.id, body);
  }

  @Post("v1/reports")
  @HttpCode(200)
  async reports(@Req() request: RawRequest) {
    const device = await this.devices.require(request);
    return this.telemetry.report(device.id, request.rawBody ?? Buffer.alloc(0));
  }

  @Post("v1/works")
  @HttpCode(200)
  async works(@Req() request: FastifyRequest) {
    const device = await this.devices.require(request);
    return this.telemetry.work(device.id, request);
  }

  @Post("v1/wallpaper-codes")
  async createWallpaperCode(@Req() request: FastifyRequest) {
    const device = await this.devices.require(request);
    return this.codes.create(device.id, request);
  }

  @Get("v1/wallpaper-codes/:code")
  async wallpaperCode(@Req() request: FastifyRequest, @Param("code") code: string) {
    return this.codes.lookup(code, request.ip);
  }

  @Get("v1/wallpaper-codes/:code/files/:index")
  async wallpaperCodeFile(@Req() request: FastifyRequest, @Param("code") code: string, @Param("index") index: string, @Res() reply: FastifyReply) {
    const data = await this.codes.file(code, index, request.ip);
    reply.header("content-type", "application/octet-stream").send(data);
  }

  @Delete("v1/wallpaper-codes/:code")
  async deleteWallpaperCode(@Req() request: FastifyRequest, @Param("code") code: string) {
    const device = await this.devices.require(request);
    return this.codes.remove(device.id, code);
  }

  @Get("v1/shares")
  async shareList(@Req() request: FastifyRequest, @Query("sort") sort?: string) {
    const device = await this.devices.optional(request);
    return { items: await this.shares.list(device?.id ?? "", publicBase(request), sort) };
  }

  @Post("v1/shares")
  @HttpCode(200)
  async createShare(@Req() request: FastifyRequest) {
    const device = await this.devices.require(request);
    return this.shares.create(device.id, request);
  }

  @Get("v1/shares/:shareId/metadata")
  metadata(@Req() request: FastifyRequest, @Param("shareId") shareId: string) {
    return this.devices.require(request).then((device) => this.shares.metadata(device.id, shareId));
  }

  @Delete("v1/shares/:shareId")
  removeShare(@Req() request: FastifyRequest, @Param("shareId") shareId: string) {
    return this.devices.require(request).then((device) => this.shares.remove(device.id, shareId));
  }

  @Patch("v1/shares/:shareId/metadata")
  update(@Req() request: FastifyRequest, @Param("shareId") shareId: string) {
    return this.devices.require(request).then((device) => this.shares.update(device.id, shareId, request));
  }

  @Post("v1/shares/:shareId/like")
  @HttpCode(200)
  like(@Req() request: FastifyRequest, @Param("shareId") shareId: string) {
    return this.devices.require(request).then((device) => this.shares.like(device.id, shareId));
  }

  @Get("v1/shares/:shareId/comments")
  async comments(@Req() request: FastifyRequest, @Param("shareId") shareId: string, @Query("offset") offset?: string) {
    const device = await this.devices.optional(request);
    return this.shares.comments(shareId, offset, device?.id ?? "");
  }

  @Post("v1/shares/:shareId/comments/:commentId/like")
  @HttpCode(200)
  commentLike(@Req() request: FastifyRequest, @Param("shareId") shareId: string, @Param("commentId") commentId: string, @Body() body: { liked?: unknown }) {
    return this.devices.require(request).then(device => this.shares.likeComment(device.id, shareId, commentId, body?.liked));
  }

  @Post("v1/shares/:shareId/comments")
  @HttpCode(200)
  comment(@Req() request: FastifyRequest, @Param("shareId") shareId: string, @Body() body: unknown) {
    return this.devices.require(request).then(device => this.shares.comment(device.id, shareId, body));
  }

  @Get("v1/shares/:shareId/:kind")
  async shareMedia(@Param("shareId") shareId: string, @Param("kind") kind: string, @Res() reply: FastifyReply) {
    const found = await this.shares.media(shareId, kind);
    reply.header("content-type", found.type).send(await readFile(found.file));
  }
}
