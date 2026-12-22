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
// The parts of a page's contents are read as one, with nothing in between: "q 612 0 0 792 0" and "0 cm /Im0 Do", which some
// scanners write apart, make "00 cm", and the page is blank. They are divided by a line break instead, as other readers do.
const worker = join(out, "build/pdf.worker.min.mjs");
const joined = /(\w)=(\w)\+(\w)\.length;this\.ensureBuffer\(\1\)\.set\(\3,\2\);this\.bufferLength=\1\}getBaseStreams\(\)/g;
code = readFileSync(worker, "utf8");
if (code.match(joined)?.length !== 1) throw new Error("pdf.js changed: StreamsSequenceStream.readBlock not found in pdf.worker.min.mjs");
code = code.replace(joined, "$1=$2+$3.length+1,b=this.ensureBuffer($1);b.set($3,$2);b[$1-1]=10;this.bufferLength=$1}getBaseStreams()");
// The text of a page comes in runs, which say where they start and how wide they are. For selecting letters, the reader needs
// to know where each one is (text-selection.mjs): `at` lists of every glyph what it says and where it starts and ends, and
// the run's style names its font. Only with `disableNormalization`, where the glyphs are the text as it is.
const place = "getCurrentTextTransform()";
for (const [what, from, to] of [
  ["textContentItem", /(\w=\{initialized:!1,str:\[\],)(?=totalWidth:0)/g, "$1at:[],"],
  ["ensureTextContentItem", /(\.styles\[\w\]=\{)(fontFamily:(\w)\.fallbackName,)/g, "$1name:$3.name,$2"],
  ["runBidiTransform", /(function runBidiTransform\((\w)\)\{let \w=\2\.str\.join\(""\);(\w)\|\|.{1,900}?return\{str:\w\.str,)/g, "$1at:$3?$2.at:void 0,"],
  ["flushTextContentItem", /(\w)(\.initialized=!1;)\1\.str\.length=0/g, "$1$2$1.str.length=0;$1.at=[]"],
  ["addFakeSpaces", /(resetLastChars\(\);(\w)\.str\.push\(" "\);)/g, '$1$2.at.push(" ",0,0,0,0);'],
  ["buildTextContentItem, before a glyph", /(const \w=ensureTextContentItem\(\))(;\w\.isZeroWidthDiacritic&&)/g, `$1,$$at=${place}$2`],
  ["buildTextContentItem, after it", /(const (\w)=\w\.unicode;)if\(saveLastChar\(\2\)\)\{(\w)\.str\.push\(" "\);/g,
    `$1const $$end=${place};if(saveLastChar($2)){$3.str.push(" ");$3.at.push(" ",0,0,0,0);`],
  ["buildTextContentItem, its character", /(\w\|\|(\w)\.str\.push\((\w)\);)/g, "$1$2.at.push($3,$$at[4],$$at[5],$$end[4],$$end[5]);"],
]) {
  if (code.match(from)?.length !== 1) throw new Error(`pdf.js changed: ${what} not found in pdf.worker.min.mjs`);
  code = code.replace(from, to);
}
writeFileSync(worker, code);
// Its stylesheet is written with CSS nesting as Chromium 120 reads it: older runtimes drop some of those rules (the text
// layer then sits beside the words, and selections with it). esbuild, which comes with Vite, writes it out flat.
const esbuild = createRequire(createRequire(import.meta.url).resolve("vite"))("esbuild");
const css = join(out, "web/pdf_viewer.css");
writeFileSync(css, (await esbuild.transform(readFileSync(css, "utf8"), { loader: "css", target: "chrome112" })).code);
cpSync(join(legacy, "web/images"), join(out, "web/images"), { recursive: true });
for (const d of ["cmaps", "standard_fonts", "wasm"]) if (existsSync(join(pkg, d))) cpSync(join(pkg, d), join(out, d), { recursive: true });
