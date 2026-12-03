// A figure tour's figure (CHAT-20), cut out of the paper's PDF with pdf.js: the part of the page the figure takes,
// found from the words printed in it (its parts' anchors) and its caption, as an image, with where each mark goes.
// The same rules as macOS (ChatFigureLayout.swift, CitationLocator.swift, ChatFigure.swift).
import type { FigureResult } from "@folio/agent-chat";
import { getState } from "../store";
import { t } from "../i18n";

interface Rect { x: number; y: number; w: number; h: number }
const union = (a: Rect, b: Rect): Rect => {
  const x = Math.min(a.x, b.x), y = Math.min(a.y, b.y);
  return { x, y, w: Math.max(a.x + a.w, b.x + b.w) - x, h: Math.max(a.y + a.h, b.y + b.h) - y };
};
const intersects = (a: Rect, b: Rect) => a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h;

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

function layout(candidates: Rect[][], caption: Rect | null, page: Rect): { region: Rect; anchors: (Rect | null)[] } {
  const mid = (r: Rect) => ({ x: r.x + r.w / 2, y: r.y + r.h / 2 });
  const chosen: (Rect | null)[] = candidates.map((c) => (c.length === 1 ? c[0] : null));
  const settled = chosen.filter((r): r is Rect => !!r);
  const center = caption ? { x: caption.x + caption.w / 2, y: caption.y + caption.h + page.h * 0.15 }
    : settled.length ? { x: settled.reduce((s, r) => s + mid(r).x, 0) / settled.length, y: settled.reduce((s, r) => s + mid(r).y, 0) / settled.length } : null;
  candidates.forEach((places, i) => {
    if (places.length < 2) return;
    chosen[i] = center ? places.reduce((best, r) => (Math.hypot(mid(r).x - center.x, mid(r).y - center.y) < Math.hypot(mid(best).x - center.x, mid(best).y - center.y) ? r : best)) : places[0];
  });
  if (caption) chosen.forEach((r, i) => { if (r && (r.y + r.h < caption.y - 4 || r.y > caption.y + caption.h + page.h * 0.6)) chosen[i] = null; });
  const found = chosen.filter((r): r is Rect => !!r);
  let region: Rect;
  if (found.length) {
    region = found.reduce(union);
    region = { x: region.x - page.w * 0.06, y: region.y - page.h * 0.045, w: region.w + page.w * 0.12, h: region.h + page.h * 0.09 };
    const top = caption ? caption.y + caption.h : 0;
    if (caption && top <= region.y + page.h * 0.05 && region.y - top < page.h * 0.3) {
      const x = Math.min(region.x, caption.x - 6), right = Math.max(region.x + region.w, caption.x + caption.w + 6);
      region = { x, y: top + 2, w: right - x, h: region.y + region.h - top - 2 };
    }
  } else if (caption) {
    const wide = caption.w > page.w * 0.45;
    const x = wide ? page.x + page.w * 0.06 : caption.x - 6;
    region = { x, y: caption.y + caption.h + 2, w: wide ? page.w * 0.88 : Math.min(page.w * 0.48, page.x + page.w - x), h: page.h * 0.38 };
  } else {
    region = page;
  }
  const x = Math.max(region.x, page.x), y = Math.max(region.y, page.y);
  region = { x, y, w: Math.min(region.x + region.w, page.x + page.w) - x, h: Math.min(region.y + region.h, page.y + page.h) - y };
  if (region.w < 20 || region.h < 20) region = page;
  return { region, anchors: chosen.map((r) => (r && intersects(r, region) ? r : null)) };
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
    return { error: t("没能取出这张图") + (error instanceof Error ? `（${error.message}）` : "") };
  }
}

/** The same, from the PDF at `url`. */
export async function cutFigureFrom(url: string, pageNumber: number, figure: string | null, anchors: string[][]): Promise<FigureResult> {
  {
    const pdfjsLib = await library();
    const loading = pdfjsLib.getDocument({ url, cMapUrl: "/pdfjs/cmaps/", cMapPacked: true, standardFontDataUrl: "/pdfjs/standard_fonts/" });
    const pdf = await loading.promise;
    if (pageNumber < 1 || pageNumber > pdf.numPages) { await loading.destroy(); return { error: t("PDF 没有第 %lld 页", pageNumber) }; }
    const page = await pdf.getPage(pageNumber);
    const [x0, y0, x1, y1] = page.view as number[];
    const box: Rect = { x: x0, y: y0, w: x1 - x0, h: y1 - y0 };

    // The page's text, and the box of each piece of it (PDF coordinates, y up).
    const content = await page.getTextContent();
    let text = "";
    const pieces: { from: number; to: number; rect: Rect }[] = [];
    for (const item of content.items as { str?: string; transform: number[]; width: number; height: number }[]) {
      if (!item.str) continue;
      const [a, b, , d, e, f] = item.transform;
      const size = Math.hypot(a, b) || Math.abs(d) || item.height;
      // Turned a quarter (labels written upwards): its width runs up the page.
      const rect: Rect = Math.abs(b) > Math.abs(a) ? { x: e - size, y: f, w: size, h: item.width } : { x: e, y: f - size * 0.2, w: item.width, h: size };
      pieces.push({ from: text.length, to: text.length + item.str.length, rect });
      text += item.str + " ";
    }
    const rectOf = ([from, to]: [number, number]): Rect | null => {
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
    // Every label on its own; each part is then the union of its labels that were found.
    const flat = anchors.flatMap((words, part) => words.map((w) => ({ part, w })));
    const candidates = flat.map(({ w }) => occurrences(w, text).map(rectOf).filter((r): r is Rect => !!r));
    let caption: Rect | null = null;
    if (figure) {
      const number = /\d+[a-z]?/.exec(figure)?.[0];
      const forms = number ? [`Figure ${number}`, `Fig. ${number}`, `Fig ${number}`, `图 ${number}`] : [figure];
      outer: for (const form of forms) {
        const lower = text.toLowerCase(), wanted = form.toLowerCase();
        for (let at = lower.indexOf(wanted); at >= 0; at = lower.indexOf(wanted, at + 1)) {
          const after = text.slice(at + form.length, at + form.length + 3).trim();
          const rect = rectOf([at, at + form.length]);
          if (!caption) caption = rect;
          if (/^[:.：|]/.test(after)) { caption = rect; break outer; }
        }
      }
    }
    const { region, anchors: placed } = layout(candidates, caption, box);

    // The region as an image, about 1400 pixels across.
    const scale = Math.min(2.5, Math.max(1, 1400 / region.w));
    const viewport = page.getViewport({ scale });
    // PDF points to the viewport's pixels (y down), by its transform.
    const [ta, tb, tc, td, te, tf] = viewport.transform as number[];
    const point = (x: number, y: number) => [ta * x + tc * y + te, tb * x + td * y + tf];
    const [vx0, vy0] = point(region.x, region.y), [vx1, vy1] = point(region.x + region.w, region.y + region.h);
    const left = Math.min(vx0, vx1), top = Math.min(vy0, vy1);
    const canvas = document.createElement("canvas");
    canvas.width = Math.round(Math.abs(vx1 - vx0));
    canvas.height = Math.round(Math.abs(vy1 - vy0));
    const context = canvas.getContext("2d")!;
    context.fillStyle = "#fff";
    context.fillRect(0, 0, canvas.width, canvas.height);
    await page.render({ canvasContext: context, viewport, transform: [1, 0, 0, 1, -left, -top] }).promise;
    const parts: (Rect | null)[] = anchors.map(() => null);
    flat.forEach(({ part }, i) => { const r = placed[i]; if (r) parts[part] = parts[part] ? union(parts[part]!, r) : r; });
    // Where each part's labels are in the picture (from its top left); the transcript finds the box around them.
    const labels = parts.map((r) => (r ? { x: (r.x - region.x) / region.w, y: 1 - (r.y + r.h - region.y) / region.h, w: r.w / region.w, h: r.h / region.h } : null));
    // The document's worker and memory go with its loading task.
    await loading.destroy();
    return { src: canvas.toDataURL("image/jpeg", 0.88), width: canvas.width, height: canvas.height, labels };
  }
}
