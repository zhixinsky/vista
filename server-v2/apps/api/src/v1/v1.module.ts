import { GalleryAdminModule } from "../admin/gallery-admin.module";
import { UserSeriesController } from "./user-series.controller";
import { WallpaperCodeService } from "./wallpaper-code.service";
import { CompatibilityService } from "./compatibility.service";
import { Module } from "@nestjs/common";
import { RateLimiter } from "../common/rate-limit";
import { DeviceService } from "./device.service";
import { GalleryService } from "./gallery.service";
import { ShareService } from "./share.service";
import { TelemetryService } from "./telemetry.service";
import { V1Controller } from "./v1.controller";
import { CarWallpaperController } from "./car-wallpaper.controller";

import { CarWallpaperSyncController } from "./car-wallpaper-sync.controller";

import { CarWallpaperGalleryController } from "./car-wallpaper-gallery.controller";

@Module({
  imports: [GalleryAdminModule],
  controllers: [V1Controller, UserSeriesController, CarWallpaperController, CarWallpaperSyncController, CarWallpaperGalleryController],
  providers: [WallpaperCodeService, CompatibilityService, RateLimiter, DeviceService, GalleryService, TelemetryService, ShareService],
})
export class V1Module {}
