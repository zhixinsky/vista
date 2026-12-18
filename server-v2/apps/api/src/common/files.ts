import { statSync } from "node:fs";
import path from "node:path";

export function safeFile(root: string, stored: string | null | undefined): string | null {
  if (!stored) return null;
  const file = path.resolve(stored);
  const base = path.resolve(root);
  const relative = path.relative(base, file);
  if (relative.startsWith("..") || path.isAbsolute(relative)) return null;
  try {
    if (!statSync(file).isFile()) return null;
  } catch {
    return null;
  }
  return file;
}

export function assetMediaType(filePath: string): string {
  const ext = path.extname(filePath).toLowerCase();
  return ext === ".jpg" || ext === ".jpeg" ? "image/jpeg" : "image/png";
}

export function shareMediaType(filePath: string): string {
  return path.extname(filePath).toLowerCase() === ".png" ? "image/png" : "image/jpeg";
}
