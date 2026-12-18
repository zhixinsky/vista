import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { existsSync, mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import test, { after, before } from "node:test";
import { DatabaseSync } from "node:sqlite";
import type { NestFastifyApplication } from "@nestjs/platform-fastify";
import { createApp } from "../../src/app.factory";
import { PrismaService } from "../../src/prisma/prisma.module";

const dataDir = mkdtempSync(path.join(tmpdir(), "carvista-diagnostics-"));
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
let cookie = "";
let csrf = "";

before(async () => {
  app = await createApp();
  await app.init();
  await app.getHttpAdapter().getInstance().ready();
  const loggedIn = await app.inject({ method: "POST", url: "/api/admin/login", payload: { username: "admin", password: "secret" } });
  const setCookie = loggedIn.headers["set-cookie"];
  cookie = (Array.isArray(setCookie) ? setCookie[0] : String(setCookie)).split(";")[0];
  csrf = loggedIn.json().csrf;
});

after(async () => {
  await app.close();
});

async function register(): Promise<{ token: string; id: string }> {
  const installId = randomUUID();
  const response = await app.inject({
    method: "POST",
    url: "/v1/devices",
    headers: { "x-forwarded-for": `10.8.${installId.charCodeAt(0)}.${installId.charCodeAt(1)}` },
    payload: { install_id: installId, device_model: "iPhone", device_machine: "iPhone17,2", app_version: "0.6.0", ios_version: "27.2" },
  });
  assert.equal(response.statusCode, 200, response.body);
  const device = await app.get(PrismaService).device.findFirst({ where: { installId } });
  return { token: response.json().device_token as string, id: device?.id ?? "" };
}

test("diagnostics groups failures and lists reports without device tokens", async () => {
  assert.equal((await app.inject({ method: "GET", url: "/api/admin/diagnostics/groups" })).statusCode, 401);
  const first = await register();
  const second = await register();
  const sent = await app.inject({
    method: "POST",
    url: "/v1/events",
    headers: { authorization: `Bearer ${first.token}` },
    payload: {
      events: [
        {
          id: randomUUID(),
          type: "apply_result",
          at: "2026-11-19T04:00:00Z",
          ok: false,
          payload: { message: "缓存已发生变化", target_width: 1920, target_height: 720, mode: "深色" },
        },
        { id: randomUUID(), type: "scan_result", at: "2026-11-19T03:00:00Z", ok: false, payload: { message: "无法扫描" } },
        { id: randomUUID(), type: "apply_result", at: "2026-11-19T05:00:00Z", ok: true, payload: { message: "已写入" } },
        { id: randomUUID(), type: "launch", at: "2026-11-19T05:10:00Z", ok: false, payload: { message: "启动" } },
      ],
    },
  });
  assert.equal(sent.statusCode, 200, sent.body);
  await app.inject({
    method: "POST",
    url: "/v1/events",
    headers: { authorization: `Bearer ${second.token}` },
    payload: {
      events: [{ id: randomUUID(), type: "restore_result", at: "2026-11-19T06:00:00Z", ok: false, payload: { message: "缓存已发生变化" } }],
    },
  });
  const groups = await app.inject({ method: "GET", url: "/api/admin/diagnostics/groups", headers: { cookie } });
  assert.equal(groups.statusCode, 200);
  assert.equal(groups.body.includes("token_hash"), false);
  assert.deepEqual(groups.json().items[0], {
    message: "缓存已发生变化",
    count: 2,
    devices: 2,
    last: "2026-11-19T06:00:00Z",
  });
  assert.equal(groups.json().items.some((item: { message: string }) => item.message === "已写入" || item.message === "启动"), false);
  const page = await app.inject({ method: "GET", url: "/api/admin/diagnostics/failures?page_size=1", headers: { cookie } });
  assert.equal(page.json().total, 3);
  assert.equal(page.json().items.length, 1);
  assert.equal(page.json().items[0].message, "缓存已发生变化");
  assert.equal(page.json().items[0].target, "");
  const older = await app.inject({ method: "GET", url: "/api/admin/diagnostics/failures?page=2&page_size=1", headers: { cookie } });
  assert.equal(older.json().items[0].target, "1920 × 720 深色");
  const reported = await app.inject({
    method: "POST",
    url: "/v1/reports",
    headers: { authorization: `Bearer ${first.token}` },
    payload: { message: "无法写入缓存", system: "27.2", appVersion: "0.6.0", network: { summary: "Wi-Fi 可用" } },
  });
  const listed = await app.inject({ method: "GET", url: "/api/admin/reports?page_size=1", headers: { cookie } });
  assert.equal(listed.json().items[0].summary, "Wi-Fi 可用 · 无法写入缓存");
  assert.match(listed.json().items[0].internal_name, /^cv-/);
  const detail = await app.inject({ method: "GET", url: `/api/admin/reports/${reported.json().id}`, headers: { cookie } });
  assert.equal(detail.json().body.message, "无法写入缓存");
  assert.equal(detail.json().missing, false);
  assert.equal((await app.inject({ method: "GET", url: "/api/admin/reports/missing", headers: { cookie } })).statusCode, 404);
  const overview = await app.inject({ method: "GET", url: "/api/admin/overview", headers: { cookie } });
  assert.equal(overview.statusCode, 200);
  assert.equal(overview.json().devices >= 2, true);
  assert.equal(overview.json().ranked.some((item: { message: string; count: number }) => item.message === "缓存已发生变化" && item.count === 1), true);
  assert.equal(overview.json().ranked.some((item: { message: string }) => item.message === "启动" || item.message === "已写入"), false);
});


test("clear diagnostics is protected and deletes only corresponding records and files", async () => {
  const prisma = app.get(PrismaService);
  const reports = await prisma.report.findMany();
  assert.ok(reports.length > 0);
  assert.equal(existsSync(reports[0].path!), true);
  const headers = { cookie, "x-carvista-csrf": csrf };
  assert.equal((await app.inject({ method: "DELETE", url: "/api/admin/diagnostics/failures", headers: { cookie } })).statusCode, 403);
  assert.equal((await app.inject({ method: "DELETE", url: "/api/admin/reports" })).statusCode, 401);
  const clearFailures = await app.inject({ method: "DELETE", url: "/api/admin/diagnostics/failures", headers });
  assert.equal(clearFailures.json().deleted, 3);
  assert.equal(await prisma.event.count({ where: { type: "launch" } }) > 0, true);
  assert.equal(await prisma.event.count({ where: { type: "apply_result", ok: 1 } }) > 0, true);
  const result = await app.inject({ method: "DELETE", url: "/api/admin/reports", headers });
  assert.equal(result.statusCode, 200, result.body);
  assert.equal(result.json().deleted, reports.length);
  assert.equal(result.json().failed, 0);
  assert.equal(existsSync(reports[0].path!), false);
  assert.equal(await prisma.report.count(), 0);
});
