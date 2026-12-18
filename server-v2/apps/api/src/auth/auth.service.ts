import { timingSafeEqual } from "node:crypto";
import { HttpException, HttpStatus, Injectable } from "@nestjs/common";
import { randomBytes } from "node:crypto";
import { loadConfig } from "@carvista/config";
import type { FastifyReply, FastifyRequest } from "fastify";

const COOKIE = "carvista_session";
const WINDOW_MS = 600_000;
const LIMIT = 5;

type Session = { admin: true; csrf: string };

@Injectable()
export class AuthService {
  private readonly hits = new Map<string, number[]>();

  login(username: string, password: string, ip: string, reply: FastifyReply): { ok: true; csrf: string } {
    if (this.limited(ip)) {
      throw new HttpException("登录尝试过多，请稍后再试", HttpStatus.TOO_MANY_REQUESTS);
    }
    const config = loadConfig();
    if (!same(username, config.adminUser) || !same(password, config.adminPassword)) {
      throw new HttpException("账号或密码不正确", HttpStatus.UNAUTHORIZED);
    }
    const session: Session = { admin: true, csrf: randomBytes(24).toString("base64url") };
    this.write(reply, session);
    return { ok: true, csrf: session.csrf };
  }

  session(request: FastifyRequest): { admin: boolean; csrf?: string; user?: string } {
    const current = this.read(request);
    if (!current) return { admin: false };
    return { admin: true, csrf: current.csrf, user: loadConfig().adminUser };
  }

  logout(request: FastifyRequest, reply: FastifyReply): { ok: true } {
    const current = this.read(request);
    if (!current) {
      throw new HttpException("未登录", HttpStatus.UNAUTHORIZED);
    }
    const header = request.headers["x-carvista-csrf"];
    const given = Array.isArray(header) ? header[0] : header;
    if (!given || !same(given, current.csrf)) {
      throw new HttpException("页面已过期，请刷新后重试", HttpStatus.FORBIDDEN);
    }
    reply.clearCookie(COOKIE, { path: "/" });
    return { ok: true };
  }

  require(request: FastifyRequest): Session {
    const current = this.read(request);
    if (!current) throw new HttpException("未登录", HttpStatus.UNAUTHORIZED);
    return current;
  }

  checkCsrf(request: FastifyRequest): Session {
    const current = this.require(request);
    const header = request.headers["x-carvista-csrf"];
    const given = Array.isArray(header) ? header[0] : header;
    if (!given || !same(given, current.csrf)) {
      throw new HttpException("页面已过期，请刷新后重试", HttpStatus.FORBIDDEN);
    }
    return current;
  }

  private write(reply: FastifyReply, session: Session): void {
    reply.setCookie(COOKIE, JSON.stringify(session), {
      signed: true,
      httpOnly: true,
      sameSite: "lax",
      path: "/",
      secure: process.env.NODE_ENV === "production",
    });
  }

  private read(request: FastifyRequest): Session | null {
    const raw = request.cookies[COOKIE];
    if (!raw) return null;
    const unsigned = request.unsignCookie(raw);
    if (!unsigned.valid || !unsigned.value) return null;
    try {
      const parsed = JSON.parse(unsigned.value) as Partial<Session>;
      if (parsed.admin !== true || typeof parsed.csrf !== "string" || !parsed.csrf) return null;
      return { admin: true, csrf: parsed.csrf };
    } catch {
      return null;
    }
  }

  private limited(ip: string): boolean {
    const now = Date.now();
    const recent = (this.hits.get(ip) ?? []).filter((item) => now - item < WINDOW_MS);
    if (recent.length >= LIMIT) {
      this.hits.set(ip, recent);
      return true;
    }
    recent.push(now);
    this.hits.set(ip, recent);
    return false;
  }
}

function same(left: string, right: string): boolean {
  const a = Buffer.from(left);
  const b = Buffer.from(right);
  if (a.length !== b.length) return false;
  return timingSafeEqual(a, b);
}
