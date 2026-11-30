import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";
import { canonicalLocalhost } from "../../tools/frontend/vite-local";
import { fileURLToPath } from "node:url";
export default defineConfig({
  root: fileURLToPath(new URL(".", import.meta.url)),
  envDir: "../..",
  plugins: [canonicalLocalhost(5173), react()],
  server: {
    host: "127.0.0.1",
    port: 5173,
    strictPort: true,
    proxy: { "/v1": { target: "http://127.0.0.1:8000", changeOrigin: false } },
  },
  build: { outDir: "../../dist/web", emptyOutDir: true },
  worker: { format: "es" },
});
