import assert from "node:assert/strict";
import { createHash, randomUUID } from "node:crypto";
import { mkdtempSync, readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import test, { after, before } from "node:test";
import { DatabaseSync } from "node:sqlite";
import type { NestFastifyApplication } from "@nestjs/platform-fastify";
import sharp from "sharp";
import { pythonDumps } from "../../src/common/json";
import { PrismaService } from "../../src/prisma/prisma.module";
import { createApp } from "../../src/app.factory";

const dataDir = mkdtempSync(path.join(tmpdir(), "carvista-v1-"));
const databasePath = path.join(dataDir, "carvista.sqlite");
process.env.CARVISTA_ADMIN_USER = "admin";
process.env.CARVISTA_ADMIN_PASSWORD = "secret";
process.env.CARVISTA_SESSION_SECRET = "test-secret";
process.env.CARVISTA_DATA = dataDir;
process.env.DATABASE_URL = `file:${databasePath.replaceAll("\\", "/")}`;
process.env.NODE_ENV = "test";
delete process.env.CARVISTA_PUBLIC_URL;

const schema = new DatabaseSync(databasePath);
schema.exec(`
  CREATE TABLE devices (
    id TEXT PRIMARY KEY, install_id TEXT NOT NULL UNIQUE, token_hash TEXT NOT NULL,
    internal_name TEXT NOT NULL UNIQUE, app_version TEXT, ios_version TEXT,
    device_model TEXT, device_machine TEXT, first_seen TEXT NOT NULL, last_seen TEXT NOT NULL
  );
  CREATE TABLE assets (
    id TEXT PRIMARY KEY, collection TEXT NOT NULL, title TEXT NOT NULL, sort_order INTEGER NOT NULL,
    published INTEGER NOT NULL DEFAULT 0, original_path TEXT, preview_path TEXT, width INTEGER,
    height INTEGER, bytes INTEGER, content_hash TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL
  );
  CREATE TABLE gallery_categories (
    id TEXT PRIMARY KEY, title TEXT NOT NULL, kind TEXT NOT NULL, sort_order INTEGER NOT NULL,
    hidden INTEGER NOT NULL DEFAULT 0, published INTEGER NOT NULL DEFAULT 1, parent_id TEXT
  );
  CREATE TABLE events (
    id TEXT PRIMARY KEY, device_id TEXT NOT NULL, type TEXT NOT NULL, ok INTEGER, at TEXT NOT NULL,
    payload TEXT NOT NULL, app_version TEXT, ios_version TEXT, FOREIGN KEY(device_id) REFERENCES devices(id)
  );
  CREATE TABLE works (
    id TEXT PRIMARY KEY, device_id TEXT NOT NULL, created_at TEXT NOT NULL, source TEXT,
    source_asset_id TEXT, width INTEGER, height INTEGER, mode TEXT, preview_path TEXT, original_path TEXT,
    FOREIGN KEY(device_id) REFERENCES devices(id)
  );
  CREATE TABLE reports (
    id TEXT PRIMARY KEY, device_id TEXT NOT NULL, created_at TEXT NOT NULL, app_version TEXT,
    ios_version TEXT, summary TEXT, path TEXT NOT NULL, bytes INTEGER, FOREIGN KEY(device_id) REFERENCES devices(id)
  );
  CREATE TABLE shares (
    id TEXT PRIMARY KEY, device_id TEXT NOT NULL, title TEXT NOT NULL, description TEXT NOT NULL DEFAULT '',
    width INTEGER, height INTEGER, preview_path TEXT NOT NULL, original_path TEXT NOT NULL, created_at TEXT NOT NULL,
    author TEXT NOT NULL DEFAULT '', likes_offset INTEGER NOT NULL DEFAULT 0, published INTEGER NOT NULL DEFAULT 1,
    FOREIGN KEY(device_id) REFERENCES devices(id)
  );
  CREATE TABLE share_likes (
    share_id TEXT NOT NULL, device_id TEXT NOT NULL, created_at TEXT NOT NULL,
    PRIMARY KEY (share_id, device_id),
    FOREIGN KEY(share_id) REFERENCES shares(id) ON DELETE CASCADE,
    FOREIGN KEY(device_id) REFERENCES devices(id)
  );
  CREATE TABLE seeded_files (key TEXT PRIMARY KEY);
`);
schema.close();

let app: NestFastifyApplication;
let jpeg: Buffer = Buffer.alloc(0);
let png: Buffer = Buffer.alloc(0);
let registerCount = 0;

before(async () => {
  jpeg = await sharp({ create: { width: 32, height: 16, channels: 3, background: { r: 20, g: 80, b: 90 } } }).jpeg().toBuffer();
  png = await sharp({ create: { width: 40, height: 16, channels: 3, background: { r: 20, g: 30, b: 40 } } }).png().toBuffer();
  app = await createApp();
  await app.init();
  await app.getHttpAdapter().getInstance().ready();
});

after(async () => {
  await app.close();
});

function prisma(): PrismaService {
  return app.get(PrismaService);
}

async function register(fields: Record<string, unknown> = {}): Promise<string> {
  registerCount += 1;
  const response = await app.inject({
    method: "POST",
    url: "/v1/devices",
    headers: { "x-forwarded-for": `10.1.0.${registerCount}` },
    payload: { install_id: randomUUID(), ...fields },
  });
  assert.equal(response.statusCode, 200, response.body);
  return response.json().device_token as string;
}

function auth(token: string): { authorization: string } {
  return { authorization: `Bearer ${token}` };
}

function multipart(
  fields: Record<string, string>,
  files: Record<string, { filename: string; data: Buffer; type: string }>,
): { payload: Buffer; headers: Record<string, string> } {
  const boundary = "----carvista-test";
  const chunks: Buffer[] = [];
  const push = (value: string) => chunks.push(Buffer.from(value));
  for (const [name, value] of Object.entries(fields)) {
    push(`--${boundary}\r\nContent-Disposition: form-data; name="${name}"\r\n\r\n${value}\r\n`);
  }
  for (const [name, file] of Object.entries(files)) {
    push(`--${boundary}\r\nContent-Disposition: form-data; name="${name}"; filename="${file.filename}"\r\nContent-Type: ${file.type}\r\n\r\n`);
    chunks.push(file.data);
    push("\r\n");
  }
  push(`--${boundary}--\r\n`);
  return {
    payload: Buffer.concat(chunks),
    headers: { "content-type": `multipart/form-data; boundary=${boundary}` },
  };
}

test("device registration hides the internal name and rotates the token", async () => {
  const installId = randomUUID().toUpperCase();
  const first = await app.inject({
    method: "POST",
    url: "/v1/devices",
    headers: { "x-forwarded-for": "10.2.0.1" },
    payload: { install_id: installId, app_version: "0.5.0", ios_version: "27.2", device_model: "iPhone", device_machine: "iPhone17,2" },
  });
  assert.equal(first.statusCode, 200);
  assert.equal(typeof first.json().device_token, "string");
  assert.equal(first.body.includes("internal_name"), false);
  assert.equal(first.body.includes("cv-"), false);
  const second = await app.inject({
    method: "POST",
    url: "/v1/devices",
    headers: { "x-forwarded-for": "10.2.0.1" },
    payload: { install_id: installId, device_machine: "iPhone17,2" },
  });
  assert.notEqual(second.json().device_token, first.json().device_token);
  const denied = await app.inject({
    method: "POST",
    url: "/v1/events",
    headers: auth(first.json().device_token),
    payload: { events: [] },
  });
  assert.equal(denied.statusCode, 401);
  const stored = await prisma().device.findFirst({ where: { deviceMachine: "iPhone17,2" } });
  assert.equal(stored?.installId, installId.toLowerCase());
  assert.match(stored?.internalName ?? "", /^cv-[abcdefghijkmnpqrstuvwxyz23456789]{8}$/);
  const invalid = await app.inject({
    method: "POST",
    url: "/v1/devices",
    headers: { "x-forwarded-for": "10.2.0.2" },
    payload: { install_id: "nope" },
  });
  assert.equal(invalid.statusCode, 400);
  assert.equal(invalid.json().detail, "install_id 无效");
});

test("gallery categories and groups keep integer flags", async () => {
  await prisma().galleryCategory.createMany({
    data: [
      { id: "buick_gallery", title: "别克车机壁纸", kind: "buick", sortOrder: 1, hidden: 0, published: 1 },
      { id: "bing", title: "必应壁纸", kind: "bing", sortOrder: 2, hidden: 0, published: 1 },
      { id: "series-parent", title: "系列壁纸", kind: "series", sortOrder: 3, hidden: 0, published: 1 },
      { id: "series-child", title: "海岸", kind: "catalog", sortOrder: 1, hidden: 1, published: 1, parentId: "series-parent" },
      { id: "parked", title: "暂存分类", kind: "catalog", sortOrder: 4, hidden: 0, published: 0 },
    ],
  });
  const categories = await app.inject({ method: "GET", url: "/v1/gallery/categories" });
  assert.equal(categories.statusCode, 200);
  assert.equal(categories.headers["cache-control"], "no-store");
  const items = categories.json().items as { id: string; hidden: number; published: number }[];
  assert.deepEqual(items.map((item) => item.id), ["buick_gallery", "bing", "series-parent"]);
  assert.equal(items[0].hidden, 0);
  assert.equal(items[0].published, 1);
  assert.equal(typeof items[0].hidden, "number");

  const preview = path.join(dataDir, "loose-preview.jpg");
  await sharp(jpeg).toFile(preview);
  await prisma().asset.create({
    data: {
      id: "loose-asset",
      collection: "series-parent",
      title: "未归类",
      sortOrder: 1,
      published: 1,
      previewPath: preview,
      originalPath: preview,
      width: 32,
      height: 16,
      createdAt: "2026-11-20T00:00:00Z",
      updatedAt: "2026-11-20T00:00:00Z",
    },
  });
  const groups = await app.inject({ method: "GET", url: "/v1/gallery/categories/series-parent/groups" });
  assert.equal(groups.statusCode, 200);
  assert.deepEqual(groups.json().items.map((item: { title: string }) => item.title), ["海岸", "未分组"]);
  assert.equal(groups.json().items[0].hidden, 1);
  assert.equal(groups.json().items[1].preview_url, "https://carplayv2.dokor.cn/v1/media/loose-asset/preview");
  const missing = await app.inject({ method: "GET", url: "/v1/gallery/categories/series-child/groups" });
  assert.equal(missing.statusCode, 404);
  assert.equal(missing.json().detail, "Not Found");
  const parked = await app.inject({ method: "GET", url: "/v1/catalog/parked" });
  assert.equal(parked.statusCode, 404);
  const bing = await app.inject({ method: "GET", url: "/v1/catalog/bing" });
  assert.equal(bing.statusCode, 404);
});

test("catalog etag, aliases, and media bytes stay compatible", async () => {
  const preview = path.join(dataDir, "coast-preview.jpg");
  const original = path.join(dataDir, "coast-original.png");
  await sharp(jpeg).toFile(preview);
  await sharp(png).toFile(original);
  await prisma().galleryCategory.create({
    data: { id: "custom-coast", title: "风景", kind: "catalog", sortOrder: 5, hidden: 0, published: 1 },
  });
  await prisma().asset.createMany({
    data: [
      {
        id: "coast",
        collection: "custom-coast",
        title: "海岸",
        sortOrder: 1,
        published: 1,
        previewPath: preview,
        originalPath: original,
        width: null,
        height: 16,
        createdAt: "2026-11-19T00:00:00Z",
        updatedAt: "2026-11-19T01:00:00Z",
      },
      {
        id: "hidden-coast",
        collection: "custom-coast",
        title: "隐藏",
        sortOrder: 2,
        published: 0,
        previewPath: preview,
        originalPath: original,
        createdAt: "2026-11-19T02:00:00Z",
        updatedAt: "2026-11-19T03:00:00Z",
      },
    ],
  });
  const catalog = await app.inject({ method: "GET", url: "/v1/catalog/custom-coast" });
  assert.equal(catalog.statusCode, 200);
  const body = JSON.parse(catalog.body) as { revision: string; items: { title: string; width: number; preview_url: string }[] };
  assert.equal(body.revision, "2026-11-19T01:00:00Z");
  assert.equal(body.items.length, 1);
  assert.equal(body.items[0].title, "海岸");
  assert.equal(body.items[0].width, 0);
  assert.equal(catalog.body.includes("\\u"), false);
  const etag = `"${createHash("sha256").update(catalog.body).digest("hex")}"`;
  assert.equal(catalog.headers.etag, etag);
  const cached = await app.inject({ method: "GET", url: "/v1/catalog/custom-coast", headers: { "if-none-match": etag } });
  assert.equal(cached.statusCode, 304);
  assert.equal(cached.body, "");
  assert.equal(cached.headers.etag, etag);
  const empty = await app.inject({ method: "GET", url: "/v1/catalog/buick" });
  assert.equal(empty.statusCode, 200);
  assert.deepEqual(empty.json(), { revision: "", items: [] });
  const builtin = await app.inject({ method: "GET", url: "/v1/catalog/builtin" });
  assert.equal(builtin.statusCode, 200);
  assert.deepEqual(builtin.json(), { revision: "", items: [] });
  const named = await app.inject({
    method: "GET",
    url: "/v1/catalog/custom-coast",
    headers: { host: "carplayv2.dokor.cn", "x-forwarded-proto": "https" },
  });
  assert.equal(named.json().items[0].preview_url.startsWith("https://carplayv2.dokor.cn/v1/media/"), true);
  const media = await app.inject({ method: "GET", url: "/v1/media/coast/preview" });
  assert.equal(media.statusCode, 200);
  assert.equal(String(media.headers["content-type"]).startsWith("image/jpeg"), true);
  const originalMedia = await app.inject({ method: "GET", url: "/v1/media/coast/original" });
  assert.equal(String(originalMedia.headers["content-type"]).startsWith("image/png"), true);
  const unpublished = await app.inject({ method: "GET", url: "/v1/media/hidden-coast/preview" });
  assert.equal(unpublished.statusCode, 404);
});

test("events, works, and reports keep the old acceptance rules", async () => {
  const token = await register({ device_machine: "iPhone16,1" });
  const eventId = randomUUID().toUpperCase();
  const accepted = await app.inject({
    method: "POST",
    url: "/v1/events",
    headers: auth(token),
    payload: {
      events: [
        { id: eventId, type: "apply_result", at: "2026-11-19T04:00:00Z", ok: false, app_version: "0.5.0", payload: { message: "缓存已发生变化" } },
        { id: "bad", type: "apply_result", at: "2026-11-19T04:00:00Z", ok: true },
        "skip",
      ],
    },
  });
  assert.deepEqual(accepted.json(), { accepted: [eventId.toLowerCase()], rejected: ["bad"] });
  const again = await app.inject({
    method: "POST",
    url: "/v1/events",
    headers: auth(token),
    payload: { events: [{ id: eventId, type: "apply_result", at: "2026-11-19T04:00:00Z", ok: false }] },
  });
  assert.deepEqual(again.json().accepted, [eventId.toLowerCase()]);
  const row = await prisma().event.findUnique({ where: { id: eventId.toLowerCase() } });
  assert.equal(row?.ok, 0);
  assert.equal(row?.payload, '{"message": "缓存已发生变化"}');

  const workId = randomUUID();
  const uploaded = await app.inject({
    method: "POST",
    url: "/v1/works",
    headers: { ...auth(token), ...multipart({ id: workId, source: "photo", width: "40", height: "20", mode: "深色", created_at: "2026-11-19T04:00:00Z" }, {
      preview: { filename: "preview.jpg", data: jpeg, type: "image/jpeg" },
      original: { filename: "original.png", data: png, type: "image/png" },
    }).headers },
    payload: multipart({ id: workId, source: "photo", width: "40", height: "20", mode: "深色", created_at: "2026-11-19T04:00:00Z" }, {
      preview: { filename: "preview.jpg", data: jpeg, type: "image/jpeg" },
      original: { filename: "original.png", data: png, type: "image/png" },
    }).payload,
  });
  assert.equal(uploaded.statusCode, 200, uploaded.body);
  assert.deepEqual(uploaded.json(), { ok: true });
  const duplicate = await app.inject({
    method: "POST",
    url: "/v1/works",
    headers: { ...auth(token), ...multipart({ id: workId, width: "1", height: "1", created_at: "2026-11-19T04:00:00Z" }, { preview: { filename: "preview.jpg", data: jpeg, type: "image/jpeg" } }).headers },
    payload: multipart({ id: workId, width: "1", height: "1", created_at: "2026-11-19T04:00:00Z" }, { preview: { filename: "preview.jpg", data: jpeg, type: "image/jpeg" } }).payload,
  });
  assert.equal(duplicate.json().duplicate, true);
  const work = await prisma().work.findUnique({ where: { id: workId } });
  assert.equal(work?.originalPath?.endsWith(".png"), true);
  assert.equal(readFileSync(work?.previewPath ?? "").equals(jpeg), true);

  const reportBody = {
    message: "无法写入缓存",
    system: "27.2",
    appVersion: "0.6.0",
    log: "scan",
    network: { summary: "Wi-Fi 可用" },
  };
  const reported = await app.inject({ method: "POST", url: "/v1/reports", headers: auth(token), payload: reportBody });
  assert.equal(reported.statusCode, 200, reported.body);
  assert.equal(reported.body.includes("internal_name"), false);
  const report = await prisma().report.findUnique({ where: { id: reported.json().id } });
  assert.equal(report?.summary, "Wi-Fi 可用 · 无法写入缓存");
  assert.equal(report?.iosVersion, "27.2");
  assert.equal(readFileSync(report?.path ?? "", "utf8"), pythonDumps(reportBody, 2));
  const empty = await app.inject({ method: "POST", url: "/v1/reports", headers: { ...auth(token), "content-type": "application/json" }, payload: "" });
  assert.equal(empty.statusCode, 400);
  assert.equal(empty.json().detail, "诊断报告过大或为空");
  const bad = await app.inject({ method: "POST", url: "/v1/reports", headers: auth(token), payload: ["nope"] });
  assert.equal(bad.statusCode, 400);
  assert.equal(bad.json().detail, "诊断报告无效");
});

test("shares keep likes, ownership, and case-sensitive ids", async () => {
  const first = await register();
  const second = await register();
  const shareId = randomUUID().toUpperCase();
  const created = await app.inject({
    method: "POST",
    url: "/v1/shares",
    headers: {
      ...auth(first),
      ...multipart({ id: shareId, title: "海岸共享", description: "夜景公路", author: "作者甲", width: "40", height: "16" }, {
        preview: { filename: "preview.jpg", data: jpeg, type: "image/jpeg" },
        original: { filename: "original.png", data: png, type: "image/png" },
      }).headers,
    },
    payload: multipart({ id: shareId, title: "海岸共享", description: "夜景公路", author: "作者甲", width: "40", height: "16" }, {
      preview: { filename: "preview.jpg", data: jpeg, type: "image/jpeg" },
      original: { filename: "original.png", data: png, type: "image/png" },
    }).payload,
  });
  assert.equal(created.statusCode, 200, created.body);
  assert.equal(created.body.includes("cv-"), false);
  const listed = await app.inject({ method: "GET", url: "/v1/shares", headers: auth(first) });
  const item = listed.json().items[0];
  assert.equal(item.title, "海岸共享");
  assert.equal(item.description, "夜景公路");
  assert.equal(item.author, "作者甲");
  assert.equal(item.likes, 0);
  assert.equal(item.liked, false);
  assert.equal(listed.body.includes("cv-"), false);
  const metadataUrl = `/v1/shares/${shareId}/metadata`;
  assert.equal((await app.inject({ method: "GET", url: metadataUrl, headers: auth(first) })).statusCode, 404);
  const canonical = `/v1/shares/${shareId.toLowerCase()}/metadata`;
  assert.deepEqual((await app.inject({ method: "GET", url: canonical, headers: auth(first) })).json(), {
    title: "海岸共享",
    description: "夜景公路",
    author: "作者甲",
  });
  assert.equal((await app.inject({ method: "GET", url: canonical, headers: auth(second) })).statusCode, 403);
  const blank = await app.inject({
    method: "PATCH",
    url: canonical,
    headers: { ...auth(first), "content-type": "application/x-www-form-urlencoded" },
    payload: "title=%20%20",
  });
  assert.equal(blank.statusCode, 400);
  assert.equal(blank.json().detail, "请输入壁纸名称");
  const updated = await app.inject({
    method: "PATCH",
    url: canonical,
    headers: { ...auth(first), "content-type": "application/x-www-form-urlencoded" },
    payload: new URLSearchParams({ title: "修改后的名称", description: "修改后的介绍", author: "作者乙" }).toString(),
  });
  assert.equal(updated.statusCode, 200);
  const liked = await app.inject({ method: "POST", url: `/v1/shares/${shareId.toLowerCase()}/like`, headers: auth(second) });
  assert.deepEqual(liked.json(), { likes: 1, liked: true });
  const removed = await app.inject({ method: "POST", url: `/v1/shares/${shareId.toLowerCase()}/like`, headers: auth(second) });
  assert.equal(removed.json().likes, 0);
  assert.equal(removed.json().liked, false);
  const image = await app.inject({ method: "GET", url: `/v1/shares/${shareId.toLowerCase()}/original` });
  assert.equal(image.statusCode, 200);
  assert.equal(String(image.headers["content-type"]).startsWith("image/png"), true);
  await prisma().share.update({ where: { id: shareId.toLowerCase() }, data: { published: 0 } });
  assert.equal((await app.inject({ method: "GET", url: "/v1/shares" })).json().items.length, 0);
  assert.equal((await app.inject({ method: "GET", url: `/v1/shares/${shareId.toLowerCase()}/original` })).statusCode, 404);
  assert.equal((await app.inject({ method: "POST", url: `/v1/shares/${shareId.toLowerCase()}/like`, headers: auth(second) })).statusCode, 404);
});


test("featured shares support three rankings and authenticated, idempotent comments", async () => {
  const token = await register();
  const device = await prisma().device.findFirstOrThrow({ where: { tokenHash: createHash("sha256").update(token).digest("hex") } });
  const ids = [randomUUID(), randomUUID(), randomUUID()];
  for (let i = 0; i < ids.length; i++) {
    await prisma().share.create({ data: { id: ids[i], deviceId: device.id, title: `排序${i}`,
      previewPath: "unused.jpg", originalPath: "unused.png", width: 20, height: 10000,
      createdAt: `2099-01-0${i + 1}T00:00:00Z`, likesOffset: i === 0 ? 20 : 0 } });
  }
  const url = `/v1/shares/${ids[1]}/comments`;
  const payload = { id: randomUUID(), body: "  这张适合夜间使用  " };
  assert.equal((await app.inject({ method: "POST", url, payload })).statusCode, 401);
  for (const body of ["", "   ", "字".repeat(501), 42]) {
    assert.equal((await app.inject({ method: "POST", url, headers: auth(token), payload: { id: randomUUID(), body } })).statusCode, 400);
  }
  for (let repeat = 0; repeat < 2; repeat++) {
    const response = await app.inject({ method: "POST", url, headers: auth(token), payload });
    assert.equal(response.statusCode, 200, response.body);
  }
  const comments = await app.inject({ method: "GET", url });
  assert.equal(comments.statusCode, 200, comments.body);
  assert.equal(comments.json().items.length, 1);
  assert.equal(comments.json().items[0].body, payload.body.trim());
  const likeUrl = `${url}/${payload.id}/like`;
  assert.equal((await app.inject({ method: "POST", url: likeUrl, payload: { liked: true } })).statusCode, 401);
  for (let i = 0; i < 2; i++) {
    const liked = await app.inject({ method: "POST", url: likeUrl, headers: auth(token), payload: { liked: true } });
    assert.deepEqual(liked.json(), { likes: 1, liked: true });
  }
  const likedList = await app.inject({ method: "GET", url, headers: auth(token) });
  assert.equal(likedList.json().items[0].liked, true);
  assert.equal(likedList.json().items[0].likes, 1);
  assert.deepEqual((await app.inject({ method: "POST", url: likeUrl, headers: auth(token), payload: { liked: false } })).json(), { likes: 0, liked: false });
  assert.equal((await app.inject({ method: "POST", url: `/v1/shares/${ids[0]}/comments/${payload.id}/like`, headers: auth(token), payload: { liked: true } })).statusCode, 404);
  assert.match(comments.json().items[0].author, /^车友 [a-f0-9]{8}$/);
  assert.equal(comments.body.includes(device.id), false);
  assert.equal(comments.body.includes(device.internalName), false);
  assert.equal((await app.inject({ method: "POST", url, headers: auth(token), payload: { ...payload, body: "changed" } })).statusCode, 409);
  for (const [sort, first] of [["likes", ids[0]], ["latest", ids[2]], ["comments", ids[1]]]) {
    const feed = await app.inject({ method: "GET", url: `/v1/shares?sort=${sort}` });
    assert.equal(feed.statusCode, 200, feed.body);
    assert.equal(feed.json().items[0].id, first);
    assert.equal(feed.json().items.find((item: {id: string}) => item.id === ids[1]).comments, 1);
  }
  assert.equal((await app.inject({ method: "GET", url: "/v1/shares?sort=invalid" })).statusCode, 400);
  assert.equal((await app.inject({ method: "GET", url: `${url}?offset=-1` })).statusCode, 400);
  for (let i = 0; i < 51; i++) {
    await prisma().$executeRaw`INSERT INTO v2_share_comments(id, share_id, device_id, body, created_at)
      VALUES(${randomUUID()}, ${ids[1]}, ${device.id}, ${`评论${i}`}, ${`2099-01-01T00:00:00Z`})`;
  }
  const page1 = (await app.inject({ method: "GET", url })).json();
  const page2 = (await app.inject({ method: "GET", url: `${url}?offset=50` })).json();
  assert.equal(page1.items.length, 50);
  assert.equal(page1.has_more, true);
  assert.equal(page2.items.length, 2);
  assert.equal(page2.has_more, false);
  assert.equal(new Set([...page1.items, ...page2.items].map(item => item.id)).size, 52);
  await prisma().share.update({ where: { id: ids[1] }, data: { published: 0 } });
  assert.equal((await app.inject({ method: "GET", url })).statusCode, 404);
  assert.equal((await app.inject({ method: "POST", url, headers: auth(token), payload: {id: randomUUID(), body: "new"} })).statusCode, 404);
  await prisma().share.deleteMany({ where: { id: { in: ids } } });
});


test("public compatibility includes only successful writes and preserves the operation OS version", async () => {
  const deviceId = randomUUID();
  await prisma().device.create({ data: { id: deviceId, installId: randomUUID(), tokenHash: "private-token",
    internalName: "private-compatibility-user", deviceMachine: "iPhone17,2", deviceModel: "iPhone",
    iosVersion: "99.0", firstSeen: "2026-01-01T00:00:00Z", lastSeen: "2026-01-01T00:00:00Z" } });
  await prisma().$executeRaw`INSERT INTO v2_system_versions(build, version, stage, sequence) VALUES('COMPATBETA1', '27.3', 'beta', 1)`;
  for (const [type, ok, version, payload] of [
    ["apply_result", 1, "26.2", '{}'],
    ["apply_result", 1, "26.2", '{}'],
    ["apply_result", 0, "26.3", '{}'],
    ["apply_result", null, "26.4", '{}'],
    ["scan_result", 1, "26.5", '{}'],
    ["restore_result", 1, "26.6", '{}'],
    ["save_wallpaper", 1, "26.7", '{}'],
    ["apply_result", 1, "27.3", '{}'],
    ["apply_result", 1, "27.3", '{"ios_build":"COMPATBETA1","device_machine":"iPhone18,2"}'],
    ["apply_result", 1, "27.3", '{"ios_build":"24C5049f","device_machine":"iPhone18,2"}'],
    ["apply_result", 1, "", '{}'],
  ] as const) {
    await prisma().event.create({ data: { id: randomUUID(), deviceId, type, ok,
      iosVersion: version, payload, at: "2026-01-01T00:00:00Z" } });
  }
  const response = await app.inject({ method: "GET", url: "/v1/compatibility" });
  assert.equal(response.statusCode, 200, response.body);
  assert.equal(response.headers["cache-control"], "no-store");
  const versions: string[] = response.json().versions;
  assert.equal(versions.filter(version => version === "iOS 27.3 Beta 1").length, 1);
  assert.equal(versions.includes("iOS 27.3 Beta 2"), true);
  assert.equal(versions.includes("iOS 27.3（版本未知）"), false);
  assert.equal(versions.includes("iOS 26.2（版本未知）"), true);
  assert.equal(versions.some(version => version.includes("26.3")), false);
  const seeded = await prisma().$queryRaw<Array<{ version: string; stage: string }>>`SELECT version, stage FROM v2_system_versions WHERE build = '23G90'`;
  assert.equal(seeded[0].version, "26.6.2");
  assert.equal(seeded[0].stage, "release");
  const items = response.json().items;
  assert.equal(items.filter((item: {system: string; machine: string}) => item.machine === "iPhone17,2" && item.system === "iOS 26.2").length, 1);
  assert.equal(items.find((item: {system: string}) => item.system === "iOS 26.2").name, "iPhone 16 Pro Max");
  assert.equal(items.some((item: {system: string; machine: string}) => item.system === "iOS 27.3 Beta 1" && item.machine === "iPhone18,2"), true);
  for (const version of ["99.0", "26.3", "26.4", "26.5", "26.6", "26.7"]) {
    assert.equal(items.some((item: {system: string}) => item.system === `iOS ${version}`), false);
  }
  for (const secret of [deviceId, "private-token", "private-compatibility-user", "COMPATBETA1"])
    assert.equal(response.body.includes(secret), false);
});
