import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";
import { canonicalLocalhost } from "../../tools/frontend/vite-local";
import { fileURLToPath } from "node:url";
export default defineConfig({
  root: fileURLToPath(new URL(".", import.meta.url)),
  envDir: "../..",
  plugins: [canonicalLocalhost(5174), react()],
  server: {
    host: "127.0.0.1",
    port: 5174,
    strictPort: true,
    proxy: { "/v1": { target: "http://127.0.0.1:8001", changeOrigin: false } },
  },
  build: { outDir: "../../dist/portal", emptyOutDir: true },
  worker: { format: "es" },
});
