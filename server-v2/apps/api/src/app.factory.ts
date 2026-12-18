import { Readable } from "node:stream";
import { NestFactory } from "@nestjs/core";
import { FastifyAdapter, NestFastifyApplication } from "@nestjs/platform-fastify";
import cookie from "@fastify/cookie";
import multipart from "@fastify/multipart";
import { loadConfig } from "@carvista/config";
import fastify, { type FastifyRequest } from "fastify";
import { AppModule } from "./app.module";
import { ApiExceptionFilter } from "./common/api-exception.filter";

export async function createApp(): Promise<NestFastifyApplication> {
  const config = loadConfig();
  const instance = fastify({ logger: false, bodyLimit: 2_000_000 });
  instance.addHook("preParsing", async (request: FastifyRequest, _reply, payload) => {
    const url = request.url.split("?")[0];
    if (request.method !== "POST" || url !== "/v1/reports" || !payload) return payload;
    const chunks: Buffer[] = [];
    for await (const chunk of payload) chunks.push(typeof chunk === "string" ? Buffer.from(chunk) : chunk);
    const raw = Buffer.concat(chunks);
    (request as { rawBody?: Buffer }).rawBody = raw;
    return Readable.from(raw);
  });
  const app = await NestFactory.create<NestFastifyApplication>(
    AppModule,
    new FastifyAdapter(instance),
    { logger: ["error", "warn", "log"] },
  );
  await app.register(cookie, { secret: config.sessionSecret });
  await app.register(multipart, { limits: { fileSize: 45 * 1024 * 1024, files: 50, fields: 80 } });
  app.useGlobalFilters(new ApiExceptionFilter());
  app.enableCors({
    origin: config.webOrigin,
    credentials: true,
  });
  return app;
}
