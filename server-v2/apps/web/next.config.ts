import type { NextConfig } from "next";

const nextConfig: NextConfig = {
  agentRules: false,
  experimental: { proxyClientMaxBodySize: "513mb", proxyTimeout: 900_000 },
  async rewrites() {
    const api = process.env.API_PROXY_URL || "http://127.0.0.1:8787";
    return [
      { source: "/api/:path*", destination: `${api}/api/:path*` },
      { source: "/v1/:path*", destination: `${api}/v1/:path*` },
    ];
  },
};

export default nextConfig;
