import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { mkdtempSync, readdirSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import test, { after, before } from "node:test";
import { DatabaseSync } from "node:sqlite";
import { crc32, deflateRawSync } from "node:zlib";
import type { NestFastifyApplication } from "@nestjs/platform-fastify";
import { createApp } from "../../src/app.factory";
import { PrismaService } from "../../src/prisma/prisma.module";
const dataDir = mkdtempSync(path.join(tmpdir(), "carvista-v2-features-"));
const databasePath = path.join(dataDir, "carvista.sqlite");
Object.assign(process.env, {
  CARVISTA_ADMIN_USER: "admin",
  CARVISTA_ADMIN_PASSWORD: "secret",
  CARVISTA_SESSION_SECRET: "test-secret",
  CARVISTA_DATA: dataDir,
  DATABASE_URL: `file:${databasePath.replaceAll("\\", "/")}`,
  NODE_ENV: "test",
  CARVISTA_PUBLIC_URL: "https://updates.example.test",
});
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
let cookie: string, csrf: string;
before(async () => {
  app = await createApp();
  app.useLogger(false);
  await app.init();
  await app.getHttpAdapter().getInstance().ready();
  const login = await app.inject({
    method: "POST",
    url: "/api/admin/login",
    payload: { username: "admin", password: "secret" },
  });
  cookie = String(login.headers["set-cookie"]).split(";")[0];
  csrf = login.json().csrf;
});
after(async () => {
  await app.close();
});
const headers = () => ({ cookie, "x-carvista-csrf": csrf });
function zip(entries: Record<string, Buffer>) {
  const chunks: Buffer[] = [],
    central: Buffer[] = [];
  let offset = 0;
  for (const [name, data] of Object.entries(entries)) {
    const filename = Buffer.from(name),
      compressed = deflateRawSync(data),
      checksum = crc32(data);
    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50);
    local.writeUInt16LE(20, 4);
    local.writeUInt16LE(8, 8);
    local.writeUInt32LE(checksum, 14);
    local.writeUInt32LE(compressed.length, 18);
    local.writeUInt32LE(data.length, 22);
    local.writeUInt16LE(filename.length, 26);
    chunks.push(local, filename, compressed);
    const entry = Buffer.alloc(46);
    entry.writeUInt32LE(0x02014b50);
    entry.writeUInt16LE(20, 4);
    entry.writeUInt16LE(20, 6);
    entry.writeUInt16LE(8, 10);
    entry.writeUInt32LE(checksum, 16);
    entry.writeUInt32LE(compressed.length, 20);
    entry.writeUInt32LE(data.length, 24);
    entry.writeUInt16LE(filename.length, 28);
    entry.writeUInt32LE(offset, 42);
    central.push(entry, filename);
    offset += local.length + filename.length + compressed.length;
  }
  const directory = Buffer.concat(central),
    end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50);
  end.writeUInt16LE(Object.keys(entries).length, 8);
  end.writeUInt16LE(Object.keys(entries).length, 10);
  end.writeUInt32LE(directory.length, 12);
  end.writeUInt32LE(offset, 16);
  return Buffer.concat([...chunks, directory, end]);
}
function ipa(build = "16", bundle = "local.carvista", min = "17.0") {
  return zip({
    "Payload/CarVista.app/Info.plist": Buffer.from(
      `<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>${bundle}</string><key>CFBundleShortVersionString</key><string>0.9.0</string><key>CFBundleVersion</key><string>${build}</string><key>MinimumOSVersion</key><string>${min}</string><key>CFBundleExecutable</key><string>CarVista</string></dict></plist>`,
    ),
    "Payload/CarVista.app/CarVista": Buffer.from("test-only executable"),
  });
}
function form(file: Buffer, fields: Record<string, string> = {}) {
  const boundary = "----v2-test";
  const parts: Buffer[] = [];
  for (const [k, v] of Object.entries({
    notes: "修复与更新",
    channel: "stable",
    min_build: "0",
    ...fields,
  })) {
    parts.push(
      Buffer.from(
        `--${boundary}\r\nContent-Disposition: form-data; name="${k}"\r\n\r\n${v}\r\n`,
      ),
    );
  }
  parts.push(
    Buffer.from(
      `--${boundary}\r\nContent-Disposition: form-data; name="file"; filename="CarVista.ipa"\r\nContent-Type: application/octet-stream\r\n\r\n`,
    ),
    file,
    Buffer.from(`\r\n--${boundary}--\r\n`),
  );
  return {
    payload: Buffer.concat(parts),
    headers: {
      ...headers(),
      "content-type": `multipart/form-data; boundary=${boundary}`,
    },
  };
}
async function upload(
  build: string,
  fields: Record<string, string> = {},
  min = "17.0",
) {
  const response = await app.inject({
    method: "POST",
    url: "/api/admin/releases",
    ...form(ipa(build, "local.carvista", min), fields),
  });
  assert.equal(response.statusCode, 201, response.body);
  return response.json();
}
async function publish(id: string, status = "published") {
  const r = await app.inject({
    method: "PATCH",
    url: `/api/admin/releases/${id}`,
    headers: headers(),
    payload: { status },
  });
  assert.equal(r.statusCode, 200, r.body);
  return r.json();
}

test("IPA: draft is private; publish/check/download/withdraw preserve channel and OS rules", async () => {
  const created = await upload("16", { min_build: "15" });
  assert.equal(created.version, "0.9.0");
  assert.equal(created.build, "16");
  assert.equal(created.status, "draft");
  assert.equal(created.sha256.length, 64);
  assert.equal(
    (await app.inject({ url: `/api/app/releases/${created.id}/download` }))
      .statusCode,
    404,
  );
  assert.equal(
    (await app.inject({ url: `/api/admin/releases/${created.id}/download` }))
      .statusCode,
    401,
  );
  const noCsrf = await app.inject({
    method: "PATCH",
    url: `/api/admin/releases/${created.id}`,
    headers: { cookie },
    payload: { status: "published" },
  });
  assert.equal(noCsrf.statusCode, 403);
  await publish(created.id);
  let checked = await app.inject({ url: "/api/app/updates?build=14&ios=27.3" });
  assert.equal(checked.statusCode, 200, checked.body);
  assert.equal(checked.json().required, true);
  assert.equal(checked.json().release.build, "16");
  assert.equal(
    checked.json().release.download_url,
    `https://updates.example.test/api/app/releases/${created.id}/download`,
  );
  assert.equal(
    (await app.inject({ url: "/api/app/updates?build=15&ios=27.3" })).json()
      .required,
    false,
  );
  assert.equal(
    (await app.inject({ url: "/api/app/updates?build=16&ios=27.3" })).json()
      .update_available,
    false,
  );
  assert.equal(
    (await app.inject({ url: "/api/app/updates?build=14&ios=16.0" })).json()
      .update_available,
    false,
  );
  const binary = await app.inject({
    url: `/api/app/releases/${created.id}/download`,
  });
  assert.equal(binary.statusCode, 200);
  assert.deepEqual(binary.rawPayload, ipa("16"));
  assert.match(
    String(binary.headers["content-disposition"]),
    /CarVista-0.9.0-16.ipa/,
  );
  const beta = await upload("17", { channel: "beta" });
  await publish(beta.id);
  assert.equal(
    (await app.inject({ url: "/api/app/updates?build=14&ios=27.3" })).json()
      .release.build,
    "16",
  );
  assert.equal(
    (
      await app.inject({
        url: "/api/app/updates?build=14&ios=27.3&channel=beta",
      })
    ).json().release.build,
    "17",
  );
  const incompatible = await upload("18", {}, "99.0");
  await publish(incompatible.id);
  assert.equal(
    (await app.inject({ url: "/api/app/updates?build=14&ios=27.3" })).json()
      .release.build,
    "16",
  );
  await publish(created.id, "withdrawn");
  assert.equal(
    (await app.inject({ url: `/api/app/releases/${created.id}/download` }))
      .statusCode,
    404,
  );
  assert.equal(
    (await app.inject({ url: "/api/app/updates?build=14&ios=27.3" })).json()
      .update_available,
    false,
  );
  assert.equal(
    (await app.inject({ url: "/api/app/updates?build=garbage&ios=27.3" }))
      .statusCode,
    400,
  );
  const listing = await app.inject({
    url: "/api/admin/releases",
    headers: headers(),
  });
  assert.equal(
    listing.json().items.find((r: { id: string }) => r.id === created.id)
      .downloads,
    1,
  );
});
test("IPA: invalid archives, wrong bundle, duplicate build and tampering are rejected", async () => {
  const folder = path.join(dataDir, "app-releases"),
    beforeFiles = readdirSync(folder).length;
  for (const file of [
    Buffer.from("not an ipa"),
    ipa("20", "wrong.bundle"),
    zip({ "Info.plist": Buffer.from("invalid") }),
  ]) {
    const r = await app.inject({
      method: "POST",
      url: "/api/admin/releases",
      ...form(file),
    });
    assert.equal(r.statusCode, 400, r.body);
  }
  const duplicate = await app.inject({
    method: "POST",
    url: "/api/admin/releases",
    ...form(ipa("16")),
  });
  assert.equal(duplicate.statusCode, 409, duplicate.body);
  assert.equal(readdirSync(folder).length, beforeFiles);
  const row = await upload("21");
  const file = ipa("21");
  file[file.length - 1] ^= 1;
  writeFileSync(path.join(folder, `${row.id}.ipa`), file);
  const r = await app.inject({
    method: "PATCH",
    url: `/api/admin/releases/${row.id}`,
    headers: headers(),
    payload: { status: "published" },
  });
  assert.equal(r.statusCode, 409, r.body);
});
test("analytics: full cohort, exact beta mapping, latest status, unknown outcomes and safe filters", async () => {
  const prisma = app.get(PrismaService),
    at = new Date().toISOString().replace(/\.\d{3}Z$/, "Z");
  for (let i = 0; i < 25; i++) {
    await prisma.device.create({
      data: {
        id: `d${i}`,
        installId: `install-${i}`,
        tokenHash: "not-exposed",
        internalName: `test-${i}`,
        deviceMachine: i < 20 ? "iPhone17,2" : "iPhone18,2",
        iosVersion: "27.3",
        appVersion: "0.8.2（15）",
        firstSeen: at,
        lastSeen: at,
      },
    });
  }
  await prisma.device.create({
    data: {
      id: "library",
      installId: "carvista-library",
      tokenHash: "library-secret",
      internalName: "library",
      firstSeen: at,
      lastSeen: at,
    },
  });
  await prisma.$executeRaw`INSERT INTO v2_device_profiles (device_id,ios_build,app_build) VALUES ('d0','TESTBUILD1','15')`;
  const mapped = await app.inject({
    method: "PUT",
    url: "/api/admin/system-versions",
    headers: headers(),
    payload: {
      build: "TESTBUILD1",
      version: "27.3",
      stage: "beta",
      sequence: 2,
    },
  });
  assert.equal(mapped.statusCode, 200, mapped.body);
  const versions = await app.inject({
    url: "/api/admin/system-versions",
    headers: headers(),
  });
  assert.equal(versions.statusCode, 200, versions.body);
  assert.equal(versions.json().items[0].sequence, 2);
  await prisma.event.createMany({
    data: [
      {
        id: "e1",
        deviceId: "d0",
        type: "apply_result",
        ok: 1,
        at: "2025-01-01T00:00:00Z",
        payload: "{}",
      },
      {
        id: "e2",
        deviceId: "d0",
        type: "apply_result",
        ok: 0,
        at: "2025-01-02T00:00:00Z",
        payload: "{}",
      },
      {
        id: "e3",
        deviceId: "d1",
        type: "apply_result",
        ok: null,
        at: "2025-01-03T00:00:00Z",
        payload: "{}",
      },
      {
        id: "e4",
        deviceId: "library",
        type: "apply_result",
        ok: 1,
        at,
        payload: "{}",
      },
    ],
  });
  const response = await app.inject({
    url: "/api/admin/analytics/users?days=0",
    headers: headers(),
  });
  assert.equal(response.statusCode, 200, response.body);
  const data = response.json();
  assert.equal(data.total, 25);
  assert.equal(data.items.length, 20);
  assert.equal(
    data.machines.find((r: { label: string }) => r.label === "iPhone17,2")
      .count,
    20,
  );
  assert.equal(data.success_rate, 0.5);
  assert.equal(
    data.results.find((r: { label: string }) => r.label === "未知").count,
    1,
  );
  assert.equal(
    data.items.find((r: { id: string }) => r.id === "d0").apply_status,
    "失败",
  );
  assert.equal(
    data.systems.find((r: { label: string }) => r.label === "27.3 Beta 2")
      .count,
    1,
  );
  assert.equal(response.body.includes("token_hash"), false);
  assert.equal(response.body.includes("not-exposed"), false);
  const filtered = await app.inject({
    url:
      "/api/admin/analytics/users?days=0&system=" +
      encodeURIComponent("27.3 Beta 2"),
    headers: headers(),
  });
  assert.equal(filtered.json().total, 1);
  assert.equal(
    (
      await app.inject({
        url: "/api/admin/analytics/users?days=0&page=2",
        headers: headers(),
      })
    ).json().items.length,
    5,
  );
  assert.equal(
    (
      await app.inject({
        url:
          "/api/admin/analytics/users?q=" + encodeURIComponent("' OR 1=1 --"),
        headers: headers(),
      })
    ).json().total,
    0,
  );
  assert.equal(
    (await app.inject({ url: "/api/admin/analytics/users" })).statusCode,
    401,
  );
  const recent = await app.inject({
    url: "/api/admin/analytics/users?days=1",
    headers: headers(),
  });
  assert.equal(recent.json().success_rate, null);
});
test("device registration records Build without changing existing v1 response contract", async () => {
  const install = randomUUID();
  const r = await app.inject({
    method: "POST",
    url: "/v1/devices",
    payload: {
      install_id: install,
      ios_version: "27.3",
      ios_build: "TESTBUILD1",
      app_version: "0.9.0（16）",
      app_build: "16",
    },
  });
  assert.equal(r.statusCode, 200, r.body);
  assert.deepEqual(Object.keys(r.json()), ["device_token"]);
  const rows = await app.get(PrismaService).$queryRaw<
    Array<{ ios_build: string; app_build: string }>
  >`SELECT p.ios_build,p.app_build FROM v2_device_profiles p JOIN devices d ON d.id=p.device_id WHERE d.install_id=${install}`;
  assert.equal(rows[0].ios_build, "TESTBUILD1");
  assert.equal(rows[0].app_build, "16");
});

test("binary plist IPA and draft edits are supported without mutating published releases", async () => {
  const bytes = zip({
    "Payload/CarVista.app/Info.plist": Buffer.from(
      "YnBsaXN0MDDVAQIDBAUGBwgJCl8QEkNGQnVuZGxlRXhlY3V0YWJsZV8QEkNGQnVuZGxlSWRlbnRpZmllcl8QGkNGQnVuZGxlU2hvcnRWZXJzaW9uU3RyaW5nXxAPQ0ZCdW5kbGVWZXJzaW9uXxAQTWluaW11bU9TVmVyc2lvblhDYXJWaXN0YV5sb2NhbC5jYXJ2aXN0YVUwLjkuMFIzMFQxNy4wCBMoPVpsf4iXnaAAAAAAAAABAQAAAAAAAAALAAAAAAAAAAAAAAAAAAAApQ==",
      "base64",
    ),
    "Payload/CarVista.app/CarVista": Buffer.from("test binary"),
  });
  const response = await app.inject({
    method: "POST",
    url: "/api/admin/releases",
    ...form(bytes, { notes: "   ", channel: "beta" }),
  });
  assert.equal(response.statusCode, 201, response.body);
  assert.equal(response.json().notes, "");
  const id = response.json().id;
  const changed = await app.inject({
    method: "PATCH",
    url: `/api/admin/releases/${id}`,
    headers: headers(),
    payload: { notes: "更新后的说明", min_build: "25" },
  });
  assert.equal(changed.statusCode, 200, changed.body);
  assert.equal(changed.json().min_build, "25");
  const cleared = await app.inject({
    method: "PATCH",
    url: `/api/admin/releases/${id}`,
    headers: headers(),
    payload: { notes: "   " },
  });
  assert.equal(cleared.statusCode, 200, cleared.body);
  assert.equal(cleared.json().notes, "");

  const invalid = await app.inject({
    method: "PATCH",
    url: `/api/admin/releases/${id}`,
    headers: headers(),
    payload: { min_build: "31" },
  });
  assert.equal(invalid.statusCode, 400);
  await publish(id);
  const current = await app.inject({ url: "/api/app/updates?build=30&version=0.9.0&ios=18.7.1&channel=stable" });
  assert.equal(current.statusCode, 200, current.body);
  assert.equal(current.json().current_release.channel, "beta");
  assert.equal(current.json().update_available, false);
  const mismatch = await app.inject({ url: "/api/app/updates?build=30&version=9.9.9&ios=18.7.1&channel=beta" });
  assert.equal(mismatch.json().current_release, null);
  const blocked = await app.inject({
    method: "PATCH",
    url: `/api/admin/releases/${id}`,
    headers: headers(),
    payload: { notes: "不能直接修改已发布版本" },
  });
  assert.equal(blocked.statusCode, 409);
});

test("car wallpaper pair scopes H5 and iOS, validates dual intake and expires", async () => {
  const createPair = async () => (await app.inject({ method: "POST", url: "/v1/car-wallpaper/pair" })).json();
  const register = async () => (await app.inject({
    method: "POST", url: "/v1/devices", payload: { install_id: randomUUID() },
  })).json().device_token;
  const png = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=", "base64");
  const post = (url: string, token: string | undefined, modes: string[], session = "a".repeat(64)) => {
    const boundary = "boundaryCarVistaTest";
    const payload = Buffer.concat([
      ...modes.flatMap(mode => [Buffer.from(`--${boundary}\r\nContent-Disposition: form-data; name="${mode}"; filename="test.png"\r\nContent-Type: image/png\r\n\r\n`), png, Buffer.from("\r\n")]),
      Buffer.from(`--${boundary}--\r\n`),
    ]);
    return app.inject({
      method: "POST", url, payload, headers: {
        "content-type": `multipart/form-data; boundary=${boundary}`,
        "x-wallpaper-session": session,
        ...(token ? { authorization: `Bearer ${token}` } : {}),
      },
    });
  };
  const pair = await createPair();
  const another = await createPair();
  const base = `/v1/car-wallpaper/${pair.code}`;
  const qr = (link: string) => new URLSearchParams(new URL(link).hash.slice(1)).get("upload")!;
  const webToken = qr(pair.upload_url);
  const claim = (base: string, source: string, token: string, session: string, deviceToken?: string) =>
    app.inject({ method: "POST", url: `${base}/claim/${source}`, headers: {
      "x-wallpaper-qr": token, "x-wallpaper-session": session,
      ...(deviceToken ? { authorization: `Bearer ${deviceToken}` } : {}),
    } });
  const session = "a".repeat(64);
  const secondSession = "b".repeat(64);
  const read = (url: string, token: string, method: "GET" | "DELETE" = "GET") =>
    app.inject({ method, url, headers: { authorization: `Bearer ${token}` } });
  assert.equal((await read(`${base}/inbox`, webToken)).statusCode, 403);
  assert.equal((await read(`${base}/inbox`, another.receive_token)).statusCode, 403);
  assert.equal((await post(`${base}/upload/web`, webToken, ["light"])).statusCode, 403);
  const competing = await Promise.all([
    claim(base, "web", webToken, session),
    claim(base, "web", webToken, secondSession),
  ]);
  assert.deepEqual(competing.map(response => response.statusCode).sort(), [201, 409]);
  const winner = competing[0].statusCode === 201 ? session : secondSession;
  const loser = winner === session ? secondSession : session;
  assert.equal((await read(`${base}/inbox`, pair.receive_token)).json().claimed, true);
  assert.equal((await claim(base, "web", "", winner)).statusCode, 201);
  assert.equal((await post(`${base}/upload/web`, webToken, ["single"], loser)).statusCode, 409);
  assert.equal((await post(`${base}/upload/web`, webToken, ["light"], winner)).statusCode, 400);
  const double = await post(`${base}/upload/web`, webToken, ["light", "dark"], winner);
  assert.equal(double.statusCode, 201, double.body);
  const remote = await read(`${base}/inbox`, pair.receive_token);
  assert.deepEqual(remote.json().images.map((image: { mode: string }) => image.mode), ["light", "dark"]);
  assert.equal((await read(`${base}/inbox/light`, pair.receive_token)).headers["content-type"], "image/jpeg");
  const first = await register();
  const second = await register();
  const ios = `/v1/car-wallpaper/${another.code}/upload/ios`;
  assert.equal((await post(ios, undefined, ["single"])).statusCode, 401);
  assert.equal((await post(ios, first, ["single"])).statusCode, 403);
  assert.equal((await claim(`/v1/car-wallpaper/${another.code}`, "ios", qr(another.upload_url), session, first)).statusCode, 201);
  assert.equal((await claim(`/v1/car-wallpaper/${another.code}`, "web", qr(another.upload_url), secondSession)).statusCode, 409);
  const sent = await post(ios, first, ["single"]);
  assert.equal(sent.statusCode, 201, sent.body);
  assert.equal((await post(ios, second, ["single"])).statusCode, 409);
  assert.deepEqual((await post(ios, first, ["single"])).json(), sent.json());
  await app.get(PrismaService).$executeRaw`UPDATE v2_car_wallpaper_pairs SET expires=1 WHERE code=${another.code}`;
  assert.equal((await read(`/v1/car-wallpaper/${another.code}/inbox`, another.receive_token)).statusCode, 404);
  assert.equal((await read(`${base}/inbox`, pair.receive_token, "DELETE")).statusCode, 200);
  assert.equal((await read(`${base}/inbox/light`, pair.receive_token)).statusCode, 404);
});

test("finished car wallpaper sync delivers both images once and records the receipt", async () => {
  const { default: sharp } = await import("sharp");
  const sync = "/v1/car-wallpaper/sync";
  const call = (method: "GET" | "POST", url: string, token?: string) =>
    app.inject({ method, url, headers: token ? { authorization: `Bearer ${token}` } : {} });
  const register = async () => (await app.inject({
    method: "POST", url: "/v1/devices", payload: { install_id: randomUUID() },
  })).json().device_token as string;
  const owner = await register();
  const stranger = await register();
  const car = (await call("POST", `${sync}/cars`)).json();
  const works = `${sync}/cars/${car.id}/works`;
  assert.equal((await call("GET", works, car.token)).statusCode, 409);
  assert.equal((await call("POST", `${sync}/bind/${car.code}`, owner)).json().id, car.id);
  assert.equal((await call("POST", `${sync}/bind/${car.code}`, stranger)).statusCode, 404);

  const id = randomUUID();
  const url = `${works}/${id}`;
  const image = await sharp({ create: {
    width: 6008, height: 934, channels: 3, background: "#123456",
  } }).png().toBuffer();
  const upload = (token: string, modes: string[]) => app.inject({
    method: "POST", url,
    headers: { authorization: `Bearer ${token}`, "content-type": "multipart/form-data; boundary=SyncTest" },
    payload: Buffer.concat([
      ...modes.flatMap(mode => [
        Buffer.from(`--SyncTest\r\nContent-Disposition: form-data; name="${mode}"; filename="wall.png"\r\nContent-Type: image/png\r\n\r\n`),
        image, Buffer.from("\r\n"),
      ]),
      Buffer.from("--SyncTest--\r\n"),
    ]),
  });
  assert.equal((await upload(stranger, ["light", "dark"])).statusCode, 403);
  assert.equal((await upload(owner, ["light"])).statusCode, 400);
  assert.equal((await upload(owner, ["light", "dark"])).json().state, "pending");
  assert.equal((await upload(owner, ["light", "dark"])).json().state, "pending");
  assert.equal((await call("GET", works, owner)).statusCode, 403);
  const { items } = (await call("GET", works, car.token)).json();
  assert.equal(items.length, 1);
  assert.deepEqual(items[0].images.map((entry: { mode: string }) => entry.mode), ["light", "dark"]);
  for (const mode of ["light", "dark"]) {
    const response = await call("GET", `${url}/images/${mode}`, car.token);
    assert.equal(response.statusCode, 200);
    assert.equal((await sharp(response.rawPayload).metadata()).width, 6008);
  }
  assert.equal((await call("POST", `${url}/receipt`, car.token)).json().state, "saved");
  assert.equal((await call("POST", `${url}/receipt`, car.token)).json().state, "saved");
  assert.equal((await call("GET", `${url}/status`, owner)).json().state, "saved");
  assert.deepEqual((await call("GET", works, car.token)).json().items, []);
});

test("car gallery publishes valid images and serves thumbnails from the configured folder", async () => {
  const { default: sharp } = await import("sharp");
  const galleryDir = mkdtempSync(path.join(dataDir, "published-wallpapers-"));
  const previous = process.env.CARVISTA_CAR_WALLPAPER_DIR;
  process.env.CARVISTA_CAR_WALLPAPER_DIR = galleryDir;
  try {
    await sharp({ create: { width: 1000, height: 200, channels: 3, background: "#123456" } })
      .png().toFile(path.join(galleryDir, "海岸.png"));
    writeFileSync(path.join(galleryDir, "old.kzb"), "legacy file");
    writeFileSync(path.join(galleryDir, "broken.jpg"), "invalid image");
    const response = await app.inject({ method: "GET", url: "/v1/car-wallpaper/gallery" });
    assert.equal(response.statusCode, 200);
    const { items } = response.json();
    assert.equal(items.length, 1);
    assert.equal(items[0].title, "海岸");
    for (const [url, width] of [[items[0].preview_url, 640], [items[0].original_url, 1000]] as const) {
      const media = await app.inject({ method: "GET", url: new URL(url).pathname });
      assert.equal(media.statusCode, 200);
      assert.equal((await sharp(media.rawPayload).metadata()).width, width);
    }
  } finally {
    if (previous === undefined) delete process.env.CARVISTA_CAR_WALLPAPER_DIR;
    else process.env.CARVISTA_CAR_WALLPAPER_DIR = previous;
  }
});
