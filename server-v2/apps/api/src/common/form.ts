import type { FastifyRequest } from "fastify";

export type UploadedFile = { filename: string; data: Buffer };

export async function readForm(request: FastifyRequest): Promise<{ fields: Record<string, string>; files: Record<string, UploadedFile> }> {
  const fields: Record<string, string> = {};
  const files: Record<string, UploadedFile> = {};
  if (typeof request.isMultipart === "function" && request.isMultipart()) {
    const parts = request.parts();
    for await (const part of parts) {
      if (part.type === "file") {
        const data = await part.toBuffer();
        if (part.filename) files[part.fieldname] = { filename: part.filename, data };
      } else {
        fields[part.fieldname] = String(part.value ?? "");
      }
    }
    return { fields, files };
  }
  const body = request.body;
  if (body && typeof body === "object" && !Buffer.isBuffer(body)) {
    for (const [key, value] of Object.entries(body as Record<string, unknown>)) {
      if (value === undefined || value === null) continue;
      fields[key] = String(value);
    }
  }
  return { fields, files };
}

export async function readMultipartList(request: FastifyRequest): Promise<{
  fields: Record<string, string[]>;
  files: { fieldname: string; filename: string; data: Buffer }[];
}> {
  const fields: Record<string, string[]> = {};
  const files: { fieldname: string; filename: string; data: Buffer }[] = [];
  if (typeof request.isMultipart !== "function" || !request.isMultipart()) return { fields, files };
  for await (const part of request.parts()) {
    if (part.type === "file") {
      files.push({ fieldname: part.fieldname, filename: part.filename || "", data: await part.toBuffer() });
    } else {
      (fields[part.fieldname] ??= []).push(String(part.value ?? ""));
    }
  }
  return { fields, files };
}

export function formInt(value: string | undefined, fallback: number): number | null {
  if (value === undefined) return fallback;
  if (!/^-?\d+$/.test(value)) return null;
  return Number(value);
}
