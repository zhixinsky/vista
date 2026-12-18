import { readFile } from "node:fs/promises";
import { Body, Controller, Delete, Get, HttpCode, Inject, Param, Post, Query, Req, Res } from "@nestjs/common";
import type { FastifyReply, FastifyRequest } from "fastify";
import { AuthService } from "../auth/auth.service";
import { paging, RecordsAdminService } from "./records-admin.service";

@Controller("api/admin")
export class RecordsAdminController {
  constructor(
    @Inject(AuthService) private readonly auth: AuthService,
    @Inject(RecordsAdminService) private readonly records: RecordsAdminService,
  ) {}

  @Get("shares")
  shares(@Req() request: FastifyRequest, @Query("page") page?: string, @Query("page_size") pageSize?: string, @Query("sort") sort?: string) {
    this.auth.require(request);
    const pagingQuery = paging(page, pageSize);
    return this.records.shares(pagingQuery.page, pagingQuery.pageSize, sort);
  }

  @Get("shares/:shareId/comments")
  comments(@Req() request: FastifyRequest, @Param("shareId") shareId: string, @Query("page") page?: string, @Query("page_size") pageSize?: string) {
    this.auth.require(request);
    const p = paging(page, pageSize);
    return this.records.shareComments(shareId, p.page, p.pageSize);
  }

  @Delete("shares/:shareId/comments/:commentId")
  deleteComment(@Req() request: FastifyRequest, @Param("shareId") shareId: string, @Param("commentId") commentId: string) {
    this.auth.checkCsrf(request);
    return this.records.deleteShareComment(shareId, commentId);
  }

  @Post("shares/:shareId/pin")
  @HttpCode(200)
  pin(@Req() request: FastifyRequest, @Param("shareId") shareId: string, @Body() body: { pinned?: unknown }) {
    this.auth.checkCsrf(request);
    return this.records.pinShare(shareId, body?.pinned);
  }

  @Post("shares/:shareId/publish")
  @HttpCode(200)
  publish(@Req() request: FastifyRequest, @Param("shareId") shareId: string, @Body() body: { published?: unknown }) {
    this.auth.checkCsrf(request);
    return this.records.publishShare(shareId, body?.published);
  }

  @Post("shares/:shareId/edit")
  @HttpCode(200)
  edit(
    @Req() request: FastifyRequest,
    @Param("shareId") shareId: string,
    @Body() body: { title?: unknown; description?: unknown; likes?: unknown },
  ) {
    this.auth.checkCsrf(request);
    return this.records.editShare(shareId, body ?? {});
  }

  @Post("shares/:shareId/likes")
  @HttpCode(200)
  likes(@Req() request: FastifyRequest, @Param("shareId") shareId: string, @Body() body: { likes?: unknown }) {
    this.auth.checkCsrf(request);
    return this.records.setLikes(shareId, body?.likes);
  }

  @Post("shares/:shareId/title")
  @HttpCode(200)
  title(@Req() request: FastifyRequest, @Param("shareId") shareId: string, @Body() body: { title?: unknown }) {
    this.auth.checkCsrf(request);
    return this.records.setTitle(shareId, body?.title);
  }

  @Delete("shares/:shareId")
  remove(@Req() request: FastifyRequest, @Param("shareId") shareId: string) {
    this.auth.checkCsrf(request);
    return this.records.deleteShare(shareId);
  }

  @Get("shares/:shareId/preview")
  preview(@Req() request: FastifyRequest, @Param("shareId") shareId: string, @Res() reply: FastifyReply) {
    return this.sendShare(request, shareId, "preview", false, reply);
  }

  @Get("shares/:shareId/original")
  original(
    @Req() request: FastifyRequest,
    @Param("shareId") shareId: string,
    @Query("download") download: string | undefined,
    @Res() reply: FastifyReply,
  ) {
    return this.sendShare(request, shareId, "original", download === "1" || download === "true", reply);
  }

  @Get("users")
  users(@Req() request: FastifyRequest, @Query("page") page?: string, @Query("page_size") pageSize?: string) {
    this.auth.require(request);
    const pagingQuery = paging(page, pageSize);
    return this.records.users(pagingQuery.page, pagingQuery.pageSize);
  }

  @Get("users/:deviceId/works")
  userWorks(
    @Req() request: FastifyRequest,
    @Param("deviceId") deviceId: string,
    @Query("page") page?: string,
    @Query("page_size") pageSize?: string,
  ) {
    this.auth.require(request);
    const pagingQuery = paging(page, pageSize);
    return this.records.userWorks(deviceId, pagingQuery.page, pagingQuery.pageSize);
  }

  @Get("users/:deviceId/reports/:reportId")
  userReport(@Req() request: FastifyRequest, @Param("deviceId") deviceId: string, @Param("reportId") reportId: string) {
    this.auth.require(request);
    return this.records.report(deviceId, reportId);
  }

  @Get("users/:deviceId/reports")
  userReports(
    @Req() request: FastifyRequest,
    @Param("deviceId") deviceId: string,
    @Query("page") page?: string,
    @Query("page_size") pageSize?: string,
  ) {
    this.auth.require(request);
    const pagingQuery = paging(page, pageSize);
    return this.records.userReports(deviceId, pagingQuery.page, pagingQuery.pageSize);
  }

  @Get("users/:deviceId/events")
  userEvents(
    @Req() request: FastifyRequest,
    @Param("deviceId") deviceId: string,
    @Query("page") page?: string,
    @Query("page_size") pageSize?: string,
    @Query("type") type?: string,
    @Query("ok") ok?: string,
  ) {
    this.auth.require(request);
    const pagingQuery = paging(page, pageSize);
    return this.records.userEvents(deviceId, pagingQuery.page, pagingQuery.pageSize, type, ok);
  }

  @Get("users/:deviceId/shares")
  userShares(
    @Req() request: FastifyRequest,
    @Param("deviceId") deviceId: string,
    @Query("page") page?: string,
    @Query("page_size") pageSize?: string,
  ) {
    this.auth.require(request);
    const pagingQuery = paging(page, pageSize);
    return this.records.userShares(deviceId, pagingQuery.page, pagingQuery.pageSize);
  }

  @Get("users/:deviceId/likes")
  userLikes(
    @Req() request: FastifyRequest,
    @Param("deviceId") deviceId: string,
    @Query("page") page?: string,
    @Query("page_size") pageSize?: string,
  ) {
    this.auth.require(request);
    const pagingQuery = paging(page, pageSize);
    return this.records.userLikes(deviceId, pagingQuery.page, pagingQuery.pageSize);
  }

  @Get("users/:deviceId")
  user(@Req() request: FastifyRequest, @Param("deviceId") deviceId: string) {
    this.auth.require(request);
    return this.records.user(deviceId);
  }

  @Get("works")
  works(@Req() request: FastifyRequest, @Query("page") page?: string, @Query("page_size") pageSize?: string, @Query("author") author?: string, @Query("date_from") dateFrom?: string, @Query("date_to") dateTo?: string) {
    this.auth.require(request);
    const pagingQuery = paging(page, pageSize);
    return this.records.works(pagingQuery.page, pagingQuery.pageSize, author, dateFrom, dateTo);
  }

  @Get("works/:workId/preview")
  async workPreview(@Req() request: FastifyRequest, @Param("workId") workId: string, @Res() reply: FastifyReply) {
    this.auth.require(request);
    const found = await this.records.workMedia(workId, "preview");
    reply.header("content-type", found.type).send(await readFile(found.file));
  }

  @Get("works/:workId/original")
  async workOriginal(
    @Req() request: FastifyRequest,
    @Param("workId") workId: string,
    @Query("inline") inline: string | undefined,
    @Res() reply: FastifyReply,
  ) {
    this.auth.require(request);
    const found = await this.records.workMedia(workId, "original");
    reply.header("content-type", found.type);
    if (inline !== "1") reply.header("content-disposition", `attachment; filename="${found.filename}"`);
    reply.send(await readFile(found.file));
  }

  private async sendShare(
    request: FastifyRequest,
    shareId: string,
    kind: "preview" | "original",
    download: boolean,
    reply: FastifyReply,
  ) {
    this.auth.require(request);
    const found = await this.records.shareMedia(shareId, kind);
    reply.header("content-type", found.type);
    if (download) reply.header("content-disposition", `attachment; filename="carvista-${shareId}${found.suffix}"`);
    reply.send(await readFile(found.file));
  }
}
