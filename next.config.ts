import type { NextConfig } from "next";

const securityHeaders = [
  { key: "X-Content-Type-Options", value: "nosniff" },
  { key: "X-Frame-Options", value: "DENY" },
  { key: "Referrer-Policy", value: "strict-origin-when-cross-origin" },
  { key: "Permissions-Policy", value: "camera=(), microphone=(), geolocation=()" },
];

const nextConfig: NextConfig = {
  // Every page in this app depends on the signed-in user, so we keep classic
  // request-time rendering instead of Cache Components' static shells.
  cacheComponents: false,
  poweredByHeader: false,
  // IPL: no ONNX/Transformers/SigLIP anymore, so no native include is needed. Only the root sharp (glibc linux-x64 libvips)
  // is traced; Vercel Functions run on glibc (Amazon Linux), so the musl sharp/libvips prebuilds are never loaded there.
  outputFileTracingExcludes: {
    "/*": [
      "./node_modules/@img/sharp-libvips-linuxmusl-x64/**",
      "./node_modules/@img/sharp-linuxmusl-x64/**",
    ],
  },
  turbopack: {
    rules: {
      "*.css": {
        loaders: ["@tailwindcss/turbopack"],
        as: "*.css",
      },
    },
  },
  async headers() {
    return [{ source: "/:path*", headers: securityHeaders }];
  },
};

export default nextConfig;
