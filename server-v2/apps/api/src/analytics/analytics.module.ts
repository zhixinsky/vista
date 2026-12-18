import {
  Module,
  Controller,
  Get,
  Put,
  Post,
  Body,
  Query,
  Req,
  Inject,
  HttpException,
} from "@nestjs/common";
import type { FastifyRequest } from "fastify";
import { AuthModule } from "../auth/auth.module";
import { AuthService } from "../auth/auth.service";
import { readForm } from "../common/form";
import { AnalyticsService } from "./analytics.service";
@Controller("api/admin")
class AnalyticsController {
  constructor(
    @Inject(AuthService) private readonly auth: AuthService,
    @Inject(AnalyticsService) private readonly analytics: AnalyticsService,
  ) {}
  @Get("analytics/users") users(
    @Req() req: FastifyRequest,
    @Query() query: Record<string, string>,
  ) {
    this.auth.require(req);
    return this.analytics.users(query);
  }
  @Get("system-versions") versions(@Req() req: FastifyRequest) {
    this.auth.require(req);
    return this.analytics.versions();
  }
  @Put("system-versions") save(
    @Req() req: FastifyRequest,
    @Body() body: Record<string, unknown>,
  ) {
    this.auth.checkCsrf(req);
    return this.analytics.saveVersion(body || {});
  }
  @Post("system-versions/import")
  async importVersions(@Req() req: FastifyRequest) {
    this.auth.checkCsrf(req);
    const { files } = await readForm(req);
    const file = files.file;
    if (!file) throw new HttpException("请选择要导入的 Excel 文件", 400);
    if (!/\.xlsx$/i.test(file.filename))
      throw new HttpException("请上传 .xlsx 格式的 Excel 文件", 400);
    return this.analytics.importVersions(file.data);
  }
}
@Module({
  imports: [AuthModule],
  providers: [AnalyticsService],
  controllers: [AnalyticsController],
})
export class AnalyticsModule {}
