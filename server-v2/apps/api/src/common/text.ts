import { HttpException } from "@nestjs/common";

export function clip(value: unknown, limit: number): string {
  const text = String(value ?? "").trim();
  return [...text].slice(0, limit).join("");
}

export function canonicalUuid(value: unknown): string {
  const text = String(value ?? "");
  const compact = text.replace(/^urn:uuid:/i, "").replace(/[{}-]/g, "");
  if (!/^[0-9a-f]{32}$/i.test(compact)) {
    throw new Error("bad uuid");
  }
  const lower = compact.toLowerCase();
  return `${lower.slice(0, 8)}-${lower.slice(8, 12)}-${lower.slice(12, 16)}-${lower.slice(16, 20)}-${lower.slice(20)}`;
}

export function missingField(name: string): HttpException {
  return new HttpException(
    { detail: [{ type: "missing", loc: ["body", name], msg: "Field required" }] },
    422,
  );
}
