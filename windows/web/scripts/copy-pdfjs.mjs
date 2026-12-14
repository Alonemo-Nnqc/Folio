// pdf.js comes pinned from npm; only what the reader loads is copied next to it.
import { cpSync, mkdirSync, existsSync, rmSync, readFileSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const pkg = join(root, "node_modules/pdfjs-dist");
const out = join(root, process.argv[2] ?? "public", "pdfjs");
if (existsSync(out)) rmSync(out, { recursive: true });
mkdirSync(join(out, "build"), { recursive: true });
mkdirSync(join(out, "web"), { recursive: true });
// The legacy build: pdf.js transpiled and polyfilled for older browsers, so the reader works on the older WebView2 runtimes
// of computers whose updates are turned off (Folio asks for Chromium 112, the modern build for about 120; reader/compat.js adds what the legacy build
// still expects from later ones).
const legacy = join(pkg, "legacy");
for (const f of ["build/pdf.min.mjs", "build/pdf.worker.min.mjs", "web/pdf_viewer.mjs", "web/pdf_viewer.css"]) cpSync(join(legacy, f), join(out, f));
cpSync(join(pkg, "LICENSE"), join(out, "LICENSE"));
// Pages and their layers are sized with CSS round() (Chromium 125), written into their style as it is: an older runtime
// drops that, and the page is left with no height. There it is calc() instead (pixel snapping is all round() adds).
const lib = join(out, "build/pdf.min.mjs");
let code = readFileSync(lib, "utf8"), rounds = 0;
code = code.replace(/round\(down, var\(--total-scale-factor\) \* \$\{(\w+)\}px, var\(--scale-round-([xy])\)\)/g, (_, size, axis) => {
  rounds++;
  return "${globalThis.CSS?.supports?.(\"width: round(1.5px, 1px)\") === false ? `calc(var(--total-scale-factor) * ${" + size + "}px)` : `round(down, var(--total-scale-factor) * ${" + size + "}px, var(--scale-round-" + axis + "))`}";
});
if (rounds !== 2) throw new Error(`pdf.js changed: expected 2 round() page sizes in pdf.min.mjs, found ${rounds}`);
writeFileSync(lib, code);
// Its stylesheet is written with CSS nesting as Chromium 120 reads it: older runtimes drop some of those rules (the text
// layer then sits beside the words, and selections with it). esbuild, which comes with Vite, writes it out flat.
const esbuild = createRequire(createRequire(import.meta.url).resolve("vite"))("esbuild");
const css = join(out, "web/pdf_viewer.css");
writeFileSync(css, (await esbuild.transform(readFileSync(css, "utf8"), { loader: "css", target: "chrome112" })).code);
cpSync(join(legacy, "web/images"), join(out, "web/images"), { recursive: true });
for (const d of ["cmaps", "standard_fonts", "wasm"]) if (existsSync(join(pkg, d))) cpSync(join(pkg, d), join(out, d), { recursive: true });
