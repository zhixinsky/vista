import assert from "node:assert/strict";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import test from "node:test";
import type { NestFastifyApplication } from "@nestjs/platform-fastify";
import { createApp } from "../src/app.factory";

process.env.CARVISTA_ADMIN_USER = "admin";
process.env.CARVISTA_ADMIN_PASSWORD = "secret";
process.env.CARVISTA_SESSION_SECRET = "test-secret";
process.env.CARVISTA_DATA = mkdtempSync(path.join(tmpdir(), "carvista-api-"));
process.env.DATABASE_URL = `file:${path.join(process.env.CARVISTA_DATA, "unused.sqlite").replace(/\\/g, "/")}`;
process.env.NODE_ENV = "test";

async function boot(): Promise<NestFastifyApplication> {
  const app = await createApp();
  await app.init();
  return app;
}

test("health stays compatible", async () => {
  const app = await boot();
  const response = await app.inject({ method: "GET", url: "/v1/health" });
  assert.equal(response.statusCode, 200);
  assert.deepEqual(response.json(), { ok: true });
  await app.close();
});

test("admin login uses the env account and a signed cookie", async () => {
  const app = await boot();
  const denied = await app.inject({
    method: "POST",
    url: "/api/admin/login",
    payload: { username: "admin", password: "nope" },
  });
  assert.equal(denied.statusCode, 401);
  assert.equal(denied.json().detail, "账号或密码不正确");

  const missing = await app.inject({ method: "POST", url: "/api/admin/login", payload: {} });
  assert.equal(missing.statusCode, 400);

  const loggedIn = await app.inject({
    method: "POST",
    url: "/api/admin/login",
    payload: { username: "admin", password: "secret" },
  });
  assert.equal(loggedIn.statusCode, 200);
  assert.equal(typeof loggedIn.json().csrf, "string");
  const cookie = loggedIn.headers["set-cookie"];
  assert.ok(cookie);
  const header = Array.isArray(cookie) ? cookie.join("; ") : String(cookie);
  assert.match(header, /carvista_session=/);
  assert.match(header, /HttpOnly/i);

  const session = await app.inject({
    method: "GET",
    url: "/api/admin/session",
    headers: { cookie: header.split(";")[0] },
  });
  assert.equal(session.json().admin, true);
  await app.close();
});

test("logout requires the csrf header", async () => {
  const app = await boot();
  const loggedIn = await app.inject({
    method: "POST",
    url: "/api/admin/login",
    payload: { username: "admin", password: "secret" },
  });
  const cookieHeader = String(loggedIn.headers["set-cookie"]).split(";")[0];
  const rejected = await app.inject({
    method: "POST",
    url: "/api/admin/logout",
    headers: { cookie: cookieHeader },
  });
  assert.equal(rejected.statusCode, 403);
  const cleared = await app.inject({
    method: "POST",
    url: "/api/admin/logout",
    headers: { cookie: cookieHeader, "x-carvista-csrf": loggedIn.json().csrf },
  });
  assert.equal(cleared.statusCode, 200);
  assert.deepEqual(cleared.json(), { ok: true });
  await app.close();
});
