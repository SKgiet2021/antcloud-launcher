import type { NextConfig } from "next";

const nextConfig: NextConfig = {
  // Static export: `npm run build` emits a self-contained out/ that the
  // WebView2 shell (or any static file server) can host. `next dev` is
  // unaffected and remains the development workflow.
  output: "export",
  reactStrictMode: false,
  allowedDevOrigins: ["space-z.ai"],
};

export default nextConfig;
