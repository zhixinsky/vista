export class ApiError extends Error {
  constructor(
    message: string,
    readonly status: number,
  ) {
    super(message);
  }
}

export async function api<T>(path: string, init: RequestInit = {}): Promise<T> {
  const headers = new Headers(init.headers);
  const method = (init.method ?? "GET").toUpperCase();
  if (method !== "GET" && method !== "HEAD") {
    headers.set(
      "x-carvista-csrf",
      sessionStorage.getItem("carvista_csrf") ?? "",
    );
  }
  if (
    init.body &&
    !(init.body instanceof FormData) &&
    !headers.has("content-type")
  ) {
    headers.set("content-type", "application/json");
  }
  const response = await fetch(path, { ...init, headers });
  if (response.status === 401 && !path.endsWith("/login")) {
    window.location.assign("/login");
    throw new ApiError("未登录", 401);
  }
  const text = await response.text();
  let body: { detail?: unknown } = {};
  try {
    body = text ? JSON.parse(text) : {};
  } catch {
    throw new ApiError(
      response.status === 413
        ? "上传内容过大，请检查服务器上传限制"
        : "服务暂不可用，请稍后重试",
      response.status,
    );
  }
  if (!response.ok)
    throw new ApiError(
      detailMessage(body.detail, response.status),
      response.status,
    );
  return body as T;
}

function detailMessage(detail: unknown, status: number): string {
  if (typeof detail === "string" && detail) return detail;
  if (Array.isArray(detail)) return "请求字段无效";
  if (status === 403) return "页面已过期，请刷新后重试";
  return "请求失败";
}
