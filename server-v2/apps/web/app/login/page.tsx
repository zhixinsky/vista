"use client";

import { FormEvent, useState } from "react";
import { useRouter } from "next/navigation";
import { ApiError } from "../../lib/api";
import {
  Banner,
  Button,
  controlClass,
  Field,
  Panel,
} from "../../components/ui";

export default function LoginPage() {
  const router = useRouter();
  const [username, setUsername] = useState("admin");
  const [password, setPassword] = useState("");
  const [error, setError] = useState("");
  const [pending, setPending] = useState(false);

  async function onSubmit(event: FormEvent) {
    event.preventDefault();
    setPending(true);
    setError("");
    try {
      const response = await fetch("/api/admin/login", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ username, password }),
      });
      const body = (await response.json()) as {
        detail?: string;
        csrf?: string;
      };
      if (!response.ok || !body.csrf)
        throw new ApiError(body.detail || "登录失败", response.status);
      sessionStorage.setItem("carvista_csrf", body.csrf);
      router.push("/overview");
    } catch (caught) {
      setError(caught instanceof Error ? caught.message : "登录失败");
      setPending(false);
    }
  }

  return (
    <main className="grid min-h-screen place-items-center px-4">
      <Panel className="w-full max-w-sm p-8">
        <h1 className="text-xl font-semibold">CarVista</h1>
        <p className="mt-1 text-sm text-[var(--muted)]">管理后台</p>
        <form onSubmit={onSubmit} className="mt-6 space-y-4">
          <Field label="账号">
            <input
              className={controlClass}
              value={username}
              onChange={(event) => setUsername(event.target.value)}
              autoComplete="username"
            />
          </Field>
          <Field label="密码">
            <input
              className={controlClass}
              type="password"
              value={password}
              onChange={(event) => setPassword(event.target.value)}
              autoComplete="current-password"
            />
          </Field>
          {error ? <Banner>{error}</Banner> : null}
          <Button
            tone="primary"
            className="w-full"
            disabled={pending}
            type="submit"
          >
            {pending ? "正在登录" : "登录"}
          </Button>
        </form>
      </Panel>
    </main>
  );
}
