export function pythonDumps(value: unknown, indent = 0): string {
  return dump(value, indent, 0);
}

function dump(value: unknown, indent: number, level: number): string {
  if (value === null) return "null";
  if (typeof value === "boolean") return value ? "true" : "false";
  if (typeof value === "number") {
    if (!Number.isFinite(value)) throw new Error("invalid number");
    return JSON.stringify(value);
  }
  if (typeof value === "string") return JSON.stringify(value);
  const newline = indent > 0;
  const pad = newline ? `\n${" ".repeat(indent * (level + 1))}` : "";
  const end = newline ? `\n${" ".repeat(indent * level)}` : "";
  const gap = newline ? `,${pad}` : ", ";
  if (Array.isArray(value)) {
    if (value.length === 0) return "[]";
    return `[${pad}${value.map((item) => dump(item, indent, level + 1)).join(gap)}${end}]`;
  }
  if (typeof value === "object") {
    const entries = Object.entries(value as Record<string, unknown>);
    if (entries.length === 0) return "{}";
    const body = entries.map(([key, item]) => `${JSON.stringify(key)}: ${dump(item, indent, level + 1)}`);
    return `{${pad}${body.join(gap)}${end}}`;
  }
  throw new Error("invalid json");
}
