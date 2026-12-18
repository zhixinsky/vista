import assert from "node:assert/strict";
import { mkdtempSync } from "node:fs";
import { existsSync } from "node:fs";
import { mkdir, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import test, { after, before } from "node:test";
import { DatabaseSync } from "node:sqlite";
import type { NestFastifyApplication } from "@nestjs/platform-fastify";
import { createApp } from "../../src/app.factory";
import { PrismaService } from "../../src/prisma/prisma.module";

const dataDir = mkdtempSync(path.join(tmpdir(), "carvista-settings-"));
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

const old = "2020-01-01T00:00:00Z";
const recent = "2026-11-21T00:00:00Z";
let app: NestFastifyApplication;
let cookie = "";
let csrf = "";

before(async () => {
  app = await createApp();
  await app.init();
  await app.getHttpAdapter().getInstance().ready();
  const loggedIn = await app.inject({ method: "POST", url: "/api/admin/login", payload: { username: "admin", password: "secret" } });
  const setCookie = loggedIn.headers["set-cookie"];
  cookie = (Array.isArray(setCookie) ? setCookie[0] : String(setCookie)).split(";")[0];
  csrf = loggedIn.json().csrf as string;
});

after(async () => {
  await app.close();
});

async function place(relative: string): Promise<string> {
  const file = path.join(dataDir, relative);
  await mkdir(path.dirname(file), { recursive: true });
  await writeFile(file, "file");
  return file;
}

test("manual prune previews counts and keeps the library device", async () => {
  assert.equal((await app.inject({ method: "GET", url: "/api/admin/settings/prune" })).statusCode, 401);
  const prisma = app.get(PrismaService);
  const seen = { firstSeen: recent, lastSeen: recent };
  await prisma.device.create({
    data: { id: "user", installId: "user-install", tokenHash: "secret-hash", internalName: "cv-user", ...seen },
  });
  await prisma.device.create({
    data: { id: "library", installId: "carvista-library", tokenHash: "library-hash", internalName: "cv-library", ...seen },
  });
  const oldWork = await place("works/user/old.jpg");
  const oldReport = await place("reports/old.json");
  const oldShare = await place("shares/old/preview.jpg");
  const libraryShare = await place("shares/library/preview.jpg");
  const recentShare = await place("shares/recent/preview.jpg");
  await prisma.work.create({ data: { id: "old-work", deviceId: "user", createdAt: old, previewPath: oldWork, originalPath: oldWork } });
  await prisma.work.create({ data: { id: "new-work", deviceId: "user", createdAt: recent, previewPath: recentShare } });
  await prisma.event.create({ data: { id: "old-event", deviceId: "user", type: "launch", at: old, payload: "{}" } });
  await prisma.event.create({ data: { id: "new-event", deviceId: "user", type: "launch", at: recent, payload: "{}" } });
  await prisma.report.create({ data: { id: "old-report", deviceId: "user", createdAt: old, path: oldReport } });
  await prisma.share.create({
    data: { id: "old-share", deviceId: "user", title: "旧精选", createdAt: old, previewPath: oldShare, originalPath: oldShare },
  });
  await prisma.share.create({
    data: { id: "library-share", deviceId: "library", title: "图库", createdAt: old, previewPath: libraryShare, originalPath: libraryShare },
  });
  await prisma.share.create({
    data: { id: "new-share", deviceId: "user", title: "新精选", createdAt: recent, previewPath: recentShare, originalPath: recentShare },
  });
  await prisma.shareLike.create({ data: { shareId: "old-share", deviceId: "user", createdAt: old } });
  await prisma.shareLike.create({ data: { shareId: "new-share", deviceId: "user", createdAt: recent } });
  const preview = await app.inject({ method: "GET", url: "/api/admin/settings/prune", headers: { cookie } });
  assert.equal(preview.json().days, 180);
  assert.equal(preview.json().works, 1);
  assert.equal(preview.json().events, 1);
  assert.equal(preview.json().reports, 1);
  assert.equal(preview.json().shares, 1);
  assert.equal(existsSync(oldWork), true);
  const denied = await app.inject({ method: "POST", url: "/api/admin/settings/prune", headers: { cookie }, payload: { confirm: true } });
  assert.equal(denied.statusCode, 403);
  const unconfirmed = await app.inject({
    method: "POST",
    url: "/api/admin/settings/prune",
    headers: { cookie, "x-carvista-csrf": csrf },
    payload: { confirm: false },
  });
  assert.equal(unconfirmed.statusCode, 400);
  assert.equal(await prisma.work.count(), 2);
  const removed = await app.inject({
    method: "POST",
    url: "/api/admin/settings/prune",
    headers: { cookie, "x-carvista-csrf": csrf },
    payload: { confirm: true },
  });
  assert.equal(removed.statusCode, 200, removed.body);
  assert.equal(removed.json().shares, 1);
  assert.equal(existsSync(oldWork), false);
  assert.equal(existsSync(oldReport), false);
  assert.equal(existsSync(oldShare), false);
  assert.equal(existsSync(libraryShare), true);
  assert.equal(existsSync(recentShare), true);
  assert.deepEqual((await prisma.share.findMany({ select: { id: true }, orderBy: { id: "asc" } })).map((row) => row.id), ["library-share", "new-share"]);
  assert.equal(await prisma.work.count({ where: { id: "new-work" } }), 1);
  assert.equal(await prisma.event.count({ where: { id: "new-event" } }), 1);
  assert.equal(await prisma.shareLike.count(), 1);
  const again = await app.inject({ method: "GET", url: "/api/admin/settings/prune", headers: { cookie } });
  assert.equal(again.json().works, 0);
  assert.equal(again.json().shares, 0);
  assert.equal(again.body.includes("secret-hash"), false);
});
