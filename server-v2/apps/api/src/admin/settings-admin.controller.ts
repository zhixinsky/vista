import { Body, Controller, Delete, Get, HttpCode, Inject, Post, Req } from "@nestjs/common";
import type { FastifyRequest } from "fastify";
import { AuthService } from "../auth/auth.service";
import { SettingsAdminService } from "./settings-admin.service";

@Controller("api/admin")
export class SettingsAdminController {
  constructor(
    @Inject(AuthService) private readonly auth: AuthService,
    @Inject(SettingsAdminService) private readonly settings: SettingsAdminService,
  ) {}

  @Get("settings/default-wallpapers")
  restoreConfig(@Req() request: FastifyRequest) {
    this.auth.require(request);
    return this.settings.restoreConfig();
  }

  @Post("settings/default-wallpapers")
  @HttpCode(200)
  saveRestoreConfig(@Req() request: FastifyRequest, @Body() body: { groups?: unknown }) {
    this.auth.checkCsrf(request);
    return this.settings.saveRestoreConfig(body?.groups);
  }

  @Get("settings/prune")
  preview(@Req() request: FastifyRequest) {
    this.auth.require(request);
    return this.settings.preview();
  }

  @Get("settings/support-qr")
  supportQr(@Req() request: FastifyRequest) {
    this.auth.require(request);
    return this.settings.supportQr();
  }

  @Post("settings/support-qr")
  @HttpCode(200)
  saveSupportQr(@Req() request: FastifyRequest) {
    this.auth.checkCsrf(request);
    return this.settings.saveSupportQr(request);
  }

  @Delete("settings/support-qr")
  removeSupportQr(@Req() request: FastifyRequest) {
    this.auth.checkCsrf(request);
    return this.settings.removeSupportQr();
  }

  @Post("settings/prune")
  @HttpCode(200)
  prune(@Req() request: FastifyRequest, @Body() body: { confirm?: unknown }) {
    this.auth.checkCsrf(request);
    return this.settings.prune(body?.confirm);
  }
}
