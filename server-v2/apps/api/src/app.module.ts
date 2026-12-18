import { ExtensionsModule } from "./extensions/extensions.module";
import { ReleasesModule } from "./releases/releases.module";
import { AnalyticsModule } from "./analytics/analytics.module";
import { Module } from "@nestjs/common";
import { DiagnosticsAdminModule } from "./admin/diagnostics-admin.module";
import { GalleryAdminModule } from "./admin/gallery-admin.module";
import { RecordsAdminModule } from "./admin/records-admin.module";
import { SettingsAdminModule } from "./admin/settings-admin.module";
import { AuthModule } from "./auth/auth.module";
import { HealthController } from "./health/health.controller";
import { PrismaModule } from "./prisma/prisma.module";
import { V1Module } from "./v1/v1.module";

@Module({
  imports: [PrismaModule, ExtensionsModule, ReleasesModule, AnalyticsModule, AuthModule, V1Module, GalleryAdminModule, RecordsAdminModule, DiagnosticsAdminModule, SettingsAdminModule],
  controllers: [HealthController],
})
export class AppModule {}
