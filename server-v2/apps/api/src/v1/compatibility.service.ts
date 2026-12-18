import { Inject, Injectable } from "@nestjs/common";
import { PrismaService } from "../prisma/prisma.module";
import { nowStamp } from "../common/time";
import { SYSTEM_VERSION_SEED } from "../extensions/system-version-seed";

// Model names only; inclusion in the public list always requires a successful
// apply_result. Identifier reference: DeviceKit/Source/Device.swift.gyb.
const MODEL_NAMES: Record<string, string> = {
  "iPhone11,2": "iPhone XS", "iPhone11,4": "iPhone XS Max", "iPhone11,6": "iPhone XS Max", "iPhone11,8": "iPhone XR",
  "iPhone12,1": "iPhone 11", "iPhone12,3": "iPhone 11 Pro", "iPhone12,5": "iPhone 11 Pro Max", "iPhone12,8": "iPhone SE（第二代）",
  "iPhone13,1": "iPhone 12 mini", "iPhone13,2": "iPhone 12", "iPhone13,3": "iPhone 12 Pro", "iPhone13,4": "iPhone 12 Pro Max",
  "iPhone14,4": "iPhone 13 mini", "iPhone14,5": "iPhone 13", "iPhone14,2": "iPhone 13 Pro", "iPhone14,3": "iPhone 13 Pro Max",
  "iPhone14,6": "iPhone SE（第三代）", "iPhone14,7": "iPhone 14", "iPhone14,8": "iPhone 14 Plus",
  "iPhone15,2": "iPhone 14 Pro", "iPhone15,3": "iPhone 14 Pro Max", "iPhone15,4": "iPhone 15", "iPhone15,5": "iPhone 15 Plus",
  "iPhone16,1": "iPhone 15 Pro", "iPhone16,2": "iPhone 15 Pro Max",
  "iPhone17,1": "iPhone 16 Pro", "iPhone17,2": "iPhone 16 Pro Max", "iPhone17,3": "iPhone 16", "iPhone17,4": "iPhone 16 Plus", "iPhone17,5": "iPhone 16e",
  "iPhone18,1": "iPhone 17 Pro", "iPhone18,2": "iPhone 17 Pro Max", "iPhone18,3": "iPhone 17", "iPhone18,4": "iPhone Air", "iPhone18,5": "iPhone 17e",
};

@Injectable()
export class CompatibilityService {
  constructor(@Inject(PrismaService) private readonly db: PrismaService) {}

  async list() {
    // Take the OS version/build from the operation itself, never from a later
    // registration after an OS upgrade. Scan/save/restore events do not qualify.
    const rows = await this.db.$queryRaw<Array<{ machine: string; system: string; latest: string }>>`
      WITH successful AS (
        SELECT e.ios_version,
          CASE WHEN json_type(CASE WHEN json_valid(e.payload) THEN e.payload ELSE '{}' END, '$.device_machine') = 'text'
            THEN COALESCE(NULLIF(json_extract(e.payload, '$.device_machine'), ''), d.device_machine)
            ELSE d.device_machine END AS machine,
          CASE WHEN json_type(CASE WHEN json_valid(e.payload) THEN e.payload ELSE '{}' END, '$.ios_build') = 'text'
            THEN json_extract(e.payload, '$.ios_build') ELSE '' END AS ios_build,
          e.at
        FROM events e JOIN devices d ON d.id = e.device_id
        WHERE e.type = 'apply_result' AND e.ok = 1 AND trim(COALESCE(e.ios_version, '')) != ''
          AND d.install_id != 'carvista-library' AND e.at <= ${nowStamp()}
      ), labeled AS (
        SELECT s.machine, s.at,
          CASE WHEN v.build IS NOT NULL THEN v.version || CASE v.stage
            WHEN 'beta' THEN ' Beta ' || v.sequence
            WHEN 'rc' THEN ' RC' || CASE WHEN v.sequence > 0 THEN ' ' || v.sequence ELSE '' END
            ELSE '' END
          ELSE s.ios_version END AS system
        FROM successful s LEFT JOIN v2_system_versions v ON v.build = s.ios_build
      )
      SELECT machine, system, max(at) AS latest FROM labeled
      WHERE machine IS NOT NULL AND trim(machine) != ''
      GROUP BY machine, system ORDER BY machine, system`;
    const versionRows = await this.db.$queryRaw<Array<{ system: string; build: string; version: string | null; stage: string | null; sequence: number | null }>>`
      SELECT DISTINCT CASE WHEN v.build IS NOT NULL THEN
        'iOS ' || v.version || CASE v.stage
          WHEN 'beta' THEN ' Beta ' || v.sequence
          WHEN 'rc' THEN ' RC' || CASE WHEN v.sequence > 0 THEN ' ' || v.sequence ELSE '' END
          ELSE '' END
        ELSE 'iOS ' || e.ios_version || '（版本未知）' END AS system,
        COALESCE(v.build, '') AS build, v.version, v.stage, v.sequence
      FROM events e JOIN devices d ON d.id = e.device_id
      LEFT JOIN v2_system_versions v ON v.build = CASE
        WHEN json_type(CASE WHEN json_valid(e.payload) THEN e.payload ELSE '{}' END, '$.ios_build') = 'text'
        THEN json_extract(e.payload, '$.ios_build') ELSE '' END
      WHERE e.type = 'apply_result' AND e.ok = 1 AND trim(COALESCE(e.ios_version, '')) != ''
        AND d.install_id != 'carvista-library' AND e.at <= ${nowStamp()}
      ORDER BY system DESC`;
    const suppliedNames = new Map(SYSTEM_VERSION_SEED.map(([build, version, stage, sequence, displayName]) =>
      [build, { version, stage, sequence, displayName }]));
    // A historical event without a Build cannot identify a beta or release.
    // Hide its generic label only when a separately verified successful event
    // already identifies at least one build for the same numeric version.
    const knownVersions = new Set(versionRows.filter(row => row.build && row.version).map(row => row.version));
    const versions = [...new Set(versionRows.filter(row =>
      row.build || !knownVersions.has(row.system.replace(/^iOS /, "").replace(/（版本未知）$/, ""))
    ).map(row => {
      const supplied = suppliedNames.get(row.build);
      return supplied && supplied.version === row.version && supplied.stage === row.stage && Number(row.sequence) === supplied.sequence
        ? supplied.displayName : row.system;
    }))].sort((a, b) => b.localeCompare(a, "en", { numeric: true }));
    return { items: rows.filter(row => /^(iPhone|iPad)\d+,\d+$/.test(row.machine)).map(row => ({
      id: `${row.machine}:${row.system}`, machine: row.machine,
      name: MODEL_NAMES[row.machine] || row.machine,
      system: `${row.machine.startsWith("iPad") ? "iPadOS" : "iOS"} ${row.system}`,
    })), versions, updated_at: nowStamp() };
  }
}
