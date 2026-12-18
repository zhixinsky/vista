import { Controller, Delete, Get, Inject, Param, Query, Req } from "@nestjs/common";
import type { FastifyRequest } from "fastify";
import { AuthService } from "../auth/auth.service";
import { paging } from "./records-admin.service";
import { DiagnosticsAdminService } from "./diagnostics-admin.service";

@Controller("api/admin")
export class DiagnosticsAdminController {
  constructor(
    @Inject(AuthService) private readonly auth: AuthService,
    @Inject(DiagnosticsAdminService) private readonly diagnostics: DiagnosticsAdminService,
  ) {}

  @Get("overview")
  overview(@Req() request: FastifyRequest) {
    this.auth.require(request);
    return this.diagnostics.overview();
  }

  @Get("diagnostics/groups")
  groups(@Req() request: FastifyRequest) {
    this.auth.require(request);
    return this.diagnostics.groups();
  }

  @Delete("diagnostics/failures")
  clearFailures(@Req() request: FastifyRequest) {
    this.auth.checkCsrf(request);
    return this.diagnostics.clearFailures();
  }

  @Delete("reports")
  clearReports(@Req() request: FastifyRequest) {
    this.auth.checkCsrf(request);
    return this.diagnostics.clearReports();
  }

  @Get("diagnostics/failures")
  failures(@Req() request: FastifyRequest, @Query("page") page?: string, @Query("page_size") pageSize?: string) {
    this.auth.require(request);
    const pagingQuery = paging(page, pageSize);
    return this.diagnostics.failures(pagingQuery.page, pagingQuery.pageSize);
  }

  @Get("reports/:reportId")
  report(@Req() request: FastifyRequest, @Param("reportId") reportId: string) {
    this.auth.require(request);
    return this.diagnostics.report(reportId);
  }

  @Get("reports")
  reports(@Req() request: FastifyRequest, @Query("page") page?: string, @Query("page_size") pageSize?: string) {
    this.auth.require(request);
    const pagingQuery = paging(page, pageSize);
    return this.diagnostics.reports(pagingQuery.page, pagingQuery.pageSize);
  }
}
