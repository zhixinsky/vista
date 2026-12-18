import { ArgumentsHost, Catch, ExceptionFilter, HttpException, HttpStatus, Logger } from "@nestjs/common";
import { FastifyReply, FastifyRequest } from "fastify";

type FastifyError = { code?: string; statusCode?: number; message?: string };

@Catch()
export class ApiExceptionFilter implements ExceptionFilter {
  private readonly logger = new Logger(ApiExceptionFilter.name);

  catch(exception: unknown, host: ArgumentsHost): void {
    const reply = host.switchToHttp().getResponse<FastifyReply>();
    const request = host.switchToHttp().getRequest<FastifyRequest>();
    const mapped = reportError(request, exception);
    if (mapped) {
      reply.status(mapped.status).send({ detail: mapped.detail });
      return;
    }
    if (exception instanceof HttpException) {
      const status = exception.getStatus();
      const body = exception.getResponse();
      if (body && typeof body === "object" && "detail" in body) {
        reply.status(status).send({ detail: (body as { detail: unknown }).detail });
        return;
      }
      const raw = typeof body === "string" ? body : (body as { message?: string | string[] }).message;
      const detail = Array.isArray(raw) ? raw.join("; ") : raw || exception.message;
      reply.status(status).send({ detail });
      return;
    }
    this.logger.error(exception instanceof Error ? exception.stack : exception);
    reply.status(HttpStatus.INTERNAL_SERVER_ERROR).send({ detail: "服务器内部错误" });
  }
}

function reportError(request: FastifyRequest, exception: unknown): { status: number; detail: string } | null {
  const path = request.url?.split("?")[0] ?? "";
  if (path !== "/v1/reports") return null;
  const error = exception as FastifyError;
  let message = exception instanceof Error ? exception.message : "";
  if (exception instanceof HttpException) {
    const body = exception.getResponse();
    const raw = typeof body === "string" ? body : (body as { message?: string | string[] }).message;
    message = Array.isArray(raw) ? raw.join(" ") : raw || message;
  }
  if (
    error.code === "FST_ERR_CTP_EMPTY_JSON_BODY" ||
    error.code === "FST_ERR_CTP_BODY_TOO_LARGE" ||
    /cannot be empty|body too large|request body is too large/i.test(message)
  ) {
    return { status: 400, detail: "诊断报告过大或为空" };
  }
  if (error.code === "FST_ERR_CTP_INVALID_JSON") {
    return { status: 400, detail: "诊断报告无效" };
  }
  return null;
}
