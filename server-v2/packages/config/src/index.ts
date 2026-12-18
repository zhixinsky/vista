export type AppConfig = {
  adminUser: string;
  adminPassword: string;
  sessionSecret: string;
  publicUrl: string;
  dataDir: string;
  databaseUrl: string;
  port: number;
  webOrigin: string;
};

export function loadConfig(env: NodeJS.ProcessEnv = process.env): AppConfig {
  const adminPassword = env.CARVISTA_ADMIN_PASSWORD?.trim() ?? "";
  const sessionSecret = env.CARVISTA_SESSION_SECRET?.trim() ?? "";
  if (!adminPassword || !sessionSecret) {
    throw new Error("需要 CARVISTA_SESSION_SECRET 和 CARVISTA_ADMIN_PASSWORD");
  }
  const port = Number(env.PORT ?? 8787);
  if (!Number.isInteger(port) || port < 1) {
    throw new Error("PORT 无效");
  }
  return {
    adminUser: env.CARVISTA_ADMIN_USER?.trim() || "admin",
    adminPassword,
    sessionSecret,
    publicUrl: (env.CARVISTA_PUBLIC_URL?.trim() || "https://carplayv2.dokor.cn").replace(/\/$/, ""),
    dataDir: env.CARVISTA_DATA?.trim() || "/data",
    databaseUrl: env.DATABASE_URL?.trim() || "file:/data/carvista.sqlite",
    port,
    webOrigin: env.WEB_ORIGIN?.trim() || env.CARVISTA_PUBLIC_URL?.trim().replace(/\/$/, "") || "https://carplayv2.dokor.cn",
  };
}
