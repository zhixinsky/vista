import { readFile } from "node:fs/promises";
import { Body, Controller, Delete, Get, HttpCode, Inject, Param, Patch, Post, Query, Req, Res } from "@nestjs/common";
import type { FastifyReply, FastifyRequest } from "fastify";
import { AuthService } from "../auth/auth.service";
import { GalleryAdminService } from "./gallery-admin.service";

@Controller("api/admin")
export class GalleryAdminController {
  constructor(
    @Inject(AuthService) private readonly auth: AuthService,
    @Inject(GalleryAdminService) private readonly gallery: GalleryAdminService,
  ) {}

  @Get("categories")
  categories(@Req() request: FastifyRequest) {
    this.auth.require(request);
    return this.gallery.categories();
  }

  @Post("categories/reorder")
  @HttpCode(200)
  reorderCategories(@Req() request: FastifyRequest, @Body() body: { parent_id?: unknown; ids?: unknown }) {
    this.auth.checkCsrf(request);
    return this.gallery.reorderCategories(body ?? {});
  }

  @Post("assets/reorder")
  @HttpCode(200)
  reorderAssets(@Req() request: FastifyRequest, @Body() body: { collection?: unknown; ids?: unknown }) {
    this.auth.checkCsrf(request);
    return this.gallery.reorderAssets(body ?? {});
  }

  @Post("categories")
  @HttpCode(200)
  addCategory(@Req() request: FastifyRequest, @Body() body: { title?: unknown; hidden?: unknown; published?: unknown; parent_id?: unknown }) {
    this.auth.checkCsrf(request);
    return this.gallery.addCategory(body ?? {});
  }

  @Patch("categories/:categoryId")
  editCategory(
    @Req() request: FastifyRequest,
    @Param("categoryId") categoryId: string,
    @Body() body: { title?: unknown; sort_order?: unknown; hidden?: unknown; published?: unknown },
  ) {
    this.auth.checkCsrf(request);
    return this.gallery.editCategory(categoryId, body ?? {});
  }

  @Patch("categories/:categoryId/name")
  renameCategory(@Req() request: FastifyRequest, @Param("categoryId") categoryId: string, @Body() body: { title?: unknown }) {
    this.auth.checkCsrf(request);
    return this.gallery.renameCategory(categoryId, body?.title);
  }

  @Delete("categories/:categoryId")
  deleteCategory(@Req() request: FastifyRequest, @Param("categoryId") categoryId: string) {
    this.auth.checkCsrf(request);
    return this.gallery.deleteCategory(categoryId);
  }

  @Get("assets")
  assets(@Req() request: FastifyRequest, @Query("collection") collection = "builtin") {
    this.auth.require(request);
    return this.gallery.list(collection);
  }

  @Post("assets/batch")
  @HttpCode(200)
  batch(@Req() request: FastifyRequest) {
    this.auth.checkCsrf(request);
    return this.gallery.batch(request);
  }

  @Post("assets")
  @HttpCode(200)
  create(@Req() request: FastifyRequest) {
    this.auth.checkCsrf(request);
    return this.gallery.create(request);
  }

  @Get("assets/:assetId/preview")
  async preview(@Req() request: FastifyRequest, @Param("assetId") assetId: string, @Res() reply: FastifyReply) {
    this.auth.require(request);
    const found = await this.gallery.media(assetId, "preview");
    reply.header("content-type", found.type).send(await readFile(found.file));
  }

  @Get("assets/:assetId/original")
  async original(@Req() request: FastifyRequest, @Param("assetId") assetId: string, @Res() reply: FastifyReply) {
    this.auth.require(request);
    const found = await this.gallery.media(assetId, "original");
    reply.header("content-type", found.type).send(await readFile(found.file));
  }

  @Patch("assets/:assetId")
  update(
    @Req() request: FastifyRequest,
    @Param("assetId") assetId: string,
    @Body() body: { title?: unknown; published?: unknown },
  ) {
    this.auth.checkCsrf(request);
    return this.gallery.update(assetId, body ?? {});
  }

  @Post("assets/:assetId/edit")
  @HttpCode(200)
  edit(@Req() request: FastifyRequest, @Param("assetId") assetId: string) {
    this.auth.checkCsrf(request);
    return this.gallery.edit(assetId, request);
  }

  @Post("assets/:assetId/replace")
  @HttpCode(200)
  replace(@Req() request: FastifyRequest, @Param("assetId") assetId: string) {
    this.auth.checkCsrf(request);
    return this.gallery.replace(assetId, request);
  }

  @Post("assets/:assetId/move")
  @HttpCode(200)
  move(@Req() request: FastifyRequest, @Param("assetId") assetId: string, @Body() body: { direction?: unknown }) {
    this.auth.checkCsrf(request);
    return this.gallery.move(assetId, body?.direction);
  }

  @Delete("assets/:assetId")
  remove(@Req() request: FastifyRequest, @Param("assetId") assetId: string) {
    this.auth.checkCsrf(request);
    return this.gallery.remove(assetId);
  }
}
