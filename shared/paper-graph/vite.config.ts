import { defineConfig } from "vite";

// One script and one stylesheet for the macOS app's WKWebView; Windows imports the source.
export default defineConfig({
  build: {
    lib: { entry: "src/index.ts", name: "FolioGraph", formats: ["iife"], fileName: () => "paper-graph.js" },
    outDir: "dist",
    emptyOutDir: true,
    target: "safari16",
    cssCodeSplit: false,
    rollupOptions: { output: { assetFileNames: "paper-graph[extname]" } },
  },
});
