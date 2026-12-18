import { open, type ZipFile, type Entry } from "yauzl";
import { parse } from "plist";
import { parseBuffer } from "bplist-parser";
import { HttpException } from "@nestjs/common";

export function inspectIpa(file: string): Promise<{
  version: string;
  build: string;
  bundleId: string;
  minIos: string;
}> {
  return new Promise((resolve, reject) => {
    open(
      file,
      { lazyEntries: true, autoClose: false, validateEntrySizes: true },
      (error, zip) => {
        if (error || !zip)
          return reject(new HttpException("不是有效的 IPA 文件", 400));
        let count = 0;
        let executable = "";
        const files = new Set<string>();
        let result:
          | { version: string; build: string; bundleId: string; minIos: string }
          | undefined;
        const fail = () => {
          zip.close();
          reject(new HttpException("IPA 的应用信息无效或缺失", 400));
        };
        zip.on("error", fail);
        zip.on("end", () => {
          zip.close();
          result && files.has(executable) ? resolve(result) : fail();
        });
        zip.on("entry", (entry: Entry) => {
          if (++count > 100000) return fail();
          if (entry.uncompressedSize > 0 && !entry.fileName.endsWith("/"))
            files.add(entry.fileName);
          if (!/^Payload\/[^/]+\.app\/Info\.plist$/.test(entry.fileName))
            return zip.readEntry();
          if (
            result ||
            entry.uncompressedSize > 1024 * 1024 ||
            entry.isEncrypted()
          )
            return fail();
          readInfo(zip, entry).then((data) => {
            try {
              const info = (
                data.subarray(0, 6).toString() === "bplist"
                  ? parseBuffer(data)[0]
                  : parse(data.toString("utf8"))
              ) as Record<string, unknown>;
              const version = String(info.CFBundleShortVersionString ?? "");
              const build = String(info.CFBundleVersion ?? "");
              const bundleId = String(info.CFBundleIdentifier ?? "");
              const minIos = String(info.MinimumOSVersion ?? "17.0");
              if (
                !numericVersion(version) ||
                !numericVersion(build) ||
                !numericVersion(minIos) ||
                !/^[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+$/.test(bundleId)
              )
                return fail();
              const binaryName = String(info.CFBundleExecutable ?? "");
              if (
                !binaryName ||
                binaryName.includes("/") ||
                binaryName.includes("\\")
              )
                return fail();
              executable = entry.fileName.replace(/Info\.plist$/, binaryName);
              result = { version, build, bundleId, minIos };
              zip.readEntry();
            } catch {
              fail();
            }
          }, fail);
        });
        zip.readEntry();
      },
    );
  });
}
function readInfo(zip: ZipFile, entry: Entry): Promise<Buffer> {
  return new Promise((resolve, reject) =>
    zip.openReadStream(entry, (error, stream) => {
      if (error || !stream) return reject(error);
      const chunks: Buffer[] = [];
      let size = 0;
      stream.on("data", (chunk: Buffer) => {
        size += chunk.length;
        if (size > 1024 * 1024) stream.destroy(new Error("Too large"));
        else chunks.push(chunk);
      });
      stream.on("error", reject);
      stream.on("end", () => resolve(Buffer.concat(chunks)));
    }),
  );
}
export function numericVersion(value: string) {
  return /^\d{1,9}(?:\.\d{1,9}){0,2}$/.test(value);
}
export function compareVersion(a: string, b: string) {
  const x = a.split(".").map(Number),
    y = b.split(".").map(Number);
  for (let i = 0; i < Math.max(x.length, y.length); i++) {
    if ((x[i] || 0) !== (y[i] || 0)) return (x[i] || 0) - (y[i] || 0);
  }
  return 0;
}
