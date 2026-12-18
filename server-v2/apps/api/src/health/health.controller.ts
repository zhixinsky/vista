import { Controller, Get } from "@nestjs/common";
import type { HealthResponse } from "@carvista/contracts";

@Controller()
export class HealthController {
  @Get("v1/health")
  health(): HealthResponse {
    return { ok: true };
  }
}
