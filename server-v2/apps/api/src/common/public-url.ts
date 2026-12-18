import type { FastifyRequest } from "fastify";

export function publicBase(request: FastifyRequest): string {
  const configured = process.env.CARVISTA_PUBLIC_URL?.trim().replace(/\/$/, "") ?? "";
  if (configured) return securePublicUrl(configured);
  const forwardedProto = header(request, "x-forwarded-proto");
  const proto = (forwardedProto || request.protocol || "https").split(",")[0].trim();
  const forwardedHost = header(request, "x-forwarded-host");
  const host = (forwardedHost || header(request, "host")).split(",")[0].trim();
  const name = host.split(":")[0].replaceAll("[", "").replaceAll("]", "").toLowerCase();
  if (name && name !== "127.0.0.1" && name !== "localhost" && name !== "::1") {
    return securePublicUrl(`${proto}://${host}`);
  }
  return "https://carplayv2.dokor.cn";
}

export function clientIp(request: FastifyRequest): string {
  const forwarded = header(request, "x-forwarded-for");
  if (forwarded.trim()) return forwarded.split(",")[0].trim();
  return request.ip || "unknown";
}

function header(request: FastifyRequest, name: string): string {
  const value = request.headers[name];
  if (Array.isArray(value)) return value[0] ?? "";
  return value ?? "";
}

function securePublicUrl(url: string): string {
  if (url.startsWith("http://") && url.toLowerCase().includes("dokor.cn")) {
    return `https://${url.slice("http://".length)}`;
  }
  return url;
}
