export function nowStamp(date = new Date()): string {
  return date.toISOString().replace(/\.\d{3}Z$/, "Z");
}

export function parseInstant(value: unknown): Date {
  let text = String(value ?? "").trim();
  if (!text) throw new Error("bad time");
  if (text.endsWith("Z")) text = `${text.slice(0, -1)}+00:00`;
  if (!/[zZ]$/.test(text) && !/[+-]\d{2}:\d{2}$/.test(text) && !/[+-]\d{4}$/.test(text)) {
    text = `${text}+00:00`;
  }
  const date = new Date(text);
  if (Number.isNaN(date.getTime())) throw new Error("bad time");
  return date;
}
