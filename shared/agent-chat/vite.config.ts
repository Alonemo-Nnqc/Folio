import { defineConfig, type Plugin } from "vite";

// KaTeX lists each font as woff2, woff and ttf; both WebKit and WebView2 read woff2, so only those are kept (and inlined).
function woff2Only(): Plugin {
  return {
    name: "folio-katex-woff2-only",
    enforce: "pre",
    transform(code, id) {
      if (!id.includes("katex") || !id.endsWith(".css")) return null;
      return code.replace(/,\s*url\([^)]*\.woff\)\s*format\("woff"\)/g, "").replace(/,\s*url\([^)]*\.ttf\)\s*format\("truetype"\)/g, "");
    },
  };
}

// One script and one stylesheet (fonts inlined), for the macOS app's WKWebView; Windows imports the source.
export default defineConfig({
  plugins: [woff2Only()],
  build: {
    lib: { entry: "src/index.ts", name: "FolioChat", formats: ["iife"], fileName: () => "agent-chat.js" },
    outDir: "dist",
    emptyOutDir: true,
    target: "safari16",
    cssCodeSplit: false,
    assetsInlineLimit: 10_000_000,
    rollupOptions: { output: { assetFileNames: "agent-chat[extname]" } },
  },
});
