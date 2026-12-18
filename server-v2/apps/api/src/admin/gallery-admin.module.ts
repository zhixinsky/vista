import { Module } from "@nestjs/common";
import { AuthModule } from "../auth/auth.module";
import { GalleryAdminController } from "./gallery-admin.controller";
import { GalleryAdminService } from "./gallery-admin.service";

@Module({
  imports: [AuthModule],
  controllers: [GalleryAdminController],
  providers: [GalleryAdminService],
  exports: [GalleryAdminService],
})
export class GalleryAdminModule {}
