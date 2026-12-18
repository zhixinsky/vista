const { spawnSync } = require("node:child_process");
const fs = require("node:fs");
const path = require("node:path");

process.env.DATABASE_URL ||= "file:C:/Users/sinos/AppData/Local/Temp/carvista-prisma-generate.sqlite";
process.env.PRISMA_ENGINES_MIRROR ||= "https://registry.npmmirror.com/-/binary/prisma";

const clientPackage = require.resolve("@prisma/client/package.json");
const clientDir = path.resolve(path.dirname(clientPackage), "..", "..", ".prisma", "client");
const schemaPath = path.resolve(__dirname, "..", "prisma", "schema.prisma");
const generatedSchemaPath = path.join(clientDir, "schema.prisma");
const generatedClientPath = path.join(clientDir, "client.d.ts");

function generatedClientIsCurrent() {
  if (process.argv.includes("--force") || process.env.CARVISTA_FORCE_PRISMA_GENERATE === "1") {
    return false;
  }

  if (!fs.existsSync(generatedClientPath) || !fs.existsSync(generatedSchemaPath)) {
    return false;
  }

  return fs.statSync(generatedSchemaPath).mtimeMs >= fs.statSync(schemaPath).mtimeMs;
}

if (generatedClientIsCurrent()) {
  console.log("Prisma client is current; skipping generation.");
  process.exit(0);
}

const cli = require.resolve("prisma/build/index.js");
const result = spawnSync(process.execPath, [cli, "generate"], {
  stdio: "inherit",
  env: process.env,
});
process.exit(result.status ?? 1);
