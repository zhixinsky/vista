import { Module } from "@nestjs/common";
import { AuthModule } from "../auth/auth.module";
import { DiagnosticsAdminController } from "./diagnostics-admin.controller";
import { DiagnosticsAdminService } from "./diagnostics-admin.service";

@Module({
  imports: [AuthModule],
  controllers: [DiagnosticsAdminController],
  providers: [DiagnosticsAdminService],
})
export class DiagnosticsAdminModule {}
