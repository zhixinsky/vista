import { mkdir } from "node:fs/promises";
import path from "node:path";
import sharp from "sharp";

const MAX_BYTES = 40 * 1024 * 1024;
const MAX_PIXELS = 80_000_000;

export class ImageRejected extends Error {
  constructor(message: string) {
    super(message);
  }
}

export async function validPreview(data: Buffer): Promise<void> {
  if (!data.length || data.length > 2 * 1024 * 1024) throw new ImageRejected("预览图无效");
  try {
    await sharp(data, { failOn: "error" }).metadata();
  } catch {
    throw new ImageRejected("预览图无效");
  }
}

export async function validOriginal(data: Buffer): Promise<".png" | ".jpg"> {
  if (!data.length) throw new ImageRejected("原图是空的");
  if (data.length > MAX_BYTES) throw new ImageRejected("原图超过 40MB");
  let meta: sharp.Metadata;
  try {
    meta = await sharp(data, { failOn: "error" }).metadata();
  } catch {
    throw new ImageRejected("无法读取原图");
  }
  if (meta.format !== "jpeg" && meta.format !== "png") throw new ImageRejected("原图只接受 JPEG 或 PNG");
  const width = meta.width ?? 0;
  const height = meta.height ?? 0;
  if (width < 1 || height < 1 || width * height > MAX_PIXELS) throw new ImageRejected("原图尺寸无效或像素过多");
  return meta.format === "png" ? ".png" : ".jpg";
}

export async function inspectUpload(data: Buffer): Promise<{ width: number; height: number }> {
  if (!data.length) throw new ImageRejected("文件是空的");
  if (data.length > MAX_BYTES) throw new ImageRejected("文件超过 40MB");
  let meta: sharp.Metadata;
  try {
    meta = await sharp(data, { failOn: "error" }).metadata();
  } catch {
    throw new ImageRejected("无法读取图片，请上传 JPEG 或 PNG");
  }
  if (meta.format !== "jpeg" && meta.format !== "png") throw new ImageRejected("只接受 JPEG 或 PNG");
  const width = meta.width ?? 0;
  const height = meta.height ?? 0;
  if (width < 1 || height < 1 || width * height > MAX_PIXELS) throw new ImageRejected("图片尺寸无效或像素过多");
  return { width, height };
}

export async function writePreview(data: Buffer, previewPath: string): Promise<void> {
  await mkdir(path.dirname(previewPath), { recursive: true });
  await sharp(data, { failOn: "error" })
    .resize({ width: 960, height: 960, fit: "inside", withoutEnlargement: true })
    .flatten({ background: { r: 0, g: 0, b: 0 } })
    .jpeg({ quality: 80 })
    .toFile(previewPath);
}
