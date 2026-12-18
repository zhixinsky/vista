import { Module } from "@nestjs/common";
import { AuthModule } from "../auth/auth.module";
import { SettingsAdminController } from "./settings-admin.controller";
import { SettingsAdminService } from "./settings-admin.service";

@Module({
  imports: [AuthModule],
  controllers: [SettingsAdminController],
  providers: [SettingsAdminService],
})
export class SettingsAdminModule {}
