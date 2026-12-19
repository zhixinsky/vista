import {
  Global,
  Inject,
  Injectable,
  Module,
  OnModuleInit,
} from "@nestjs/common";
import { PrismaService } from "../prisma/prisma.module";
import { SYSTEM_VERSION_SEED } from "./system-version-seed";
import { ensureDefaultSeries } from "../common/series";

/** Initialize additive V2 tables and normalize existing series collections. */
@Injectable()
export class ExtensionsService implements OnModuleInit {
  constructor(@Inject(PrismaService) private readonly db: PrismaService) {}
  async onModuleInit() {
    await this.db.$executeRawUnsafe(`CREATE TABLE IF NOT EXISTS v2_car_sync_cars (
      id TEXT PRIMARY KEY, token_hash TEXT NOT NULL, code TEXT NOT NULL UNIQUE, expires INTEGER NOT NULL, owner TEXT
    )`);
    await this.db.$executeRawUnsafe(`CREATE TABLE IF NOT EXISTS v2_car_sync_works (
      car TEXT NOT NULL, id TEXT NOT NULL, images TEXT NOT NULL, first_image BLOB, dark_image BLOB,
      created INTEGER NOT NULL, saved INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (car, id)
    )`);
    await this.db.$executeRawUnsafe(`CREATE INDEX IF NOT EXISTS v2_car_sync_pending ON v2_car_sync_works(car, saved, created)`);
    await this.db.$executeRawUnsafe(`CREATE TABLE IF NOT EXISTS v2_user_series (
      category_id TEXT PRIMARY KEY REFERENCES gallery_categories(id) ON DELETE CASCADE,
      owner_id TEXT NOT NULL REFERENCES devices(id),
      slot INTEGER NOT NULL CHECK(slot BETWEEN 1 AND 3),
      author TEXT NOT NULL,
      owner_published INTEGER NOT NULL DEFAULT 0 CHECK(owner_published IN (0, 1)),
      UNIQUE(owner_id, slot)
    )`);
    const seriesColumns = await this.db.$queryRaw<Array<{ name: string }>>`PRAGMA table_info(v2_user_series)`;
    if (!seriesColumns.some(column => column.name === "owner_published")) {
      // Existing series retain the owner's previous implicit permission to publish.
      await this.db.$executeRaw`ALTER TABLE v2_user_series ADD COLUMN owner_published INTEGER NOT NULL DEFAULT 1 CHECK(owner_published IN (0, 1))`;
    }
    const galleryTables = await this.db.$queryRaw<Array<{ name: string }>>`
      SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('gallery_categories', 'assets')
    `;
    if (galleryTables.length === 2) await this.db.$transaction(async tx => {
      const parents = await tx.galleryCategory.findMany({ where: { kind: "series", parentId: null } });
      for (const parent of parents) {
        const target = await ensureDefaultSeries(tx, parent.id);
        await tx.galleryCategory.updateMany({
          where: { id: target.id, title: "默认" }, data: { title: "默认系列" },
        });
        await tx.galleryCategory.updateMany({
          where: { parentId: parent.id, id: { not: target.id }, seriesOwner: { is: null } },
          data: { parentId: target.id },
        });
        await tx.asset.updateMany({ where: { collection: parent.id }, data: { collection: target.id } });
      }
    });
    await this.db.$executeRawUnsafe(`CREATE TABLE IF NOT EXISTS v2_wallpaper_codes (
      code TEXT PRIMARY KEY, owner TEXT NOT NULL, title TEXT NOT NULL, manifest TEXT NOT NULL,
      expires_at INTEGER NOT NULL, created_at INTEGER NOT NULL
    )`);
    await this.db.$executeRawUnsafe(`CREATE TABLE IF NOT EXISTS v2_car_wallpaper_pairs (
      code TEXT PRIMARY KEY, upload_hash TEXT NOT NULL, receive_hash TEXT NOT NULL,
      owner TEXT REFERENCES devices(id), manifest TEXT, expires INTEGER NOT NULL,
      claim_hash TEXT, claim_source TEXT
    )`);
    const pairColumns = await this.db.$queryRaw<Array<{ name: string }>>`PRAGMA table_info(v2_car_wallpaper_pairs)`;
    if (!pairColumns.some(column => column.name === "claim_hash")) {
      await this.db.$executeRaw`ALTER TABLE v2_car_wallpaper_pairs ADD COLUMN claim_hash TEXT`;
    }
    if (!pairColumns.some(column => column.name === "claim_source")) {
      await this.db.$executeRaw`ALTER TABLE v2_car_wallpaper_pairs ADD COLUMN claim_source TEXT`;
    }
    await this.db.$executeRawUnsafe(`CREATE INDEX IF NOT EXISTS v2_car_wallpaper_expiry ON v2_car_wallpaper_pairs(expires)`);
    await this.db.$executeRawUnsafe(`CREATE TABLE IF NOT EXISTS v2_restore_config (id INTEGER PRIMARY KEY CHECK(id = 1), groups_json TEXT NOT NULL, updated_at TEXT NOT NULL)`);
    await this.db.$executeRawUnsafe(`CREATE TABLE IF NOT EXISTS v2_share_pins (share_id TEXT PRIMARY KEY REFERENCES shares(id) ON DELETE CASCADE)`);
    await this.db.$executeRawUnsafe(`CREATE TABLE IF NOT EXISTS v2_share_comments (
      id TEXT PRIMARY KEY, share_id TEXT NOT NULL REFERENCES shares(id) ON DELETE CASCADE,
      device_id TEXT NOT NULL REFERENCES devices(id), body TEXT NOT NULL, created_at TEXT NOT NULL
    )`);
    await this.db.$executeRawUnsafe(`CREATE TABLE IF NOT EXISTS v2_comment_likes (comment_id TEXT NOT NULL REFERENCES v2_share_comments(id) ON DELETE CASCADE, device_id TEXT NOT NULL REFERENCES devices(id), created_at TEXT NOT NULL, PRIMARY KEY(comment_id, device_id))`);
    await this.db.$executeRawUnsafe(`CREATE INDEX IF NOT EXISTS v2_share_comments_share ON v2_share_comments(share_id, created_at, id)`);

    await this.db
      .$executeRawUnsafe(`CREATE TABLE IF NOT EXISTS v2_device_profiles (
      device_id TEXT PRIMARY KEY, ios_build TEXT NOT NULL DEFAULT '', app_build TEXT NOT NULL DEFAULT '', api_version INTEGER NOT NULL DEFAULT 2
    )`);
    await this.db
      .$executeRawUnsafe(`CREATE TABLE IF NOT EXISTS v2_system_versions (
      build TEXT PRIMARY KEY, version TEXT NOT NULL, stage TEXT NOT NULL, sequence INTEGER NOT NULL DEFAULT 0
    )`);
    for (const [build, version, stage, sequence] of SYSTEM_VERSION_SEED) {
      await this.db.$executeRaw`INSERT OR IGNORE INTO v2_system_versions (build, version, stage, sequence) VALUES (${build}, ${version}, ${stage}, ${sequence})`;
    }
    await this.db
      .$executeRawUnsafe(`CREATE TABLE IF NOT EXISTS v2_app_releases (
      id TEXT PRIMARY KEY, version TEXT NOT NULL, build TEXT NOT NULL, bundle_id TEXT NOT NULL,
      min_ios TEXT NOT NULL, channel TEXT NOT NULL, notes TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'draft',
      min_build TEXT NOT NULL DEFAULT '0', api_version INTEGER NOT NULL DEFAULT 2,
      bytes INTEGER NOT NULL, sha256 TEXT NOT NULL, created_at TEXT NOT NULL, published_at TEXT,
      downloads INTEGER NOT NULL DEFAULT 0, UNIQUE(bundle_id, build, channel)
    )`);
  }
}
@Global()
@Module({ providers: [ExtensionsService], exports: [ExtensionsService] })
export class ExtensionsModule {}
