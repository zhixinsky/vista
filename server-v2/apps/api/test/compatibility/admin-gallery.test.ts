import { randomUUID } from "node:crypto";
import assert from "node:assert/strict";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import test, { after, before } from "node:test";
import { DatabaseSync } from "node:sqlite";
import type { NestFastifyApplication } from "@nestjs/platform-fastify";
import sharp from "sharp";
import { createApp } from "../../src/app.factory";

const dataDir = mkdtempSync(path.join(tmpdir(), "carvista-admin-"));
const databasePath = path.join(dataDir, "carvista.sqlite");
process.env.CARVISTA_ADMIN_USER = "admin";
process.env.CARVISTA_ADMIN_PASSWORD = "secret";
process.env.CARVISTA_SESSION_SECRET = "test-secret";
process.env.CARVISTA_DATA = dataDir;
process.env.DATABASE_URL = `file:${databasePath.replaceAll("\\", "/")}`;
process.env.NODE_ENV = "test";
delete process.env.CARVISTA_PUBLIC_URL;

const db = new DatabaseSync(databasePath);
db.exec(`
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
    payload TEXT NOT NULL, app_version TEXT, ios_version TEXT
  );
  CREATE TABLE works (
    id TEXT PRIMARY KEY, device_id TEXT NOT NULL, created_at TEXT NOT NULL, source TEXT,
    source_asset_id TEXT, width INTEGER, height INTEGER, mode TEXT, preview_path TEXT, original_path TEXT
  );
  CREATE TABLE reports (
    id TEXT PRIMARY KEY, device_id TEXT NOT NULL, created_at TEXT NOT NULL, app_version TEXT,
    ios_version TEXT, summary TEXT, path TEXT NOT NULL, bytes INTEGER
  );
  CREATE TABLE shares (
    id TEXT PRIMARY KEY, device_id TEXT NOT NULL, title TEXT NOT NULL, description TEXT NOT NULL DEFAULT '',
    width INTEGER, height INTEGER, preview_path TEXT NOT NULL, original_path TEXT NOT NULL, created_at TEXT NOT NULL,
    author TEXT NOT NULL DEFAULT '', likes_offset INTEGER NOT NULL DEFAULT 0, published INTEGER NOT NULL DEFAULT 1
  );
  CREATE TABLE share_likes (
    share_id TEXT NOT NULL, device_id TEXT NOT NULL, created_at TEXT NOT NULL, PRIMARY KEY (share_id, device_id)
  );
  CREATE TABLE seeded_files (key TEXT PRIMARY KEY);
  INSERT INTO gallery_categories (id, title, kind, sort_order) VALUES ('existing-series', '系列壁纸', 'series', 10);
  INSERT INTO gallery_categories (id, title, kind, sort_order, parent_id)
  VALUES ('existing-folder', '原有文件夹', 'catalog', 1, 'existing-series');
  INSERT INTO assets (id, collection, title, sort_order, published, created_at, updated_at)
  VALUES ('legacy-series-asset', 'existing-series', '旧壁纸', 0, 1, '2026-01-01', '2026-01-01');
`);
db.close();

let app: NestFastifyApplication;
let wide: Buffer = Buffer.alloc(0);
let session: { cookie: string; csrf: string };

before(async () => {
  wide = await sharp({ create: { width: 1200, height: 10, channels: 3, background: { r: 12, g: 34, b: 56 } } }).jpeg().toBuffer();
  app = await createApp();
  await app.init();
  await app.getHttpAdapter().getInstance().ready();
  const loggedIn = await app.inject({ method: "POST", url: "/api/admin/login", payload: { username: "admin", password: "secret" } });
  assert.equal(loggedIn.statusCode, 200, loggedIn.body);
  const setCookie = loggedIn.headers["set-cookie"];
  const header = Array.isArray(setCookie) ? setCookie[0] : String(setCookie);
  session = { cookie: header.split(";")[0], csrf: loggedIn.json().csrf };
});

after(async () => {
  await app.close();
});

function admin(extra: Record<string, string> = {}): Record<string, string> {
  return { cookie: session.cookie, "x-carvista-csrf": session.csrf, ...extra };
}

function multipart(parts: { name: string; value?: string; filename?: string; data?: Buffer; type?: string }[]): { payload: Buffer; headers: Record<string, string> } {
  const boundary = "----carvista-admin";
  const chunks: Buffer[] = [];
  const push = (value: string) => chunks.push(Buffer.from(value));
  for (const part of parts) {
    if (part.data) {
      push(`--${boundary}\r\nContent-Disposition: form-data; name="${part.name}"; filename="${part.filename ?? "file.bin"}"\r\nContent-Type: ${part.type ?? "application/octet-stream"}\r\n\r\n`);
      chunks.push(part.data);
      push("\r\n");
    } else {
      push(`--${boundary}\r\nContent-Disposition: form-data; name="${part.name}"\r\n\r\n${part.value ?? ""}\r\n`);
    }
  }
  push(`--${boundary}--\r\n`);
  return { payload: Buffer.concat(chunks), headers: { "content-type": `multipart/form-data; boundary=${boundary}` } };
}

test("gallery writes require a session and csrf", async () => {
  const anonymous = await app.inject({ method: "GET", url: "/api/admin/assets?collection=builtin" });
  assert.equal(anonymous.statusCode, 401);
  const missing = await app.inject({ method: "GET", url: "/api/admin/assets?collection=missing" , headers: { cookie: session.cookie } });
  assert.equal(missing.statusCode, 404);
  const denied = await app.inject({
    method: "POST",
    url: "/api/admin/categories",
    headers: { cookie: session.cookie },
    payload: { title: "没有令牌" },
  });
  assert.equal(denied.statusCode, 403);
});

test("upload stays unpublished until the admin publishes it", async () => {
  const created = await app.inject({
    method: "POST",
    url: "/api/admin/categories",
    headers: admin(),
    payload: { title: "风景壁纸", hidden: "0", published: "1" },
  });
  assert.equal(created.statusCode, 200, created.body);
  const collection = created.json().id as string;
  const file = multipart([
    { name: "collection", value: collection },
    { name: "title", value: "海岸" },
    { name: "file", filename: "coast.jpg", data: wide, type: "image/jpeg" },
  ]);
  const uploaded = await app.inject({ method: "POST", url: "/api/admin/assets", headers: admin(file.headers), payload: file.payload });
  assert.equal(uploaded.statusCode, 200, uploaded.body);
  const assetId = uploaded.json().id as string;
  const hidden = await app.inject({ method: "GET", url: `/v1/catalog/${collection}` });
  assert.deepEqual(hidden.json().items, []);
  const published = await app.inject({
    method: "PATCH",
    url: `/api/admin/assets/${assetId}`,
    headers: admin(),
    payload: { title: "海岸", published: true },
  });
  assert.equal(published.statusCode, 200);
  const visible = await app.inject({ method: "GET", url: `/v1/catalog/${collection}` });
  assert.equal(visible.json().items[0].title, "海岸");
  assert.equal(visible.json().items[0].width, 1200);
  const preview = await app.inject({ method: "GET", url: `/api/admin/assets/${assetId}/preview`, headers: { cookie: session.cookie } });
  assert.equal(String(preview.headers["content-type"]).startsWith("image/jpeg"), true);
  const meta = await sharp(preview.rawPayload).metadata();
  assert.equal(meta.width, 960);
  assert.equal(meta.height, 8);
  const listed = await app.inject({ method: "GET", url: `/api/admin/assets?collection=${collection}`, headers: { cookie: session.cookie } });
  assert.equal(listed.json().items[0].published, 1);
  assert.equal(listed.json().can_folders, true);
});

test("batch upload skips duplicate bytes and can create a series", async () => {
  const created = await app.inject({
    method: "POST",
    url: "/api/admin/categories",
    headers: admin(),
    payload: { title: "系列父级" },
  });
  const collection = created.json().id as string;
  const batch = multipart([
    { name: "collection", value: collection },
    { name: "mode", value: "folders" },
    { name: "paths", value: "海岸/shore.jpg" },
    { name: "files", filename: "shore.jpg", data: wide, type: "image/jpeg" },
    { name: "paths", value: "海岸/shore-copy.jpg" },
    { name: "files", filename: "shore-copy.jpg", data: wide, type: "image/jpeg" },
    { name: "paths", value: "__MACOSX/海岸/junk.jpg" },
    { name: "files", filename: "junk.jpg", data: wide, type: "image/jpeg" },
    { name: "paths", value: "notes.txt" },
    { name: "files", filename: "notes.txt", data: Buffer.from("hello"), type: "text/plain" },
  ]);
  const result = await app.inject({ method: "POST", url: "/api/admin/assets/batch", headers: admin(batch.headers), payload: batch.payload });
  assert.equal(result.statusCode, 200, result.body);
  assert.deepEqual(result.json(), { added: 1, skipped: 1, failed: 2 });
  const groups = await app.inject({ method: "GET", url: `/api/admin/assets?collection=${collection}`, headers: { cookie: session.cookie } });
  assert.equal(groups.json().collection.kind, "series");
  assert.equal(groups.json().groups[0].title, "海岸");
  assert.equal(groups.json().groups[0].count, 1);
  const seriesId = groups.json().groups[0].id as string;
  const catalog = await app.inject({ method: "GET", url: `/v1/catalog/${seriesId}` });
  assert.equal(catalog.json().items[0].title, "shore");
  const removed = await app.inject({ method: "DELETE", url: `/api/admin/categories/${seriesId}`, headers: admin() });
  assert.equal(removed.statusCode, 200);
  assert.equal((await app.inject({ method: "GET", url: `/v1/catalog/${seriesId}` })).statusCode, 404);
  const parent = await app.inject({ method: "DELETE", url: `/api/admin/categories/${collection}`, headers: admin() });
  assert.equal(parent.statusCode, 404);
  const flags = await app.inject({
    method: "PATCH",
    url: `/api/admin/categories/${collection}`,
    headers: admin(),
    payload: { title: "系列父级", sort_order: 1, hidden: "2", published: "1" },
  });
  assert.equal(flags.statusCode, 400);
  assert.equal(flags.json().detail, "请选择显示和上下架状态");
});

test("move, replace, and delete keep the current asset behavior", async () => {
  const created = await app.inject({
    method: "POST",
    url: "/api/admin/categories",
    headers: admin(),
    payload: { title: "排序" },
  });
  const collection = created.json().id as string;
  const firstFile = multipart([
    { name: "collection", value: collection },
    { name: "title", value: "第一张" },
    { name: "published", value: "on" },
    { name: "file", filename: "one.jpg", data: wide, type: "image/jpeg" },
  ]);
  const secondBytes = await sharp({ create: { width: 20, height: 10, channels: 3, background: { r: 1, g: 2, b: 3 } } }).png().toBuffer();
  const secondFile = multipart([
    { name: "collection", value: collection },
    { name: "title", value: "第二张" },
    { name: "published", value: "on" },
    { name: "file", filename: "two.png", data: secondBytes, type: "image/png" },
  ]);
  const first = await app.inject({ method: "POST", url: "/api/admin/assets", headers: admin(firstFile.headers), payload: firstFile.payload });
  const second = await app.inject({ method: "POST", url: "/api/admin/assets", headers: admin(secondFile.headers), payload: secondFile.payload });
  const moved = await app.inject({
    method: "POST",
    url: `/api/admin/assets/${second.json().id}/move`,
    headers: admin(),
    payload: { direction: "up" },
  });
  assert.equal(moved.statusCode, 200);
  const listed = await app.inject({ method: "GET", url: `/api/admin/assets?collection=${collection}`, headers: { cookie: session.cookie } });
  assert.deepEqual(listed.json().items.map((item: { title: string }) => item.title), ["第二张", "第一张"]);
  const replacement = await sharp({ create: { width: 30, height: 12, channels: 3, background: { r: 9, g: 9, b: 9 } } }).jpeg().toBuffer();
  const replacedFile = multipart([{ name: "file", filename: "next.jpg", data: replacement, type: "image/jpeg" }]);
  const replaced = await app.inject({
    method: "POST",
    url: `/api/admin/assets/${first.json().id}/replace`,
    headers: admin(replacedFile.headers),
    payload: replacedFile.payload,
  });
  assert.equal(replaced.statusCode, 200, replaced.body);
  const original = await app.inject({ method: "GET", url: `/api/admin/assets/${second.json().id}/original`, headers: { cookie: session.cookie } });
  assert.equal(String(original.headers["content-type"]).startsWith("image/png"), true);
  const removed = await app.inject({ method: "DELETE", url: `/api/admin/assets/${second.json().id}`, headers: admin() });
  assert.equal(removed.statusCode, 200);
  assert.equal((await app.inject({ method: "GET", url: `/api/admin/assets/${second.json().id}/original`, headers: { cookie: session.cookie } })).statusCode, 404);
  const tooMany = multipart([
    { name: "collection", value: collection },
    ...Array.from({ length: 41 }, () => ({ name: "files", filename: "a.jpg", data: wide, type: "image/jpeg" })),
  ]);
  const limited = await app.inject({ method: "POST", url: "/api/admin/assets/batch", headers: admin(tooMany.headers), payload: tooMany.payload });
  assert.equal(limited.statusCode, 400);
  assert.equal(limited.json().detail, "一次最多上传 40 张");
});


test("reordering categories and assets persists and rejects stale or foreign entries", async () => {
  const { PrismaService } = await import("../../src/prisma/prisma.module");
  const prisma = app.get(PrismaService);
  const parent = `order-${Date.now()}`;
  await prisma.galleryCategory.create({ data: { id: parent, title: "排序系列", kind: "series", sortOrder: 1 } });
  for (const id of ["a", "b", "c"]) await prisma.galleryCategory.create({ data: { id: `${parent}-${id}`, title: id, kind: "catalog", parentId: parent, sortOrder: 0 } });
  const ids = ["c", "a", "b"].map(id => `${parent}-${id}`);
  const payload = { parent_id: parent, ids };
  const response = await app.inject({ method: "POST", url: "/api/admin/categories/reorder", headers: admin(), payload });
  assert.equal(response.statusCode, 200, response.body);
  const groups = await app.inject({ method: "GET", url: `/api/admin/assets?collection=${parent}`, headers: { cookie: session.cookie } });
  assert.deepEqual(groups.json().groups.map((row: { id: string }) => row.id), ids);
  assert.equal((await app.inject({ method: "POST", url: "/api/admin/categories/reorder", headers: admin(), payload: { parent_id: parent, ids: ids.slice(1) } })).statusCode, 409);
  assert.equal((await app.inject({ method: "POST", url: "/api/admin/categories/reorder", headers: { cookie: session.cookie }, payload })).statusCode, 403);
  for (const id of ["x", "y"]) await prisma.asset.create({ data: { id: `${parent}-${id}`, collection: ids[0], title: id, sortOrder: 0, createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z" } });
  const assetIds = [`${parent}-y`, `${parent}-x`];
  const moved = await app.inject({ method: "POST", url: "/api/admin/assets/reorder", headers: admin(), payload: { collection: ids[0], ids: assetIds } });
  assert.equal(moved.statusCode, 200, moved.body);
  const assets = await app.inject({ method: "GET", url: `/api/admin/assets?collection=${ids[0]}`, headers: { cookie: session.cookie } });
  assert.deepEqual(assets.json().items.map((row: { id: string }) => row.id), assetIds);
  assert.equal((await app.inject({ method: "POST", url: "/api/admin/assets/reorder", headers: admin(), payload: { collection: ids[0], ids: [assetIds[0], assetIds[0]] } })).statusCode, 400);
});

test("user series preserve the default collection and enforce upload ownership and quota", async () => {
  const groupsUrl = "/v1/gallery/categories/existing-series/groups";
  const groups = () => app.inject({ method: "GET", url: groupsUrl });
  const legacy = (await groups()).json().items;
  assert.deepEqual(legacy.map((item: { title: string }) => item.title), ["默认系列"]);
  assert.equal(legacy[0].is_default, true);
  const subgroups = await app.inject({ method: "GET", url: "/v1/gallery/categories/" + legacy[0].id + "/groups" });
  assert.deepEqual(subgroups.json().items.map((item: { id: string }) => item.id), ["existing-folder", legacy[0].id]);
  const catalog = await app.inject({ method: "GET", url: "/v1/catalog/" + legacy[0].id });
  assert.equal(catalog.json().items[0].id, "legacy-series-asset");

  async function register() {
    const response = await app.inject({ method: "POST", url: "/v1/devices", payload: { install_id: randomUUID() } });
    assert.equal(response.statusCode, 200, response.body);
    return { authorization: "Bearer " + response.json().device_token };
  }
  const owner = await register();
  const other = await register();
  const emptyPayload = { parent_id: "existing-series", author: "作者", title: "空系列", upload_key: randomUUID() };
  const empty = await app.inject({ method: "POST", url: "/v1/my-series", headers: other, payload: emptyPayload });
  assert.equal(empty.statusCode, 201, empty.body);
  const emptyId = empty.json().id as string;
  const ownEmpty = await app.inject({ method: "GET", url: "/v1/my-series", headers: other });
  assert.equal(ownEmpty.json().items[0].parent_id, "existing-series");
  assert.deepEqual(ownEmpty.json().items[0].items, []);
  assert.equal((await groups()).json().items.some((item: { id: string }) => item.id === emptyId), false);
  function upload(fields: Record<string, string>, headers: Record<string, string>, data = wide) {
    const form = multipart([
      ...Object.entries(fields).map(([name, value]) => ({ name, value })),
      { name: "file", filename: "coast.jpg", data },
    ]);
    return app.inject({ method: "POST", url: "/v1/my-series/upload", headers: { ...form.headers, ...headers }, payload: form.payload });
  }
  const tooLong = await app.inject({ method: "POST", url: "/v1/my-series", headers: owner,
    payload: { parent_id: "existing-series", author: "作者", title: "一二三四五六七" } });
  assert.equal(tooLong.statusCode, 400, tooLong.body);
  const fields = { parent_id: "existing-series", author: "作者", title: "海岸ABCDEF12", upload_key: randomUUID() };
  assert.equal((await upload(fields, owner, Buffer.from("invalid"))).statusCode, 400);
  const created = await upload(fields, owner);
  assert.equal(created.statusCode, 201, created.body);
  const id = created.json().id as string;
  assert.equal((await upload(fields, owner)).json().id, id);
  assert.equal((await upload({ series_id: id }, other)).statusCode, 404);
  const second = await sharp(wide).negate().jpeg().toBuffer();
  assert.equal((await upload({ series_id: id }, owner, second)).statusCode, 201);
  const own = (await app.inject({ method: "GET", url: "/v1/my-series", headers: owner })).json().items;
  assert.equal(own[0].items.length, 2);
  assert.equal(own[0].items[0].width, 1200);
  assert.equal(own[0].items[0].height, 10);
  assert.equal(own[0].owner_published, 0);
  const assetId = own[0].items[0].id as string;
  const previewUrl = "/v1/my-series/" + id + "/assets/" + assetId + "/preview";
  assert.equal((await app.inject({ method: "GET", url: previewUrl, headers: owner })).statusCode, 200);
  assert.equal((await app.inject({ method: "GET", url: previewUrl, headers: other })).statusCode, 404);
  for (const title of ["第二个系列", "第三个系列"]) {
    assert.equal((await upload({ ...fields, title, upload_key: randomUUID() }, owner)).statusCode, 201);
  }
  const fourth = { ...fields, title: "第四个系列", upload_key: randomUUID() };
  assert.equal((await upload(fourth, owner)).statusCode, 409);
  assert.equal((await app.inject({ method: "DELETE", url: "/v1/my-series/" + id, headers: other })).statusCode, 404);
  assert.equal((await groups()).json().items.some((item: { id: string }) => item.id === id), false);
  const media = () => app.inject({ method: "GET", url: "/v1/media/" + assetId + "/preview" });
  const seriesCatalog = () => app.inject({ method: "GET", url: "/v1/catalog/" + id });
  const visibility = (publish: boolean, headers = owner) => app.inject({
    method: "PATCH", url: "/v1/my-series/" + id + "/visibility", headers, payload: { published: publish },
  });
  assert.equal((await media()).statusCode, 404);

  assert.equal((await seriesCatalog()).statusCode, 404);
  assert.equal((await visibility(true, other)).statusCode, 404);
  assert.equal((await visibility(true)).statusCode, 200);
  const group = (await groups()).json().items.find((item: { id: string }) => item.id === id);
  assert.equal(group.author, fields.author);
  assert.equal(group.count, 2);
  assert.equal((await media()).statusCode, 200);
  const secondAsset = own[0].items[1].id as string;
  const longRename = await app.inject({ method: "PATCH", url: "/v1/my-series/" + id, headers: owner,
    payload: { title: "abcdefghijklm", author: "作者" } });
  assert.equal(longRename.statusCode, 400, longRename.body);
  const removedImage = await app.inject({ method: "PATCH", url: "/api/admin/assets/" + secondAsset, headers: admin(),
    payload: { title: "海岸", published: false } });
  assert.equal(removedImage.statusCode, 200, removedImage.body);
  const renamed = await app.inject({ method: "PATCH", url: "/v1/my-series/" + id, headers: owner,
    payload: { title: "海岸新名称", author: "新署名" } });
  assert.equal(renamed.statusCode, 200, renamed.body);
  assert.equal((await seriesCatalog()).json().items.length, 1);
  assert.equal((await media()).statusCode, 200);
  assert.equal((await visibility(false)).statusCode, 200);
  assert.equal((await media()).statusCode, 404);
  assert.equal((await visibility(true)).statusCode, 200);
  assert.equal((await media()).statusCode, 200);
  const off = await app.inject({ method: "PATCH", url: "/api/admin/categories/" + id, headers: admin(),
    payload: { title: "海岸新名称", sort_order: 2, hidden: 0, published: 0 } });
  assert.equal(off.statusCode, 200, off.body);
  assert.equal((await visibility(false)).statusCode, 200);
  assert.equal((await visibility(true)).statusCode, 200);
  assert.equal((await media()).statusCode, 404);
  assert.equal((await app.inject({ method: "DELETE", url: "/v1/my-series/" + id, headers: owner })).statusCode, 200);
  assert.equal((await upload(fourth, owner)).statusCode, 201);
});
