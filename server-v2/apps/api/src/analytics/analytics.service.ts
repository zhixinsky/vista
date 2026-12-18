import { HttpException, Inject, Injectable } from "@nestjs/common";
import { Prisma } from "@prisma/client";
import { PrismaService } from "../prisma/prisma.module";
import { numericVersion } from "../releases/ipa";
import { readXlsxRows } from "./xlsx";

@Injectable()
export class AnalyticsService {
  constructor(@Inject(PrismaService) private readonly db: PrismaService) {}
  async versions() {
    const rows = await this.db.$queryRaw<
      Array<{ build: string; version: string; stage: string; sequence: bigint }>
    >`SELECT build, version, stage, sequence FROM v2_system_versions ORDER BY version DESC, sequence DESC`;
    return {
      items: rows.map((row) => ({ ...row, sequence: Number(row.sequence) })),
    };
  }
  private versionValues(body: Record<string, unknown>) {
    const build = String(body.build || "").trim(),
      version = String(body.version || "").trim(),
      stage = String(body.stage || "").trim();
    const sequence = Number(body.sequence ?? 0);
    const valid =
      /^[A-Za-z0-9]{3,40}$/.test(build) &&
      numericVersion(version) &&
      ["beta", "rc", "stable"].includes(stage) &&
      Number.isInteger(sequence) &&
      sequence >= 0 &&
      sequence <= 99 &&
      (stage !== "beta" || sequence >= 1);
    return { build, version, stage, sequence, valid };
  }
  private upsertVersion(row: {
    build: string;
    version: string;
    stage: string;
    sequence: number;
  }) {
    return this.db
      .$executeRaw`INSERT INTO v2_system_versions (build, version, stage, sequence) VALUES (${row.build}, ${row.version}, ${row.stage}, ${row.stage === "stable" ? 0 : row.sequence}) ON CONFLICT(build) DO UPDATE SET version = excluded.version, stage = excluded.stage, sequence = excluded.sequence`;
  }
  async saveVersion(body: Record<string, unknown>) {
    const row = this.versionValues(body);
    if (!row.valid)
      throw new HttpException("请填写有效的 Build、系统版本和发布阶段", 400);
    await this.upsertVersion(row);
    return { ok: true };
  }
  // Bulk entry: the sheet is read here, validated with the same rules as the
  // single-row form, and the rows that fail are reported by line instead of
  // being dropped silently.
  async importVersions(data: Buffer) {
    const rows = await readXlsxRows(data);
    if (rows.length < 2)
      throw new HttpException("Excel 中没有可导入的数据行", 400);
    const header = rows[0].map((cell) => cell.replace(/\s+/g, "").toLowerCase());
    const column = (names: string[], fallback: number) => {
      const found = header.findIndex((name) => names.includes(name));
      return found >= 0 ? found : fallback;
    };
    const columns = {
      build: column(["build", "系统build"], 0),
      version: column(["version", "系统版本", "版本"], 1),
      stage: column(["stage", "发布阶段", "阶段"], 2),
      sequence: column(["sequence", "阶段序号", "序号"], 3),
    };
    const accepted: Array<{
      build: string;
      version: string;
      stage: string;
      sequence: number;
    }> = [];
    const errors: Array<{ row: number; message: string }> = [];
    rows.slice(1).forEach((cells, offset) => {
      if (!cells.some((cell) => cell.trim())) return;
      const stageText = (cells[columns.stage] ?? "").trim();
      const sequenceText = (cells[columns.sequence] ?? "").trim();
      const stage = /正式|stable/i.test(stageText)
        ? "stable"
        : /^beta/i.test(stageText)
          ? "beta"
          : /^rc/i.test(stageText)
            ? "rc"
            : stageText.toLowerCase();
      const row = this.versionValues({
        build: cells[columns.build] ?? "",
        version: cells[columns.version] ?? "",
        stage,
        sequence: sequenceText || /(\d+)\s*$/.exec(stageText)?.[1] || 0,
      });
      if (!row.valid) {
        errors.push({
          row: offset + 2,
          message: "Build、系统版本或发布阶段无效",
        });
        return;
      }
      accepted.push(row);
    });
    if (accepted.length)
      await this.db.$transaction(accepted.map((row) => this.upsertVersion(row)));
    return {
      ok: true,
      imported: accepted.length,
      failed: errors.length,
      errors: errors.slice(0, 20),
    };
  }
  async users(query: Record<string, string | undefined>) {
    const days = Number(query.days || 30),
      page = Math.max(1, Math.floor(Number(query.page) || 1));
    if (![0, 1, 7, 30, 90].includes(days))
      throw new HttpException("时间范围无效", 400);
    const operation = query.operation || "apply_result";
    if (!["apply_result", "scan_result", "restore_result"].includes(operation))
      throw new HttpException("操作类型无效", 400);
    const today = new Date(Date.now() + 8 * 3600000).toISOString().slice(0, 10);
    const start = days
      ? new Date(Date.parse(`${today}T00:00:00+08:00`) - (days - 1) * 86400000)
          .toISOString()
          .replace(".000Z", "Z")
      : "1970-01-01T00:00:00Z";
    const end = new Date().toISOString().replace(/\.\d{3}Z$/, "Z");
    const search = (query.q || "").trim().slice(0, 100);
    const cte = Prisma.sql`WITH profiles AS (
      SELECT d.id, d.internal_name, d.device_machine, d.device_model, d.ios_version, d.app_version, d.first_seen, d.last_seen,
        COALESCE(NULLIF(d.device_machine,''), NULLIF(d.device_model,''), '未知机型') AS machine,
        COALESCE(NULLIF(p.ios_build,''),'') AS ios_build, COALESCE(p.app_build,'') AS app_build,
        CASE WHEN v.build IS NOT NULL THEN v.version || CASE v.stage WHEN 'beta' THEN ' Beta ' || v.sequence WHEN 'rc' THEN ' RC' || CASE WHEN v.sequence > 0 THEN ' ' || v.sequence ELSE '' END ELSE ' 正式版' END
          ELSE COALESCE(NULLIF(d.ios_version,''),'未知版本') || ' · 阶段未知' END AS system_label,
        COALESCE((SELECT CASE WHEN e.ok = 1 THEN '成功' WHEN e.ok = 0 THEN '失败' ELSE '未知' END FROM events e WHERE e.device_id = d.id AND e.type = ${operation} ORDER BY e.at DESC, e.id DESC LIMIT 1),'未尝试') AS apply_status
      FROM devices d LEFT JOIN v2_device_profiles p ON p.device_id = d.id LEFT JOIN v2_system_versions v ON v.build = p.ios_build
      WHERE d.install_id != 'carvista-library'
    ), cohort AS (SELECT * FROM profiles WHERE last_seen >= ${start} AND last_seen <= ${end}
      AND (${search} = '' OR instr(lower(internal_name || ' ' || machine), lower(${search})) > 0)
      AND (${query.machine || ""} = '' OR machine = ${query.machine || ""})
      AND (${query.system || ""} = '' OR system_label = ${query.system || ""})
      AND (${query.app || ""} = '' OR COALESCE(NULLIF(app_version,''),'未知版本') = ${query.app || ""})
      AND (${query.status || ""} = '' OR apply_status = ${query.status || ""})
    ), operations AS (SELECT e.* FROM events e JOIN cohort c ON c.id = e.device_id WHERE e.type = ${operation} AND e.at >= ${start} AND e.at <= ${end})`;
    const distribution = (column: Prisma.Sql) =>
      this.db.$queryRaw<Array<{ label: string; count: bigint }>>(
        Prisma.sql`${cte} SELECT ${column} AS label, count(*) AS count FROM cohort GROUP BY ${column} ORDER BY count DESC, label ASC`,
      );
    const [summary, machines, systems, apps, results, trend, items] =
      await this.db.$transaction([
        this.db.$queryRaw<Array<{ total: bigint; new_devices: bigint }>>(
          Prisma.sql`${cte} SELECT count(*) AS total, COALESCE(sum(CASE WHEN first_seen >= ${start} THEN 1 ELSE 0 END),0) AS new_devices FROM cohort`,
        ),
        distribution(Prisma.sql`machine`),
        distribution(Prisma.sql`system_label`),
        distribution(Prisma.sql`COALESCE(NULLIF(app_version,''),'未知版本')`),
        this.db.$queryRaw<Array<{ label: string; count: bigint }>>(
          Prisma.sql`${cte} SELECT CASE WHEN ok = 1 THEN '成功' WHEN ok = 0 THEN '失败' ELSE '未知' END AS label, count(*) AS count FROM operations GROUP BY label`,
        ),
        this.db.$queryRaw<
          Array<{
            date: string;
            success: bigint;
            failure: bigint;
            unknown: bigint;
          }>
        >(
          Prisma.sql`${cte} SELECT date(at,'+8 hours') AS date, sum(CASE WHEN ok = 1 THEN 1 ELSE 0 END) AS success, sum(CASE WHEN ok = 0 THEN 1 ELSE 0 END) AS failure, sum(CASE WHEN ok IS NULL THEN 1 ELSE 0 END) AS unknown FROM operations GROUP BY date ORDER BY date`,
        ),
        this.db.$queryRaw<Array<Record<string, unknown>>>(
          Prisma.sql`${cte} SELECT c.*, (SELECT count(*) FROM works w WHERE w.device_id = c.id) AS work_count, (SELECT count(*) FROM events e WHERE e.device_id = c.id AND e.ok = 0) AS failure_count FROM cohort c ORDER BY last_seen DESC, id ASC LIMIT 20 OFFSET ${(page - 1) * 20}`,
        ),
      ]);
    const clean = (rows: Array<{ label: string; count: bigint }>) =>
      rows.map((r) => ({ label: r.label, count: Number(r.count) }));
    const counts = clean(results),
      success = counts.find((r) => r.label === "成功")?.count || 0,
      failure = counts.find((r) => r.label === "失败")?.count || 0;
    return {
      total: Number(summary[0].total),
      new_devices: Number(summary[0].new_devices),
      page,
      page_size: 20,
      start,
      end,
      operation,
      success_rate: success + failure ? success / (success + failure) : null,
      machines: clean(machines),
      systems: clean(systems),
      apps: clean(apps),
      results: counts,
      trend: trend.map((r) => ({
        date: r.date,
        success: Number(r.success),
        failure: Number(r.failure),
        unknown: Number(r.unknown),
        rate:
          Number(r.success) + Number(r.failure)
            ? (Number(r.success) / (Number(r.success) + Number(r.failure))) *
              100
            : null,
      })),
      items: items.map((r) =>
        Object.fromEntries(
          Object.entries(r).map(([k, v]) => [
            k,
            typeof v === "bigint" ? Number(v) : v,
          ]),
        ),
      ),
    };
  }
}
