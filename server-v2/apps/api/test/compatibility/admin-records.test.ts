import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import test, { after, before } from "node:test";
import { DatabaseSync } from "node:sqlite";
import type { NestFastifyApplication } from "@nestjs/platform-fastify";
import sharp from "sharp";
import { createApp } from "../../src/app.factory";
import { PrismaService } from "../../src/prisma/prisma.module";

const dataDir = mkdtempSync(path.join(tmpdir(), "carvista-records-"));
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
`);
db.close();

let app: NestFastifyApplication;
let jpeg: Buffer = Buffer.alloc(0);
let png: Buffer = Buffer.alloc(0);
let session: { cookie: string; csrf: string };

before(async () => {
  jpeg = await sharp({ create: { width: 32, height: 16, channels: 3, background: { r: 20, g: 80, b: 90 } } }).jpeg().toBuffer();
  png = await sharp({ create: { width: 40, height: 16, channels: 3, background: { r: 20, g: 30, b: 40 } } }).png().toBuffer();
  app = await createApp();
  await app.init();
  await app.getHttpAdapter().getInstance().ready();
  const loggedIn = await app.inject({ method: "POST", url: "/api/admin/login", payload: { username: "admin", password: "secret" } });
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

function multipart(fields: Record<string, string>, files: Record<string, { filename: string; data: Buffer; type: string }>) {
  const boundary = "----carvista-records";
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
  return { payload: Buffer.concat(chunks), headers: { "content-type": `multipart/form-data; boundary=${boundary}` } };
}

async function register(): Promise<{ token: string; id: string }> {
  const installId = randomUUID();
  const response = await app.inject({
    method: "POST",
    url: "/v1/devices",
    headers: { "x-forwarded-for": `10.9.0.${installId.slice(0, 2)}` },
    payload: { install_id: installId, device_model: "iPhone", device_machine: "iPhone17,2", app_version: "0.6.0", ios_version: "27.2" },
  });
  assert.equal(response.statusCode, 200, response.body);
  const device = await app.get(PrismaService).device.findFirst({ where: { installId } });
  return { token: response.json().device_token as string, id: device?.id ?? "" };
}

test("share moderation keeps the displayed like count", async () => {
  const owner = await register();
  const other = await register();
  const shareId = randomUUID();
  const created = multipart(
    { id: shareId, title: "海岸共享", description: "夜景公路", author: "作者甲", width: "40", height: "16" },
    {
      preview: { filename: "preview.jpg", data: jpeg, type: "image/jpeg" },
      original: { filename: "original.png", data: png, type: "image/png" },
    },
  );
  const uploaded = await app.inject({
    method: "POST",
    url: "/v1/shares",
    headers: { authorization: `Bearer ${owner.token}`, ...created.headers },
    payload: created.payload,
  });
  assert.equal(uploaded.statusCode, 200, uploaded.body);
  const listed = await app.inject({ method: "GET", url: "/api/admin/shares", headers: { cookie: session.cookie } });
  assert.equal(listed.json().items[0].likes, 0);
  assert.match(listed.json().items[0].internal_name, /^cv-/);
  assert.equal(listed.body.includes("token_hash"), false);
  const pin = await app.inject({ method: "POST", url: `/api/admin/shares/${shareId}/pin`, headers: admin(), payload: { pinned: true } });
  assert.equal(pin.statusCode, 200, pin.body);
  for (const sort of ["likes", "latest", "comments"]) {
    const feed = await app.inject({ method: "GET", url: `/v1/shares?sort=${sort}` });
    assert.equal(feed.json().items[0].id, shareId);
    assert.equal(feed.json().items[0].pinned, true);
  }
  const pinnedAdmin = await app.inject({ method: "GET", url: "/api/admin/shares", headers: { cookie: session.cookie } });
  assert.equal(pinnedAdmin.json().items[0].pinned, true);
  assert.equal((await app.inject({ method: "POST", url: `/api/admin/shares/${shareId}/pin`, headers: admin(), payload: { pinned: "yes" } })).statusCode, 400);
  assert.equal((await app.inject({ method: "POST", url: `/api/admin/shares/${shareId}/pin`, headers: admin(), payload: { pinned: false } })).statusCode, 200);
  assert.equal((await app.inject({ method: "GET", url: "/v1/shares" })).json().items[0].pinned, false);
  const rejected = await app.inject({
    method: "POST",
    url: `/api/admin/shares/${shareId}/likes`,
    headers: admin(),
    payload: { likes: -1 },
  });
  assert.equal(rejected.statusCode, 400);
  const liked = await app.inject({
    method: "POST",
    url: `/api/admin/shares/${shareId}/likes`,
    headers: admin(),
    payload: { likes: 20 },
  });
  assert.equal(liked.statusCode, 200);
  const visible = await app.inject({ method: "GET", url: "/v1/shares", headers: { authorization: `Bearer ${owner.token}` } });
  assert.equal(visible.json().items[0].likes, 20);
  const toggled = await app.inject({
    method: "POST",
    url: `/v1/shares/${shareId}/like`,
    headers: { authorization: `Bearer ${other.token}` },
  });
  assert.equal(toggled.json().likes, 21);
  const edited = await app.inject({
    method: "POST",
    url: `/api/admin/shares/${shareId}/edit`,
    headers: admin(),
    payload: { title: "统一编辑", description: "后台描述", likes: 8 },
  });
  assert.equal(edited.statusCode, 200);
  const afterEdit = await app.inject({ method: "GET", url: "/v1/shares" });
  assert.equal(afterEdit.json().items[0].title, "统一编辑");
  assert.equal(afterEdit.json().items[0].likes, 8);
  const blank = await app.inject({
    method: "POST",
    url: `/api/admin/shares/${shareId}/title`,
    headers: admin(),
    payload: { title: " " },
  });
  assert.equal(blank.statusCode, 400);
  const unpublished = await app.inject({
    method: "POST",
    url: `/api/admin/shares/${shareId}/publish`,
    headers: admin(),
    payload: { published: false },
  });
  assert.equal(unpublished.json().published, 0);
  assert.deepEqual((await app.inject({ method: "GET", url: "/v1/shares" })).json().items, []);
  assert.equal((await app.inject({ method: "GET", url: `/v1/shares/${shareId}/original` })).statusCode, 404);
  const original = await app.inject({
    method: "GET",
    url: `/api/admin/shares/${shareId}/original?download=1`,
    headers: { cookie: session.cookie },
  });
  assert.equal(original.statusCode, 200);
  assert.equal(String(original.headers["content-type"]).startsWith("image/png"), true);
  assert.match(String(original.headers["content-disposition"]), /attachment/);
  const removed = await app.inject({ method: "DELETE", url: `/api/admin/shares/${shareId}`, headers: admin() });
  assert.equal(removed.statusCode, 200);
  assert.equal((await app.inject({ method: "GET", url: `/api/admin/shares/${shareId}/preview`, headers: { cookie: session.cookie } })).statusCode, 404);
});

test("user profiles page through works, reports, events, and likes", async () => {
  const prisma = app.get(PrismaService);
  await prisma.device.create({
    data: {
      id: "library-device",
      installId: "carvista-library",
      tokenHash: "library-hash",
      internalName: "cv-library",
      firstSeen: "2026-11-01T00:00:00Z",
      lastSeen: "2026-11-21T00:00:00Z",
    },
  });
  const user = await register();
  const other = await register();
  await app.inject({
    method: "POST",
    url: "/v1/events",
    headers: { authorization: `Bearer ${user.token}` },
    payload: { events: [{ id: randomUUID(), type: "apply_result", at: "2026-11-19T04:00:00Z", ok: false, payload: { message: "缓存已发生变化" } }] },
  });
  const failed = await app.inject({ method: "GET", url: `/api/admin/users/${user.id}`, headers: { cookie: session.cookie } });
  assert.equal(failed.json().apply_status, "失败");
  const firstPage = await app.inject({ method: "GET", url: "/api/admin/users?page_size=1", headers: { cookie: session.cookie } });
  assert.equal(firstPage.json().items.length, 1);
  assert.equal(firstPage.json().total > 1, true);
  assert.equal(failed.body.includes("token_hash"), false);
  assert.equal(failed.body.includes("library-hash"), false);
  await app.inject({
    method: "POST",
    url: "/v1/events",
    headers: { authorization: `Bearer ${user.token}` },
    payload: { events: [{ id: randomUUID(), type: "apply_result", at: "2026-11-19T05:00:00Z", ok: true, payload: { message: "已写入" } }] },
  });
  const workId = randomUUID();
  const work = multipart(
    { id: workId, source: "photo", width: "40", height: "16", mode: "深色", created_at: "2026-11-19T04:00:00Z" },
    {
      preview: { filename: "preview.jpg", data: jpeg, type: "image/jpeg" },
      original: { filename: "original.png", data: png, type: "image/png" },
    },
  );
  assert.equal((await app.inject({
    method: "POST",
    url: "/v1/works",
    headers: { authorization: `Bearer ${user.token}`, ...work.headers },
    payload: work.payload,
  })).statusCode, 200);
  const shareId = randomUUID();
  const share = multipart(
    { id: shareId, title: "用户精选", description: "介绍", author: "甲", width: "40", height: "16" },
    {
      preview: { filename: "preview.jpg", data: jpeg, type: "image/jpeg" },
      original: { filename: "original.png", data: png, type: "image/png" },
    },
  );
  await app.inject({
    method: "POST",
    url: "/v1/shares",
    headers: { authorization: `Bearer ${user.token}`, ...share.headers },
    payload: share.payload,
  });
  await app.inject({ method: "POST", url: `/v1/shares/${shareId}/like`, headers: { authorization: `Bearer ${other.token}` } });
  const reported = await app.inject({
    method: "POST",
    url: "/v1/reports",
    headers: { authorization: `Bearer ${user.token}` },
    payload: { message: "无法写入缓存", system: "27.2", appVersion: "0.6.0", network: { summary: "Wi-Fi 可用" } },
  });
  const profile = await app.inject({ method: "GET", url: `/api/admin/users/${user.id}`, headers: { cookie: session.cookie } });
  assert.equal(profile.json().apply_status, "成功");
  assert.equal(profile.json().work_count, 1);
  assert.equal(profile.json().share_count, 1);
  assert.equal(profile.json().report_count, 1);
  assert.equal(profile.json().failure_count, 1);
  assert.equal(typeof profile.json().install_id, "string");
  assert.equal((await app.inject({ method: "GET", url: "/api/admin/users/library-device", headers: { cookie: session.cookie } })).statusCode, 404);
  const events = await app.inject({
    method: "GET",
    url: `/api/admin/users/${user.id}/events?ok=0`,
    headers: { cookie: session.cookie },
  });
  assert.equal(events.json().total, 1);
  assert.equal(events.json().items[0].payload.message, "缓存已发生变化");
  const works = await app.inject({ method: "GET", url: `/api/admin/users/${user.id}/works`, headers: { cookie: session.cookie } });
  assert.equal(works.json().items[0].mode, "深色");
  const original = await app.inject({ method: "GET", url: `/api/admin/works/${workId}/original`, headers: { cookie: session.cookie } });
  assert.match(String(original.headers["content-disposition"]), /attachment/);
  const report = await app.inject({
    method: "GET",
    url: `/api/admin/users/${user.id}/reports/${reported.json().id}`,
    headers: { cookie: session.cookie },
  });
  assert.equal(report.json().body.message, "无法写入缓存");
  const likes = await app.inject({ method: "GET", url: `/api/admin/users/${other.id}/likes`, headers: { cookie: session.cookie } });
  assert.equal(likes.json().items[0].id, shareId);
  const names = (await app.inject({ method: "GET", url: "/api/admin/users?page_size=100", headers: { cookie: session.cookie } })).json().items as { internal_name: string }[];
  assert.equal(names.some((item) => item.internal_name === "cv-library"), false);
});


test("works filter by author and Shanghai date before pagination", async () => {
  const db = app.get(PrismaService);
  const owner = await register();
  const other = await register();
  await db.device.update({ where: { id: owner.id }, data: { internalName: "cv-search-author" } });
  await db.device.update({ where: { id: other.id }, data: { internalName: "cv-other-author" } });
  for (const [deviceId, at] of [[owner.id, "2026-01-01T15:59:59Z"], [owner.id, "2026-01-01T16:00:00Z"], [owner.id, "2026-01-02T15:59:59Z"], [owner.id, "2026-01-02T16:00:00Z"], [other.id, "2026-01-02T01:00:00Z"]]) {
    await db.work.create({ data: { id: randomUUID(), deviceId, createdAt: at, previewPath: "unused.jpg", source: "photo" } });
  }
  const url = "/api/admin/works?author=search-author&date_from=2026-01-02&date_to=2026-01-02&page_size=1";
  const first = await app.inject({ method: "GET", url, headers: { cookie: session.cookie } });
  assert.equal(first.statusCode, 200, first.body);
  assert.equal(first.json().total, 2);
  assert.equal(first.json().items.length, 1);
  assert.equal(first.json().items[0].created_at, "2026-01-02T15:59:59Z");
  const second = await app.inject({ method: "GET", url: `${url}&page=2`, headers: { cookie: session.cookie } });
  assert.equal(second.json().items[0].created_at, "2026-01-01T16:00:00Z");
  for (const query of ["date_from=2026-02-30", "date_from=2026-01-03&date_to=2026-01-02"]) {
    assert.equal((await app.inject({ method: "GET", url: `/api/admin/works?${query}`, headers: { cookie: session.cookie } })).statusCode, 400);
  }
  assert.equal((await app.inject({ method: "GET", url })).statusCode, 401);
});


test("admin featured sorting uses all rows before paging", async () => {
  const db = app.get(PrismaService);
  const owner = await register();
  const ids = [randomUUID(), randomUUID(), randomUUID()];
  for (let i = 0; i < ids.length; i++) await db.share.create({ data: { id: ids[i], deviceId: owner.id,
    title: `排序${i}`, previewPath: "unused.jpg", originalPath: "unused.jpg", likesOffset: i === 0 ? 1000 : 0,
    createdAt: `2099-01-0${i + 1}T00:00:00Z` } });
  await db.$executeRaw`INSERT INTO v2_share_comments(id, share_id, device_id, body, created_at)
    VALUES(${randomUUID()}, ${ids[1]}, ${owner.id}, '评论', '2099-01-01T00:00:00Z')`;
  for (const [sort, expected] of [["likes", ids[0]], ["comments", ids[1]], ["latest", ids[2]]]) {
    const result = await app.inject({ method: "GET", url: `/api/admin/shares?sort=${sort}&page_size=1`, headers: { cookie: session.cookie } });
    assert.equal(result.statusCode, 200, result.body);
    assert.equal(result.json().items[0].id, expected);
    if (sort === "comments") assert.equal(result.json().items[0].comments, 1);
  }
  assert.equal((await app.inject({ method: "GET", url: "/api/admin/shares?sort=invalid", headers: { cookie: session.cookie } })).statusCode, 400);
});


test("admin can inspect and delete a share comment with csrf", async () => {
  const db = app.get(PrismaService), owner = await register(), share = randomUUID(), other = randomUUID(), comment = randomUUID();
  for (const id of [share, other]) await db.share.create({ data: { id, deviceId: owner.id, title: "测试", previewPath: "unused", originalPath: "unused", createdAt: "2026-01-01T00:00:00Z", published: 0 } });
  await db.$executeRaw`INSERT INTO v2_share_comments(id, share_id, device_id, body, created_at) VALUES(${comment}, ${share}, ${owner.id}, '一条评论', '2026-01-01T00:00:00Z')`;
  const base = `/api/admin/shares/${share}/comments`;
  assert.equal((await app.inject({ method: "GET", url: base })).statusCode, 401);
  const list = await app.inject({ method: "GET", url: base, headers: { cookie: session.cookie } });
  assert.equal(list.statusCode, 200, list.body);
  assert.equal(list.json().items[0].body, "一条评论");
  assert.equal((await app.inject({ method: "DELETE", url: `${base}/${comment}`, headers: { cookie: session.cookie } })).statusCode, 403);
  assert.equal((await app.inject({ method: "DELETE", url: `/api/admin/shares/${other}/comments/${comment}`, headers: admin() })).statusCode, 404);
  assert.equal((await app.inject({ method: "DELETE", url: `${base}/${comment}`, headers: admin() })).statusCode, 200);
  assert.equal((await app.inject({ method: "GET", url: base, headers: { cookie: session.cookie } })).json().total, 0);
});


test("default wallpaper config requires six distinct known groups and admin csrf", async () => {
  const url = "/api/admin/settings/default-wallpapers";
  const groups = ["Blue", "Brown", "DarkBlue", "Green", "Grey", "Hero"];
  assert.equal((await app.inject({ method: "GET", url })).statusCode, 401);
  assert.equal((await app.inject({ method: "POST", url, headers: {cookie: session.cookie}, payload: {groups} })).statusCode, 403);
  for (const invalid of [groups.slice(0,5), [...groups.slice(0,5), "Blue"], [...groups.slice(0,5), "unknown"]])
    assert.equal((await app.inject({ method: "POST", url, headers: admin(), payload: { groups: invalid } })).statusCode, 400);
  assert.equal((await app.inject({ method: "POST", url, headers: admin(), payload: {groups} })).statusCode, 200);
  assert.deepEqual((await app.inject({ method: "GET", url })).json().groups, undefined);
  assert.deepEqual((await app.inject({ method: "GET", url, headers: {cookie: session.cookie} })).json().groups, groups);
  assert.deepEqual((await app.inject({ method: "GET", url: "/v1/default-wallpapers" })).json().groups, groups);
  const image = await app.inject({ method: "GET", url: "/v1/default-wallpapers/Blue/Dark" });
  assert.equal(image.statusCode, 200);
  assert.equal(image.headers["content-type"], "image/jpeg");
  assert.equal(image.rawPayload.subarray(0, 2).toString("hex"), "ffd8");
  assert.equal((await app.inject({ method: "GET", url: "/v1/default-wallpapers/Red/Dark" })).statusCode, 404);
  assert.equal((await app.inject({ method: "GET", url: "/v1/default-wallpapers/Blue/invalid" })).statusCode, 404);
});


test("wallpaper codes preserve one file and only the owner can revoke", async () => {
  const owner = await register(), other = await register();
  const dark = Buffer.from("wallpaper snapshot");
  const form = multipart({ title: "测试壁纸", modes: JSON.stringify(["导入"]) }, {
    file0: { filename: "dark.cpbitmap", data: dark, type: "application/octet-stream" },
  });
  const created = await app.inject({ method: "POST", url: "/v1/wallpaper-codes", headers: { authorization: `Bearer ${owner.token}`, ...form.headers }, payload: form.payload });
  assert.equal(created.statusCode, 201, created.body);
  const code = created.json().code as string;
  assert.match(code, /^[A-Z2-9]{8}$/);
  const info = await app.inject({ method: "GET", url: `/v1/wallpaper-codes/${code}` });
  assert.equal(info.statusCode, 200);
  assert.deepEqual(info.json().entries.map((x: {mode: string}) => x.mode), ["导入"]);
  const file = await app.inject({ method: "GET", url: `/v1/wallpaper-codes/${code}/files/0` });
  assert.deepEqual(file.rawPayload, dark);
  const forbidden = await app.inject({ method: "DELETE", url: `/v1/wallpaper-codes/${code}`, headers: { authorization: `Bearer ${other.token}` } });
  assert.equal(forbidden.statusCode, 403);
  const removed = await app.inject({ method: "DELETE", url: `/v1/wallpaper-codes/${code}`, headers: { authorization: `Bearer ${owner.token}` } });
  assert.equal(removed.statusCode, 200);
  assert.equal((await app.inject({ method: "GET", url: `/v1/wallpaper-codes/${code}` })).statusCode, 404);
  const again = await app.inject({ method: "POST", url: "/v1/wallpaper-codes", headers: { authorization: `Bearer ${owner.token}`, ...form.headers }, payload: form.payload });
  const expired = again.json().code as string;
  await app.get(PrismaService).$executeRaw`UPDATE v2_wallpaper_codes SET expires_at = 0 WHERE code = ${expired}`;
  assert.equal((await app.inject({ method: "GET", url: `/v1/wallpaper-codes/${expired}` })).statusCode, 404);
});


test("most recently pinned shares lead every feed and repinning moves them forward", async () => {
  const owner = await register();
  const db = app.get(PrismaService);
  const ids = [randomUUID(), randomUUID(), randomUUID()];
  try {
    for (const [index, id] of ids.entries()) await db.share.create({ data: {
      id, deviceId: owner.id, title: "置顶排序", previewPath: "unused", originalPath: "unused",
      createdAt: `2026-01-0${3-index}T00:00:00Z`, published: 1, likesOffset: 100-index,
    } });
    const pin = async (id: string, pinned: boolean) => {
      const result = await app.inject({ method: "POST", url: `/api/admin/shares/${id}/pin`, headers: admin(), payload: { pinned } });
      assert.equal(result.statusCode, 200, result.body);
    };
    const check = async (expected: string[]) => {
      for (const sort of ["likes", "latest", "comments"]) {
        for (const url of [`/v1/shares?sort=${sort}`, `/api/admin/shares?sort=${sort}`]) {
          const result = await app.inject({ method: "GET", url, headers: { cookie: session.cookie } });
          assert.equal(result.statusCode, 200, result.body);
          assert.deepEqual(result.json().items.slice(0, 3).map((item: { id: string }) => item.id), expected);
        }
      }
    };
    for (const id of ids) await pin(id, true);
    await check([ids[2], ids[1], ids[0]]);
    await pin(ids[0], false);
    await pin(ids[0], true);
    await check([ids[0], ids[2], ids[1]]);
    await pin(ids[1], true); // Repeated identical request is idempotent.
    await check([ids[0], ids[2], ids[1]]);
  } finally {
    await db.share.deleteMany({ where: { id: { in: ids } } });
  }
});
