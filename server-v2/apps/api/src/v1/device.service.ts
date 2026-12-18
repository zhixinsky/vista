import { createHash, randomBytes, randomInt, randomUUID } from "node:crypto";
import { HttpException, Inject, Injectable } from "@nestjs/common";
import type { FastifyRequest } from "fastify";
import { clientIp } from "../common/public-url";
import { RateLimiter } from "../common/rate-limit";
import { canonicalUuid, clip } from "../common/text";
import { nowStamp } from "../common/time";
import { PrismaService } from "../prisma/prisma.module";

const ALPHABET = "abcdefghijkmnpqrstuvwxyz23456789";

export type DeviceRow = { id: string };

@Injectable()
export class DeviceService {
  constructor(
    @Inject(PrismaService) private readonly prisma: PrismaService,
    @Inject(RateLimiter) private readonly limiter: RateLimiter,
  ) {}

  async register(
    request: FastifyRequest,
    body: unknown,
  ): Promise<{ device_token: string }> {
    if (this.limiter.limited(`register:${clientIp(request)}`, 10, 3600)) {
      throw new HttpException("登记过于频繁", 429);
    }
    if (!body || typeof body !== "object" || Array.isArray(body)) {
      throw new HttpException("install_id 无效", 400);
    }
    const record = body as Record<string, unknown>;
    let installId: string;
    try {
      installId = canonicalUuid(record.install_id ?? "");
    } catch {
      throw new HttpException("install_id 无效", 400);
    }
    const token = randomBytes(32).toString("base64url");
    const tokenHash = hashToken(token);
    const seen = nowStamp();
    const profile = {
      appVersion: clip(record.app_version, 40),
      iosVersion: clip(record.ios_version, 40),
      deviceModel: clip(record.device_model, 40),
      deviceMachine: clip(record.device_machine, 40),
      lastSeen: seen,
    };
    const existing = await this.prisma.device.findUnique({
      where: { installId },
      select: { id: true, iosVersion: true },
    });
    if (existing) {
      await this.prisma.device.update({
        where: { id: existing.id },
        data: { tokenHash, ...profile },
      });
    } else {
      await this.prisma.device.create({
        data: {
          id: randomUUID(),
          installId,
          tokenHash,
          internalName: await this.internalName(),
          firstSeen: seen,
          ...profile,
        },
      });
    }
    const saved = await this.prisma.device.findUniqueOrThrow({
      where: { installId },
      select: { id: true },
    });
    await this.prisma
      .$executeRaw`INSERT INTO v2_device_profiles (device_id, ios_build, app_build, api_version)
      VALUES (${saved.id}, ${clip(record.ios_build, 40)}, ${clip(record.app_build, 40)}, ${record.api_version === 2 ? 2 : 1})
      ON CONFLICT(device_id) DO UPDATE SET
        api_version = excluded.api_version,
        ios_build = CASE WHEN excluded.ios_build != '' OR ${existing?.iosVersion ?? ""} != ${profile.iosVersion} THEN excluded.ios_build ELSE ios_build END,
        app_build = CASE WHEN excluded.app_build != '' THEN excluded.app_build ELSE app_build END`;
    return { device_token: token };
  }

  async require(request: FastifyRequest): Promise<DeviceRow> {
    const header = request.headers.authorization ?? "";
    if (!header.toLowerCase().startsWith("bearer "))
      throw new HttpException("Unauthorized", 401);
    const tokenHash = hashToken(header.slice(header.indexOf(" ") + 1).trim());
    const row = await this.prisma.device.findFirst({
      where: { tokenHash },
      select: { id: true },
    });
    if (!row) throw new HttpException("Unauthorized", 401);
    return row;
  }

  async optional(request: FastifyRequest): Promise<DeviceRow | null> {
    const header = request.headers.authorization ?? "";
    if (!header.toLowerCase().startsWith("bearer ")) return null;
    try {
      return await this.require(request);
    } catch (error) {
      if (error instanceof HttpException && error.getStatus() === 401)
        return null;
      throw error;
    }
  }

  private async internalName(): Promise<string> {
    for (let attempt = 0; attempt < 8; attempt += 1) {
      let name = "cv-";
      for (let index = 0; index < 8; index += 1)
        name += ALPHABET[randomInt(ALPHABET.length)];
      const taken = await this.prisma.device.findUnique({
        where: { internalName: name },
        select: { id: true },
      });
      if (!taken) return name;
    }
    throw new HttpException("无法分配内部用户名", 500);
  }
}

function hashToken(token: string): string {
  return createHash("sha256").update(token, "utf8").digest("hex");
}
