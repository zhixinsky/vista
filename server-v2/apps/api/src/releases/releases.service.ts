import { createHash, randomUUID } from "node:crypto";
import { createReadStream, createWriteStream } from "node:fs";
import { mkdir, rename, stat, unlink } from "node:fs/promises";
import { Transform } from "node:stream";
import { pipeline } from "node:stream/promises";
import path from "node:path";
import { HttpException, Inject, Injectable } from "@nestjs/common";
import type { FastifyRequest } from "fastify";
import { loadConfig } from "@carvista/config";
import { PrismaService } from "../prisma/prisma.module";
import { nowStamp } from "../common/time";
import { compareVersion, inspectIpa, numericVersion } from "./ipa";

export type Release = {
  id: string;
  version: string;
  build: string;
  bundle_id: string;
  min_ios: string;
  channel: string;
  notes: string;
  status: string;
  min_build: string;
  api_version: number;
  bytes: number;
  sha256: string;
  created_at: string;
  published_at: string | null;
  downloads: number;
};
@Injectable()
export class ReleasesService {
  constructor(@Inject(PrismaService) private readonly db: PrismaService) {}
  private folder() {
    return path.join(loadConfig().dataDir, "app-releases");
  }
  async list() {
    const rows = await this.db.$queryRaw<
      Release[]
    >`SELECT * FROM v2_app_releases ORDER BY created_at DESC`;
    return { items: rows.map(jsonRelease) };
  }
  // One IPA in, one temporary file out: the upload and the replace flow only
  // differ in what they do with the verified result.
  private async receiveIpa(request: FastifyRequest, temporary: string) {
    const fields: Record<string, string> = {};
    let bytes = 0,
      gotFile = false;
    const hash = createHash("sha256");
    for await (const part of request.parts({
      limits: {
        fileSize: 512 * 1024 * 1024,
        files: 1,
        fields: 8,
        fieldSize: 20000,
      },
    })) {
      if (part.type === "field") {
        if (part.valueTruncated) throw new HttpException("字段内容过长", 400);
        fields[part.fieldname] = String(part.value);
        continue;
      }
      if (
        part.fieldname !== "file" ||
        !part.filename.toLowerCase().endsWith(".ipa")
      ) {
        part.file.resume();
        throw new HttpException("请选择 IPA 安装包", 400);
      }
      gotFile = true;
      const meter = new Transform({
        transform(chunk: Buffer, _encoding, done) {
          bytes += chunk.length;
          hash.update(chunk);
          done(null, chunk);
        },
      });
      await pipeline(
        part.file,
        meter,
        createWriteStream(temporary, { flags: "wx" }),
      );
      if (part.file.truncated) throw new HttpException("IPA 不能超过 512 MiB", 413);
    }
    if (!gotFile || !bytes) throw new HttpException("请选择 IPA 安装包", 400);
    return { fields, bytes, sha256: hash.digest("hex"), meta: await inspectIpa(temporary) };
  }
  private fail(error: unknown): never {
    if (error instanceof HttpException) throw error;
    if (String(error).includes("UNIQUE constraint"))
      throw new HttpException("此渠道已存在相同 Build 的安装包", 409);
    if ((error as { code?: string }).code === "FST_REQ_FILE_TOO_LARGE")
      throw new HttpException("IPA 不能超过 512 MiB", 413);
    if (
      /^FST_(FILES_LIMIT|FIELDS_LIMIT|PARTS_LIMIT|INVALID_MULTIPART_CONTENT_TYPE)$/.test(
        (error as { code?: string }).code || "",
      )
    )
      throw new HttpException("请使用一个 IPA 文件和有效的版本字段", 400);
    throw error;
  }
  async upload(request: FastifyRequest) {
    const id = randomUUID(),
      folder = this.folder();
    await mkdir(folder, { recursive: true });
    const temporary = path.join(folder, `${id}.part`),
      target = path.join(folder, `${id}.ipa`);
    try {
      const { fields, bytes, sha256, meta } = await this.receiveIpa(
        request,
        temporary,
      );
      const expectedBundle = process.env.CARVISTA_BUNDLE_ID || "local.carvista";
      if (meta.bundleId !== expectedBundle)
        throw new HttpException(
          `安装包 Bundle ID 必须是 ${expectedBundle}`,
          400,
        );
      const channel = fields.channel || "stable",
        notes = (fields.notes || "").trim(),
        minBuild = fields.min_build || "0";
      if (
        !["stable", "beta"].includes(channel) ||
        notes.length > 10000 ||
        !numericVersion(minBuild) ||
        compareVersion(minBuild, meta.build) > 0
      )
        throw new HttpException("请检查渠道、更新说明和最低支持 Build", 400);
      await rename(temporary, target);
      await this.db
        .$executeRaw`INSERT INTO v2_app_releases (id, version, build, bundle_id, min_ios, channel, notes, min_build, bytes, sha256, created_at)
        VALUES (${id}, ${meta.version}, ${meta.build}, ${meta.bundleId}, ${meta.minIos}, ${channel}, ${notes}, ${minBuild}, ${bytes}, ${sha256}, ${nowStamp()})`;
      return this.get(id);
    } catch (error) {
      await unlink(temporary).catch(() => undefined);
      await unlink(target).catch(() => undefined);
      return this.fail(error);
    }
  }
  // Replacing keeps the row id, so the download link stays the same while the
  // package, size and digest follow the new file. The old package is moved aside
  // first and restored if the database update fails, so a record never points at
  // bytes that were only half swapped.
  async replace(id: string, request: FastifyRequest) {
    const row = await this.get(id);
    if (row.status === "published")
      throw new HttpException("请先下架，再替换安装包", 409);
    await this.file(id, false);
    const folder = this.folder(),
      temporary = path.join(folder, `${id}.part`),
      target = path.join(folder, `${id}.ipa`),
      previous = path.join(folder, `${id}.old`);
    try {
      const { fields, bytes, sha256, meta } = await this.receiveIpa(
        request,
        temporary,
      );
      const expectedBundle = process.env.CARVISTA_BUNDLE_ID || "local.carvista";
      if (meta.bundleId !== expectedBundle)
        throw new HttpException(
          `安装包 Bundle ID 必须是 ${expectedBundle}`,
          400,
        );
      const channel = fields.channel || row.channel,
        notes = String(fields.notes ?? row.notes).trim(),
        minBuild = fields.min_build || row.min_build;
      if (
        !["stable", "beta"].includes(channel) ||
        notes.length > 10000 ||
        !numericVersion(minBuild) ||
        compareVersion(minBuild, meta.build) > 0
      )
        throw new HttpException("请检查渠道、更新说明和最低支持 Build", 400);
      await rename(target, previous);
      try {
        await rename(temporary, target);
        await this.db
          .$executeRaw`UPDATE v2_app_releases SET version = ${meta.version}, build = ${meta.build}, bundle_id = ${meta.bundleId}, min_ios = ${meta.minIos}, channel = ${channel}, notes = ${notes}, min_build = ${minBuild}, bytes = ${bytes}, sha256 = ${sha256}, created_at = ${nowStamp()} WHERE id = ${id}`;
      } catch (error) {
        await unlink(target).catch(() => undefined);
        await rename(previous, target).catch(() => undefined);
        throw error;
      }
      await unlink(previous).catch(() => undefined);
      return this.get(id);
    } catch (error) {
      await unlink(temporary).catch(() => undefined);
      return this.fail(error);
    }
  }
  async remove(id: string) {
    const row = await this.get(id);
    if (row.status === "published")
      throw new HttpException("请先下架，再删除版本", 409);
    const file = path.join(this.folder(), `${id}.ipa`);
    await this.db.$executeRaw`DELETE FROM v2_app_releases WHERE id = ${id}`;
    await unlink(file).catch(() => undefined);
    return { ok: true };
  }
  async get(id: string): Promise<Release> {
    const rows = await this.db.$queryRaw<
      Release[]
    >`SELECT * FROM v2_app_releases WHERE id = ${id}`;
    if (!rows[0]) throw new HttpException("版本不存在", 404);
    return jsonRelease(rows[0]);
  }
  async edit(id: string, body: { notes?: unknown; min_build?: unknown }) {
    const row = await this.get(id);
    if (row.status === "published")
      throw new HttpException("请先下架，再修改版本说明或兼容策略", 409);
    const notes = String(body.notes ?? row.notes).trim(),
      minBuild = String(body.min_build ?? row.min_build);
    if (
      notes.length > 10000 ||
      !numericVersion(minBuild) ||
      compareVersion(minBuild, row.build) > 0
    )
      throw new HttpException("请检查更新说明和最低支持 Build", 400);
    const changed = await this.db
      .$executeRaw`UPDATE v2_app_releases SET notes = ${notes}, min_build = ${minBuild} WHERE id = ${id} AND status != 'published'`;
    if (!changed) throw new HttpException("版本状态已变化，请刷新后重试", 409);
    return this.get(id);
  }
  async status(id: string, status: unknown) {
    if (!["published", "withdrawn"].includes(String(status)))
      throw new HttpException("版本状态无效", 400);
    const row = await this.get(id);
    if (status === "published") {
      const found = await this.file(row.id, false);
      const digest = createHash("sha256");
      for await (const chunk of createReadStream(found.file))
        digest.update(chunk);
      if (digest.digest("hex") !== row.sha256)
        throw new HttpException("安装包校验失败，不能发布", 409);
    }
    await this.db
      .$executeRaw`UPDATE v2_app_releases SET status = ${String(status)}, published_at = CASE WHEN ${String(status)} = 'published' THEN ${nowStamp()} ELSE published_at END WHERE id = ${id}`;
    return this.get(id);
  }
  async file(id: string, publicOnly: boolean) {
    const release = await this.get(id);
    if (publicOnly && release.status !== "published")
      throw new HttpException("版本已下架或尚未发布", 404);
    if (!/^[a-f0-9-]{36}$/.test(id)) throw new HttpException("版本不存在", 404);
    const file = path.join(this.folder(), `${id}.ipa`);
    const info = await stat(file).catch(() => null);
    if (!info || info.size !== release.bytes)
      throw new HttpException("安装包缺失或大小不符，请重新上传", 404);
    return { release, file };
  }
  async download(id: string, publicOnly: boolean) {
    const found = await this.file(id, publicOnly);
    if (publicOnly)
      await this.db
        .$executeRaw`UPDATE v2_app_releases SET downloads = downloads + 1 WHERE id = ${id}`;
    return { ...found, stream: createReadStream(found.file) };
  }
  async check(query: Record<string, string | undefined>) {
    const {
      build = "",
      ios = "",
      channel = "stable",
      bundle_id = "local.carvista",
    } = query;
    if (
      !numericVersion(build) ||
      !numericVersion(ios) ||
      !["stable", "beta"].includes(channel)
    )
      throw new HttpException("更新检查参数无效", 400);
    const installed = await this.db.$queryRaw<Release[]>`
      SELECT * FROM v2_app_releases
      WHERE status = 'published' AND bundle_id = ${bundle_id} AND build = ${build}
      ORDER BY published_at DESC, created_at DESC, id DESC
    `;
    const matched = installed.filter(r => !query.version || r.version === query.version);
    // The same binary may be published in both channels. Do not guess then.
    const current_release = matched.length && new Set(matched.map(r => r.channel)).size === 1
      ? { version: matched[0].version, build: matched[0].build, channel: matched[0].channel }
      : null;
    const rows = await this.db.$queryRaw<
      Release[]
    >`SELECT * FROM v2_app_releases WHERE status = 'published' AND bundle_id = ${bundle_id} AND (channel = 'stable' OR channel = ${channel})`;
    const candidates = rows
      .filter(
        (r) =>
          compareVersion(r.min_ios, ios) <= 0 && Number(r.api_version) === 2,
      )
      .sort((a, b) => compareVersion(b.build, a.build));
    const latest = candidates[0];
    if (!latest || compareVersion(latest.build, build) <= 0)
      return {
        api_version: 2,
        current_release,
        update_available: false,
        required: false,
        release: null,
      };
    const release = jsonRelease(latest);
    return {
      api_version: 2,
      current_release,
      update_available: true,
      required: compareVersion(build, release.min_build) < 0,
      release: {
        ...release,
        download_url: `${loadConfig().publicUrl}/api/app/releases/${release.id}/download`,
      },
    };
  }
}
function jsonRelease(row: Release): Release {
  return {
    ...row,
    bytes: Number(row.bytes),
    downloads: Number(row.downloads),
    api_version: Number(row.api_version),
  };
}
