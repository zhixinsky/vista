import { Module } from "@nestjs/common";
import { AuthModule } from "../auth/auth.module";
import { RecordsAdminController } from "./records-admin.controller";
import { RecordsAdminService } from "./records-admin.service";

@Module({
  imports: [AuthModule],
  controllers: [RecordsAdminController],
  providers: [RecordsAdminService],
})
export class RecordsAdminModule {}
