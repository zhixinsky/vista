import { existsSync } from "node:fs";
import path from "node:path";
import { loadConfig } from "@carvista/config";

export const SUPPORT_QR_URL = "/v1/app-config/support-qr";

export function supportQrFile(): string {
  return path.join(loadConfig().dataDir, "app-config", "support-qr.png");
}

export function supportQrUrl(): string | null {
  return existsSync(supportQrFile()) ? SUPPORT_QR_URL : null;
}
