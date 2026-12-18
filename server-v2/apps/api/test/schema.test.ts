import assert from "node:assert/strict";
import path from "node:path";
import test from "node:test";
import { DatabaseSync } from "node:sqlite";

const databasePath = path.resolve(__dirname, "../../../../data/carvista.sqlite");

const expected: Record<string, string[]> = {
  devices: ["id", "install_id", "token_hash", "internal_name", "app_version", "ios_version", "device_model", "device_machine", "first_seen", "last_seen"],
  assets: ["id", "collection", "title", "sort_order", "published", "original_path", "preview_path", "width", "height", "bytes", "content_hash", "created_at", "updated_at"],
  gallery_categories: ["id", "title", "kind", "sort_order", "hidden", "published", "parent_id"],
  events: ["id", "device_id", "type", "ok", "at", "payload", "app_version", "ios_version"],
  works: ["id", "device_id", "created_at", "source", "source_asset_id", "width", "height", "mode", "preview_path", "original_path"],
  reports: ["id", "device_id", "created_at", "app_version", "ios_version", "summary", "path", "bytes"],
  shares: ["id", "device_id", "title", "description", "width", "height", "preview_path", "original_path", "created_at", "author", "likes_offset", "published"],
  share_likes: ["share_id", "device_id", "created_at"],
  seeded_files: ["key"],
};

test("prisma models match the read-only sqlite copy", () => {
  const db = new DatabaseSync(databasePath, { readOnly: true });
  const tables = db.prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name").all() as { name: string }[];
  const extensions = new Set(["v2_device_profiles", "v2_system_versions", "v2_app_releases", "v2_share_comments", "v2_restore_config", "v2_comment_likes"]);
  assert.deepEqual(tables.map((row) => row.name).filter(name => !extensions.has(name)), Object.keys(expected).sort());
  for (const [table, columns] of Object.entries(expected)) {
    const info = db.prepare(`PRAGMA table_info('${table}')`).all() as { name: string }[];
    assert.deepEqual(info.map((column) => column.name), columns, table);
  }
  db.close();
});
