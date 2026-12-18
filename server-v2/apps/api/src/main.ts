import "reflect-metadata";
import { Logger } from "@nestjs/common";
import { loadConfig } from "@carvista/config";
import { createApp } from "./app.factory";

async function main(): Promise<void> {
  const config = loadConfig();
  const app = await createApp();
  await app.listen(config.port, "0.0.0.0");
  Logger.log(`CarVista API listening on ${config.port}`, "Bootstrap");
}

void main();
