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

/** Where to look for the whole drawing (ChatFigureLayout.searchArea): above the caption, as wide as the text when
 *  the caption is, else around the labels; up to a quarter page above them. */
function searchArea(labels: Rect, caption: Rect | null, page: Rect): Rect | null {
  if (!caption || caption.y + caption.h > labels.y + page.h * 0.05) return null;
  const margin = page.w * 0.04;
  const wide = caption.w > page.w * 0.45 || labels.w > page.w * 0.45;
  const minX = wide ? page.x + margin : Math.max(page.x + margin, Math.min(labels.x, caption.x) - page.w * 0.22);
  const maxX = wide ? page.x + page.w - margin : Math.min(page.x + page.w - margin, Math.max(labels.x + labels.w, caption.x + caption.w) + page.w * 0.22);
  const top = Math.min(page.y + page.h - page.h * 0.03, labels.y + labels.h + page.h * 0.25);
  const bottom = caption.y + caption.h + 1;
  const area = { x: minX, y: bottom, w: maxX - minX, h: top - bottom };
  return area.w > 20 && area.h > 20 ? area : null;
}

/** The drawing in `area` from its ink (one pixel a point, rows from the top): ChatFigureLayout.fit. */
/** Text that fills its rect as a paragraph does (ChatFigureLayout.readsAsParagraph). */
const readsAsParagraph = (letters: number, r: Rect) => letters >= 25 && letters >= 0.012 * r.w * r.h;

function fit(area: Rect, labels: Rect, caption: Rect, page: Rect, ink: { width: number; height: number; mark: Uint8Array },
             isBodyText: (r: Rect) => boolean = () => true): Rect {
  const wide = caption.w > page.w * 0.45 || labels.w > page.w * 0.45;
  const top0 = area.y + area.h;
  const core = { x0: Math.max(0, Math.floor(labels.x - area.x)), x1: Math.min(ink.width - 1, Math.floor(labels.x + labels.w - area.x)),
    y0: Math.max(0, Math.floor(top0 - (labels.y + labels.h))), y1: Math.min(ink.height - 1, Math.floor(top0 - labels.y)) };
  if (core.x0 > core.x1 || core.y0 > core.y1) return labels;
  const row = (y: number, x0: number, x1: number) => { for (let x = x0; x <= x1; x++) if (ink.mark[y * ink.width + x]) return true; return false; };
  const column = (x: number, y0: number, y1: number) => { for (let y = y0; y <= y1; y++) if (ink.mark[y * ink.width + x]) return true; return false; };
  const span = [Math.max(0, core.x0 - 20), Math.min(ink.width - 1, core.x1 + 20)];
  let top = core.y0, blank = 0;
  for (let y = core.y0 - 1; y >= 0;) {
    if (row(y, span[0], span[1])) { top = y; blank = 0; y--; continue; }
    if (++blank < 10) { y--; continue; }
    // A blank band: what is above it — the text before the figure, or more of the figure (its rows of panels)?
    let next = -1;
    for (let r = y - 1; r >= 0; r--) if (row(r, span[0], span[1])) { next = r; break; }
    if (next < 0) break;
    let bandTop = next, gap = 0;
    for (let r = next; r >= 0; r--) { if (row(r, span[0], span[1])) { bandTop = r; gap = 0; } else if (++gap >= 6) break; }
    if (isBodyText({ x: area.x + span[0], y: top0 - (next + 1), w: span[1] - span[0] + 1, h: next - bandTop + 1 })) break;
    blank = 0;
    y = next;
  }
  let bottom = core.y1;
  for (let y = ink.height - 1; y > core.y1; y--) if (row(y, span[0], span[1])) { bottom = y; break; }
  let left = core.x0, right = core.x1;
  if (wide) {
    for (let x = 0; x < ink.width; x++) if (column(x, top, bottom)) { left = Math.min(left, x); break; }
    for (let x = ink.width - 1; x >= 0; x--) if (column(x, top, bottom)) { right = Math.max(right, x); break; }
  } else {
    blank = 0;
    for (let x = core.x0 - 1; x >= 0; x--) { if (column(x, top, bottom)) { left = x; blank = 0; } else if (++blank >= 14) break; }
    blank = 0;
    for (let x = core.x1 + 1; x < ink.width; x++) { if (column(x, top, bottom)) { right = x; blank = 0; } else if (++blank >= 14) break; }
  }
  let fitted = union({ x: area.x + left, y: top0 - (bottom + 1), w: right - left + 1, h: bottom - top + 1 }, labels);
  fitted = { x: fitted.x - 5, y: fitted.y - 5, w: fitted.w + 10, h: fitted.h + 10 };
  const x = Math.max(fitted.x, page.x), y = Math.max(fitted.y, page.y);
  return { x, y, w: Math.min(fitted.x + fitted.w, page.x + page.w) - x, h: Math.min(fitted.y + fitted.h, page.y + page.h) - y };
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
    const laid = layout(candidates, caption, box);
    let region = laid.region;
    const parts: (Rect | null)[] = anchors.map(() => null);
    flat.forEach(({ part }, i) => { const r = laid.anchors[i]; if (r) parts[part] = parts[part] ? union(parts[part]!, r) : r; });

    // A part of the page as a canvas, `scale` pixels a point.
    const draw = async (rect: Rect, scale: number) => {
      const viewport = page.getViewport({ scale });
      // PDF points to the viewport's pixels (y down), by its transform.
      const [ta, tb, tc, td, te, tf] = viewport.transform as number[];
      const point = (x: number, y: number) => [ta * x + tc * y + te, tb * x + td * y + tf];
      const [vx0, vy0] = point(rect.x, rect.y), [vx1, vy1] = point(rect.x + rect.w, rect.y + rect.h);
      const left = Math.min(vx0, vx1), top = Math.min(vy0, vy1);
      const canvas = document.createElement("canvas");
      canvas.width = Math.max(1, Math.round(Math.abs(vx1 - vx0)));
      canvas.height = Math.max(1, Math.round(Math.abs(vy1 - vy0)));
      const context = canvas.getContext("2d", { willReadFrequently: scale === 1 })!;
      context.fillStyle = "#fff";
      context.fillRect(0, 0, canvas.width, canvas.height);
      await page.render({ canvasContext: context, viewport, transform: [1, 0, 0, 1, -left, -top] }).promise;
      return { canvas, context };
    };
    // The whole drawing, not just around its labels: its legend and titles at the sides, no text above it.
    const found = parts.filter((r): r is Rect => !!r);
    const core = found.length ? found.reduce(union) : null;
    const area = core ? searchArea(core, caption, box) : null;
    if (core && caption && area) {
      const { canvas, context } = await draw(area, 1);
      const data = context.getImageData(0, 0, canvas.width, canvas.height).data;
      const mark = new Uint8Array(canvas.width * canvas.height);
      for (let i = 0; i < mark.length; i++) mark[i] = data[i * 4] * 0.299 + data[i * 4 + 1] * 0.587 + data[i * 4 + 2] * 0.114 < 235 ? 1 : 0;
      region = fit(area, core, caption, box, { width: canvas.width, height: canvas.height, mark }, (band) => {
        const letters = pieces.filter((p) => intersects(p.rect, band)).reduce((n, p) => n + (text.slice(p.from, p.to).match(/[\p{L}\p{N}]/gu)?.length ?? 0), 0);
        return readsAsParagraph(letters, band);
      });
    }

    // The region as an image, about 1400 pixels across.
    const { canvas } = await draw(region, Math.min(2.5, Math.max(1, 1400 / region.w)));
    // Where each part's labels are in the picture (from its top left); the transcript finds the box around them.
    const labels = parts.map((r) => (r ? { x: (r.x - region.x) / region.w, y: 1 - (r.y + r.h - region.y) / region.h, w: r.w / region.w, h: r.h / region.h } : null));
    // The document's worker and memory go with its loading task.
    await loading.destroy();
    return { src: canvas.toDataURL("image/jpeg", 0.88), width: canvas.width, height: canvas.height, labels };
  }
}
