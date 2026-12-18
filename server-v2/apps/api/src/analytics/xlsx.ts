import { HttpException } from "@nestjs/common";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { open, type Entry, type ZipFile } from "yauzl";

// An .xlsx file is a zip holding the shared string table plus one XML sheet. The
// admin screen only needs a small table, so the two entries are read directly
// instead of pulling in a whole spreadsheet library.
const MAX_XML = 8 * 1024 * 1024;
const MAX_ENTRIES = 5000;

function invalid(): HttpException {
  return new HttpException("请上传有效的 .xlsx 格式 Excel 文件", 400);
}

function decode(text: string): string {
  return text
    .replace(/&#x([0-9a-fA-F]+);/g, (_, code) =>
      String.fromCodePoint(parseInt(code, 16)),
    )
    .replace(/&#(\d+);/g, (_, code) => String.fromCodePoint(Number(code)))
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, "'")
    .replace(/&amp;/g, "&");
}

function runs(xml: string): string {
  let text = "";
  for (const match of xml.matchAll(/<t\b[^>]*>([\s\S]*?)<\/t>/g))
    text += decode(match[1]);
  return text;
}

function parseSharedStrings(xml: string): string[] {
  const table: string[] = [];
  for (const match of xml.replace(/<si\s*\/>/g, "<si></si>").matchAll(/<si\b[^>]*>([\s\S]*?)<\/si>/g))
    table.push(runs(match[1]));
  return table;
}

function columnIndex(reference: string): number {
  let index = 0;
  for (const letter of /^[A-Z]+/.exec(reference)?.[0] ?? "")
    index = index * 26 + (letter.charCodeAt(0) - 64);
  return index - 1;
}

function parseSheet(xml: string, shared: string[]): string[][] {
  const rows: string[][] = [];
  for (const row of xml.matchAll(/<row\b[^>]*>([\s\S]*?)<\/row>/g)) {
    const cells: string[] = [];
    for (const cell of row[1].matchAll(/<c\b([^>]*?)(?:\/>|>([\s\S]*?)<\/c>)/g)) {
      const attributes = cell[1] ?? "";
      const inner = cell[2] ?? "";
      const type = /\bt="([^"]+)"/.exec(attributes)?.[1] ?? "";
      const reference = /\br="([A-Z]+\d+)"/.exec(attributes)?.[1] ?? "";
      const value =
        type === "inlineStr"
          ? runs(inner)
          : decode(/<v\b[^>]*>([\s\S]*?)<\/v>/.exec(inner)?.[1] ?? "");
      const index = columnIndex(reference);
      if (index < 0) continue;
      while (cells.length < index) cells.push("");
      cells[index] = type === "s" ? (shared[Number(value)] ?? "") : value;
    }
    rows.push(cells);
  }
  return rows;
}

function readEntry(zip: ZipFile, entry: Entry): Promise<Buffer> {
  return new Promise((resolve, reject) => {
    if (entry.uncompressedSize > MAX_XML || entry.isEncrypted())
      return reject(invalid());
    zip.openReadStream(entry, (error, stream) => {
      if (error || !stream) return reject(invalid());
      const chunks: Buffer[] = [];
      let size = 0;
      stream.on("data", (chunk: Buffer) => {
        size += chunk.length;
        if (size <= MAX_XML) chunks.push(chunk);
      });
      stream.on("error", () => reject(invalid()));
      stream.on("end", () => resolve(Buffer.concat(chunks)));
    });
  });
}

function collect(
  file: string,
): Promise<{ shared: Buffer; sheet: Buffer }> {
  return new Promise((resolve, reject) => {
    open(
      file,
      { lazyEntries: true, autoClose: false, validateEntrySizes: true },
      (error, zip) => {
        if (error || !zip) return reject(invalid());
        let shared: Buffer | undefined;
        let sheet: Buffer | undefined;
        let count = 0;
        const fail = () => {
          zip.close();
          reject(invalid());
        };
        zip.on("error", fail);
        zip.on("end", () => {
          zip.close();
          shared && sheet ? resolve({ shared, sheet }) : fail();
        });
        zip.on("entry", (entry: Entry) => {
          if (++count > MAX_ENTRIES) return fail();
          const name = entry.fileName;
          if (name === "xl/sharedStrings.xml" && !shared) {
            readEntry(zip, entry).then((data) => {
              shared = data;
              zip.readEntry();
            }, fail);
            return;
          }
          if (/^xl\/worksheets\/sheet\d+\.xml$/.test(name) && !sheet) {
            readEntry(zip, entry).then((data) => {
              sheet = data;
              zip.readEntry();
            }, fail);
            return;
          }
          zip.readEntry();
        });
        zip.readEntry();
      },
    );
  });
}

export async function readXlsxRows(data: Buffer): Promise<string[][]> {
  if (data.length < 4 || data[0] !== 0x50 || data[1] !== 0x4b)
    throw invalid();
  const directory = await mkdtemp(path.join(tmpdir(), "carvista-xlsx-"));
  try {
    const file = path.join(directory, "upload.xlsx");
    await writeFile(file, data);
    const { shared, sheet } = await collect(file);
    return parseSheet(sheet.toString("utf8"), parseSharedStrings(shared.toString("utf8")));
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
}
