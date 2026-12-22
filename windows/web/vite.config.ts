import { defineConfig, type Plugin } from "vite";
import react from "@vitejs/plugin-react";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";

// Development in a plain browser: the sample paper the reader opens there (src/dev/), served from dev/ rather than
// public/, so that no build ships it.
function devSample(): Plugin {
  const file = fileURLToPath(new URL("./dev/sample.pdf", import.meta.url));
  return {
    name: "folio-dev-sample",
    apply: "serve",
    configureServer(server) {
      server.middlewares.use("/__dev__", (req, res, next) => {
        if (!req.url?.startsWith("/sample.pdf")) return next();
        res.setHeader("Content-Type", "application/pdf");
        try { res.end(readFileSync(file)); }
        catch { res.statusCode = 404; res.end("dev/sample.pdf is missing: run node dev/make-sample-pdf.mjs"); }
      });
    },
  };
}

// The build lands in the desktop project; WebView2 serves it from a virtual host, so paths stay relative.
export default defineConfig({
  plugins: [react(), devSample()],
  base: "./",
  build: { outDir: "../src/Folio.Desktop/wwwroot", emptyOutDir: true, target: "chrome112", chunkSizeWarningLimit: 1500, assetsInlineLimit: 0 },
  server: { port: 5199, strictPort: true },
});
