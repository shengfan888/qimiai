import type { Plugin } from "vite";
// OIDC uses host-only cookies and localhost redirect URIs in the bundled realm.
export function canonicalLocalhost(port: number): Plugin {
  return {
    name: "fde-local-origin",
    configureServer(server) {
      server.middlewares.use((req, res, next) => {
        if (/^(127\.0\.0\.1|\[::1\]):/.test(req.headers.host || "")) {
          res.statusCode = 307;
          res.setHeader(
            "Location",
            `http://localhost:${port}${req.url || "/"}`,
          );
          res.end();
        } else next();
      });
    },
  };
}
