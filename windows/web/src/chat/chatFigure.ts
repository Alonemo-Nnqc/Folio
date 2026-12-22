// A figure tour's figure (CHAT-20), cut out of the paper's PDF with pdf.js: the part of the page the figure takes,
// found from the words printed in it (its parts' anchors) and its caption, as an image, with where each label is.
// The same rules as macOS (ChatFigureFinder.swift, CitationLocator.swift, ChatFigure.swift); figureLayout.ts has the geometry.
import type { FigureResult } from "@folio/agent-chat";
import { getState } from "../store";
import { t } from "../i18n";
import { captions, inkScale, insideWord, intersects, locate, readsAsParagraph, union, type Place, type Rect } from "./figureLayout";

// eslint-disable-next-line @typescript-eslint/no-explicit-any
let pdfjs: Promise<any> | null = null;
function library() {
  // An absolute URL: the dev server leaves it alone (it rewrites "/…" imports), the app serves it as is.
  const path = new URL("/pdfjs/build/pdf.min.mjs", location.href).href;
  pdfjs ??= import(/* @vite-ignore */ path).then((m) => {
    m.GlobalWorkerOptions.workerSrc = new URL("/pdfjs/build/pdf.worker.min.mjs", location.href).href;
    return m;
  });
  return pdfjs;
}

/** Letters and digits, lowercased, ligatures unfolded, each with the index of the text it came from. */
function normalized(text: string): { c: string; at: number }[] {
  const out: { c: string; at: number }[] = [];
  let at = 0;
  for (const ch of text) {
    for (const c of ch.normalize("NFKD").toLowerCase()) if (/[\p{L}\p{N}]/u.test(c) && !/\p{Mn}/u.test(c)) out.push({ c, at });
    at += ch.length;
  }
  return out;
}

/** Every place where `words` stand in `text` exactly: [start, end) indices of the text. */
function occurrences(words: string, text: string): [number, number][] {
  const needle = normalized(words).map((e) => e.c);
  if (!needle.length) return [];
  const hay = normalized(text);
  const found: [number, number][] = [];
  for (let i = 0; i + needle.length <= hay.length; i++) {
    let same = true;
    for (let k = 0; k < needle.length && same; k++) same = hay[i + k].c === needle[k];
    if (!same) continue;
    found.push([hay[i].at, hay[i + needle.length - 1].at + 1]);
    i += needle.length - 1;
  }
  return found;
}

/** Cuts the figure out of `itemId`'s PDF; never throws (an error is an answer too). */
export async function cutFigure(itemId: string | null, pageNumber: number, figure: string | null, anchors: string[][]): Promise<FigureResult> {
  try {
    const s = getState();
    const item = itemId ? s.items.get(itemId) : undefined;
    const file = item && ([...s.files.values()].find((f) => f.id === item.defaultFileId && f.isPdf) ?? [...s.files.values()].find((f) => f.itemId === item.id && f.isPdf));
    if (!file) return { error: t("这篇论文没有 PDF，取不出图") };
    return await cutFigureFrom(`https://folio.library/${file.path.split("/").map(encodeURIComponent).join("/")}`, pageNumber, figure, anchors);
  } catch (error) {
    return { error: error instanceof Error ? t("%@（%@）", t("没能取出这张图"), error.message) : t("没能取出这张图") };
  }
}

/** A page's text (a line of it on each line) and where it is, in points of the page as it is shown (a page may be turned
 *  a quarter), from its bottom left. */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function readPage(page: any) {
  const shown = page.getViewport({ scale: 1 });
  const [ta, tb, tc, td, te, tf] = shown.transform as number[];
  const toShown = (r: Rect): Rect => {
    const corners = [[r.x, r.y], [r.x + r.w, r.y + r.h]].map(([x, y]) => [ta * x + tc * y + te, shown.height - (tb * x + td * y + tf)]);
    const x = Math.min(corners[0][0], corners[1][0]), y = Math.min(corners[0][1], corners[1][1]);
    return { x, y, w: Math.abs(corners[1][0] - corners[0][0]), h: Math.abs(corners[1][1] - corners[0][1]) };
  };
  const content = await page.getTextContent();
  let text = "";
  const pieces: { from: number; to: number; rect: Rect }[] = [];
  for (const item of content.items as { str?: string; transform: number[]; width: number; height: number; hasEOL?: boolean }[]) {
    if (item.str) {
      const [a, b, , d, e, f] = item.transform;
      const size = Math.hypot(a, b) || Math.abs(d) || item.height;
      // Turned a quarter (labels written upwards): its width runs up the page (or down it).
      const rect: Rect = Math.abs(b) > Math.abs(a) ? { x: b > 0 ? e - size * 0.8 : e - size * 0.2, y: b > 0 ? f : f - item.width, w: size, h: item.width }
        : { x: e, y: f - size * 0.2, w: item.width, h: size };
      if (item.str.trim()) pieces.push({ from: text.length, to: text.length + item.str.length, rect: toShown(rect) });
      text += item.str;
    }
    if (item.hasEOL) text += "\n"; else if (item.str) text += " ";
  }
  const rectOf = (from: number, to: number): Rect | null => {
    const hit = pieces.filter((p) => p.to > from && p.from < to);
    if (!hit.length) return null;
    // Within one piece: the share of it the words take.
    if (hit.length === 1) {
      const p = hit[0], n = Math.max(p.to - p.from, 1), r = p.rect;
      const start = (Math.max(from, p.from) - p.from) / n, end = (Math.min(to, p.to) - p.from) / n;
      return r.h > r.w * 2 && r.w < 30 ? { x: r.x, y: r.y + r.h * start, w: r.w, h: r.h * (end - start) } : { x: r.x + r.w * start, y: r.y, w: r.w * (end - start), h: r.h };
    }
    return hit.map((p) => p.rect).reduce(union);
  };
  /** Whether the line right above (no more than a line's spacing away) is a paragraph's. */
  const continuesParagraph = (from: number): boolean => {
    const start = text.lastIndexOf("\n", from - 1) + 1;
    if (start < 1) return false;
    const stop = text.indexOf("\n", from), before = text.lastIndexOf("\n", start - 2) + 1;
    const line = rectOf(start, stop < 0 ? text.length : stop), above = rectOf(before, start - 1);
    if (!line || !above || above.y < line.y + line.h / 2 || above.y - (line.y + line.h) >= line.h * 0.6 || above.x >= line.x + line.w || above.x + above.w <= line.x) return false;
    return readsAsParagraph(text.slice(before, start - 1), above);
  };
  /** A few words of a line that reads as a paragraph's, or of the line after one (a paragraph's last is short). */
  const inBodyText = (from: number, to: number): boolean => {
    const start = text.lastIndexOf("\n", from - 1) + 1, next = text.indexOf("\n", to - 1), stop = next < 0 ? text.length : next;
    const line = rectOf(start, stop), words = text.slice(start, stop);
    if (line && (to - from) * 10 < words.trim().length * 6 && readsAsParagraph(words, line)) return true;
    return continuesParagraph(from);
  };
  return {
    text, rectOf, continuesParagraph, width: shown.width as number, height: shown.height as number,
    /** (Words as short as a letter are all over a page.) */
    places: (words: string): Place[] => occurrences(words, text).slice(0, 80).flatMap(([from, to]) => {
      const rect = rectOf(from, to);
      return rect ? [{ rect, doubtful: insideWord(text, from, to) || inBodyText(from, to) }] : [];
    }),
    /** What is printed in a part of the page: a piece counts by the share of it that is there. */
    textIn: (r: Rect) => pieces.filter((p) => intersects(p.rect, r)).map((p) => {
      const n = p.to - p.from, across = p.rect.h <= p.rect.w * 2 || p.rect.w >= 30;
      const [start, length, low, size] = across ? [p.rect.x, p.rect.w, r.x, r.w] : [p.rect.y, p.rect.h, r.y, r.h];
      const from = Math.max(0, Math.floor(((low - start) / (length || 1)) * n)), to = Math.min(n, Math.ceil(((low + size - start) / (length || 1)) * n));
      return text.slice(p.from + from, p.from + to);
    }).join(" "),
  };
}
type PageText = Awaited<ReturnType<typeof readPage>>;

/** Agents now and then give the page number printed on the paper, or a page that only mentions the figure: when the page
 *  has neither the caption nor half of the labels, the nearest one that has the caption and the most of them. */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function actualPage(pdf: any, figure: string, anchors: string[][], asked: number, askedText: string): Promise<number> {
  const words = anchors.filter((a) => a.length);
  const look = (text: string, always = false) => {
    const caption = Math.max(0, ...captions(figure, text).map((c) => c.score));
    if (!caption && !always) return { caption: 0, labels: 0 };
    return { caption, labels: words.filter((labels) => labels.some((l) => occurrences(l, text).some(([from, to]) => !insideWord(text, from, to)))).length };
  };
  const here = look(askedText, true);
  if (here.caption >= 2 || here.labels * 2 >= Math.max(words.length, 1)) return asked;
  let best = { page: asked, labels: here.labels };
  const others = Array.from({ length: pdf.numPages as number }, (_, i) => i + 1).filter((n) => n !== asked).sort((a, b) => Math.abs(a - asked) - Math.abs(b - asked));
  for (const other of others) {
    const page = await pdf.getPage(other);
    const content = await page.getTextContent();
    page.cleanup();
    const there = look((content.items as { str?: string; hasEOL?: boolean }[]).map((i) => (i.str ?? "") + (i.hasEOL ? "\n" : i.str ? " " : "")).join(""));
    if (there.caption > here.caption && there.labels > best.labels) best = { page: other, labels: there.labels };
  }
  return best.page;
}

/** The same, from the PDF at `url`. */
export async function cutFigureFrom(url: string, pageNumber: number, figure: string | null, anchors: string[][]): Promise<FigureResult> {
  const pdfjsLib = await library();
  const loading = pdfjsLib.getDocument({ url, cMapUrl: "/pdfjs/cmaps/", cMapPacked: true, standardFontDataUrl: "/pdfjs/standard_fonts/", wasmUrl: "/pdfjs/wasm/" });
  try {
    const pdf = await loading.promise;
    if (pageNumber < 1 || pageNumber > pdf.numPages) return { error: t("PDF 没有第 %lld 页", pageNumber) };
    let page = await pdf.getPage(pageNumber);
    let read: PageText = await readPage(page);
    const number = figure ? await actualPage(pdf, figure, anchors, pageNumber, read.text) : pageNumber;
    if (number !== pageNumber) { page = await pdf.getPage(number); read = await readPage(page); }
    const size = { w: read.width, h: read.height };

    // A part of the page as a canvas, `scale` pixels a point.
    const draw = async (rect: Rect, scale: number) => {
      const canvas = document.createElement("canvas");
      canvas.width = Math.max(1, Math.round(rect.w * scale));
      canvas.height = Math.max(1, Math.round(rect.h * scale));
      const context = canvas.getContext("2d", { willReadFrequently: scale <= 1 })!;
      context.fillStyle = "#fff";
      context.fillRect(0, 0, canvas.width, canvas.height);
      await page.render({ canvasContext: context, viewport: page.getViewport({ scale }), transform: [1, 0, 0, 1, -rect.x * scale, -(size.h - rect.y - rect.h) * scale] }).promise;
      return { canvas, context };
    };
    const small = await draw({ x: 0, y: 0, ...size }, inkScale(size.w, size.h));
    const data = small.context.getImageData(0, 0, small.canvas.width, small.canvas.height).data;
    const mark = new Uint8Array(small.canvas.width * small.canvas.height);
    for (let i = 0; i < mark.length; i++) mark[i] = data[i * 4] * 0.299 + data[i * 4 + 1] * 0.587 + data[i * 4 + 2] * 0.114 < 235 ? 1 : 0;

    // Every label on its own; each part is then the union of its labels that were found.
    const flat = anchors.flatMap((words, part) => words.map((w) => ({ part, w })));
    const lines = (figure ? captions(figure, read.text) : []).flatMap((c) => {
      const rect = read.rectOf(c.from, c.to);
      return rect && !read.continuesParagraph(c.from) ? [{ rect, score: c.score }] : [];
    });
    const { region, labels: found } = locate(flat.map(({ w }) => read.places(w)), lines, size, { width: small.canvas.width, height: small.canvas.height, mark }, read.textIn);
    const parts: (Rect | null)[] = anchors.map(() => null);
    flat.forEach(({ part }, i) => { const r = found[i]; if (r) parts[part] = parts[part] ? union(parts[part]!, r) : r; });

    // The region as an image, about 1400 pixels across.
    const { canvas } = await draw(region, Math.min(2.5, Math.max(1, 1400 / region.w)));
    // Where each part's labels are in the picture (from its top left); the transcript finds the box around them.
    const labels = parts.map((r) => (r ? { x: (r.x - region.x) / region.w, y: 1 - (r.y + r.h - region.y) / region.h, w: r.w / region.w, h: r.h / region.h } : null));
    return { src: canvas.toDataURL("image/jpeg", 0.88), width: canvas.width, height: canvas.height, labels, page: number,
             // From the page's top left, as the picture's own fractions are.
             crop: [region.x, size.h - region.y - region.h, region.w, region.h] };
  } finally {
    // The document's worker and memory go with its loading task.
    await loading.destroy();
  }
}
