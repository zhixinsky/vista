import {
  Module,
  Controller,
  Get,
  Post,
  Patch,
  Delete,
  Body,
  Param,
  Query,
  Req,
  Res,
  Inject,
  Header,
} from "@nestjs/common";
import type { FastifyReply, FastifyRequest } from "fastify";
import { AuthModule } from "../auth/auth.module";
import { AuthService } from "../auth/auth.service";
import { ReleasesService } from "./releases.service";
@Controller("api")
class ReleasesController {
  constructor(
    @Inject(AuthService) private readonly auth: AuthService,
    @Inject(ReleasesService) private readonly releases: ReleasesService,
  ) {}
  @Get("admin/releases") list(@Req() req: FastifyRequest) {
    this.auth.require(req);
    return this.releases.list();
  }
  @Post("admin/releases") upload(@Req() req: FastifyRequest) {
    this.auth.checkCsrf(req);
    return this.releases.upload(req);
  }
  @Post("admin/releases/:id/file") replace(
    @Req() req: FastifyRequest,
    @Param("id") id: string,
  ) {
    this.auth.checkCsrf(req);
    return this.releases.replace(id, req);
  }
  @Delete("admin/releases/:id") remove(
    @Req() req: FastifyRequest,
    @Param("id") id: string,
  ) {
    this.auth.checkCsrf(req);
    return this.releases.remove(id);
  }
  @Patch("admin/releases/:id") status(
    @Req() req: FastifyRequest,
    @Param("id") id: string,
    @Body() body: { status?: unknown; notes?: unknown; min_build?: unknown },
  ) {
    this.auth.checkCsrf(req);
    return body?.status !== undefined
      ? this.releases.status(id, body.status)
      : this.releases.edit(id, body || {});
  }
  @Get("admin/releases/:id/download") adminDownload(
    @Req() req: FastifyRequest,
    @Param("id") id: string,
    @Res() reply: FastifyReply,
  ) {
    this.auth.require(req);
    return this.send(id, false, reply);
  }
  @Get("app/updates") @Header("Cache-Control", "no-store") check(
    @Query() query: Record<string, string>,
  ) {
    return this.releases.check(query);
  }
  @Get("app/releases/:id/download") download(
    @Param("id") id: string,
    @Res() reply: FastifyReply,
  ) {
    return this.send(id, true, reply);
  }
  private async send(id: string, publicOnly: boolean, reply: FastifyReply) {
    const { stream, release } = await this.releases.download(id, publicOnly);
    reply
      .header("Cache-Control", "no-store")
      .header("Content-Type", "application/octet-stream")
      .header("X-Content-Type-Options", "nosniff")
      .header("Content-Length", release.bytes)
      .header(
        "Content-Disposition",
        `attachment; filename="CarVista-${release.version}-${release.build}.ipa"`,
      )
      .send(stream);
  }
}
@Module({
  imports: [AuthModule],
  providers: [ReleasesService],
  controllers: [ReleasesController],
})
export class ReleasesModule {}
