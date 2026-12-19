// Where a figure is on its page, for a figure tour (CHAT-20): from the places of the words printed in it (its parts'
// labels), its caption and the page's ink. Rects are in points of the page as it is shown, the origin at the bottom
// left, y going up. Port of macos/…/FolioChat/ChatFigureLayout.swift: the same rules and numbers.

export interface Rect { x: number; y: number; w: number; h: number }

/** A place where a label's words are. `doubtful`: in a line of body text, or inside a longer word: the figure's only
 *  when it turns out to be in the figure. */
export interface Place { rect: Rect; doubtful: boolean }

/** A line that may be the figure's caption, and how much it looks like one (`captions`). */
export interface Caption { rect: Rect; score: number }

/** The page drawn small (a pixel a point, fewer for a very large page): whether each pixel has ink, rows from the top. */
export interface Ink { width: number; height: number; mark: Uint8Array }

export const inkScale = (w: number, h: number) => Math.min(1, 1400 / Math.max(w, h, 1));

const right = (r: Rect) => r.x + r.w, top = (r: Rect) => r.y + r.h, midX = (r: Rect) => r.x + r.w / 2, midY = (r: Rect) => r.y + r.h / 2;
export const intersects = (a: Rect, b: Rect) => a.x < right(b) && b.x < right(a) && a.y < top(b) && b.y < top(a);
export const union = (a: Rect, b: Rect): Rect => {
  const x = Math.min(a.x, b.x), y = Math.min(a.y, b.y);
  return { x, y, w: Math.max(right(a), right(b)) - x, h: Math.max(top(a), top(b)) - y };
};
const unionAll = (rects: (Rect | null)[]): Rect | null => rects.reduce((all, r) => (all && r ? union(all, r) : all ?? r), null);
const clipped = (r: Rect, w: number, h: number): Rect => {
  const x = Math.max(r.x, 0), y = Math.max(r.y, 0);
  return { x, y, w: Math.min(right(r), w) - x, h: Math.min(top(r), h) - y };
};

/** `labels`: for each label, every place its words are on the page. `found`: the lines that may be the caption.
 *  `text`: the page's text in a rect. */
export function locate(labels: Place[][], found: Caption[], page: { w: number; h: number }, ink: Ink, text: (r: Rect) => string): { region: Rect; labels: (Rect | null)[] } {
  const reach = page.h * 0.85;
  const above = (r: Rect, c: Rect) => midY(r) > top(c) && r.y < top(c) + reach;
  const below = (r: Rect, c: Rect) => midY(r) < c.y && top(r) > c.y - reach;
  const sure = labels.map((places) => places.filter((p) => !p.doubtful).map((p) => p.rect));

  // The line that looks most like a caption; of several, the one with the most labels over it.
  const over = (c: Caption) => sure.filter((places) => places.some((r) => above(r, c.rect))).length;
  const caption = found.reduce<Caption | null>((best, c) => (!best || c.score > best.score || (c.score === best.score && over(c) > over(best)) ? c : best), null)?.rect ?? null;
  // Over its caption, as figures are, unless the labels are all under it.
  const under = !!caption && !sure.some((places) => places.some((r) => above(r, caption))) && sure.some((places) => places.some((r) => below(r, caption)));
  const beside = (r: Rect) => !caption || (under ? below(r, caption) : above(r, caption));

  // Each label once: the place nearest to the labels that are in one place only, else to the caption.
  const places = sure.map((all) => all.filter(beside));
  const settled = places.filter((all) => all.length === 1).map((all) => all[0]);
  const center = settled.length ? { x: settled.reduce((s, r) => s + midX(r), 0) / settled.length, y: settled.reduce((s, r) => s + midY(r), 0) / settled.length }
    : caption ? { x: midX(caption), y: under ? caption.y - page.h * 0.15 : top(caption) + page.h * 0.15 } : null;
  const distance = (r: Rect) => (center ? Math.hypot(midX(r) - center.x, midY(r) - center.y) : 0);
  const nearest = (all: Rect[]): Rect | null => all.reduce<Rect | null>((best, r) => (!best || distance(r) < distance(best) ? r : best), null);
  const chosen = places.map(nearest);

  let region: Rect | null = null;
  const core = unionAll(chosen);
  if (core) {
    region = extent(core, caption, under, page, ink, text);
  } else if (caption) {
    // No label is surely the figure's (a picture without words): what is over the caption.
    region = extent({ x: caption.x, y: top(caption), w: caption.w, h: 1 }, caption, false, page, ink, text);
    if (!region || region.h < 24 || region.w < 24) {
      const wide = isWide(caption, page);
      region = { x: wide ? page.w * 0.06 : caption.x - 6, y: top(caption) + 2, w: wide ? page.w * 0.88 : page.w * 0.48, h: page.h * 0.38 };
    }
  } else {
    const around = unionAll(labels.map((all) => nearest(all.map((p) => p.rect))));
    if (around) region = { x: around.x - page.w * 0.06, y: around.y - page.h * 0.045, w: around.w + page.w * 0.12, h: around.h + page.h * 0.09 };
  }
  let shown = clipped(region ?? { x: 0, y: 0, ...page }, page.w, page.h);
  if (!(shown.w >= 20 && shown.h >= 20)) shown = { x: 0, y: 0, ...page };

  // Words that might have been the text's are the figure's when they are in it.
  const inside = (r: Rect) => r.x >= shown.x - 1 && r.y >= shown.y - 1 && right(r) <= right(shown) + 1 && top(r) <= top(shown) + 1;
  return { region: shown, labels: chosen.map((r, i) => r ?? nearest(labels[i].map((p) => p.rect).filter(inside))).map((r) => (r && intersects(r, shown) ? r : null)) };
}

/** A caption as wide as the text, or centred on the page: its figure is as wide as the page's text. */
const isWide = (c: Rect, page: { w: number }) => c.w > page.w * 0.5 || Math.abs(midX(c) - page.w / 2) < page.w * 0.05;

/** A box of pixels, both ends included; rows from the top. */
interface Box { x0: number; x1: number; y0: number; y1: number }

/** The whole drawing around `core`: out from it in every direction over the page's ink. A blank band ends it only when
 *  what is beyond is not the figure's: a paragraph, a caption, the running head or foot, what is in the margin (a
 *  figure's panels have blank bands between them too). */
function extent(core: Rect, caption: Rect | null, under: boolean, page: { w: number; h: number }, ink: Ink, text: (r: Rect) => string): Rect | null {
  const { width, height, mark } = ink, scale = width / page.w;
  if (width <= 8 || height <= 8) return null;
  const column = (x: number) => Math.min(Math.max(Math.trunc(x * scale), 0), width - 1);
  const row = (y: number) => Math.min(Math.max(Math.trunc((page.h - y) * scale), 0), height - 1);
  const rect = (b: Box): Rect => ({ x: b.x0 / scale, y: page.h - (b.y1 + 1) / scale, w: (b.x1 - b.x0 + 1) / scale, h: (b.y1 - b.y0 + 1) / scale });
  const rowHasInk = (y: number, x0: number, x1: number) => { for (let x = x0; x <= x1; x++) if (mark[y * width + x]) return true; return false; };
  const columnHasInk = (x: number, y0: number, y1: number) => { for (let y = y0; y <= y1; y++) if (mark[y * width + x]) return true; return false; };

  // The text's width, without what is in the margins (line numbers, a preprint's stamp).
  const sides: [number, number] = [0, width - 1];
  const margin = Math.trunc(width * 0.08), strip = 24;
  for (const left of [true, false]) {
    const columns = Array.from({ length: Math.min(margin + strip, width) }, (_, i) => (left ? i : width - 1 - i));
    const inked = columns.map((x) => columnHasInk(x, 0, height - 1));
    const first = inked.indexOf(true);
    if (first < 0) continue;
    let last = first;
    while (last + 6 <= inked.length && inked.slice(last, last + 6).includes(true)) last++;
    if (last + 6 > inked.length || last - first >= strip || last >= margin) continue;
    sides[left ? 0 : 1] = columns[last];
  }

  // What the drawing cannot go past: its caption.
  const upper = under && caption ? row(caption.y) + 1 : 0;
  const lower = under || !caption ? height - 1 : row(top(caption)) - 1;
  const wide = core.w > page.w * 0.45 || (!!caption && isWide(caption, page));
  const box: Box = { x0: Math.max(column(core.x), sides[0]), x1: Math.min(column(right(core)), sides[1]), y0: Math.max(row(top(core)), upper), y1: Math.min(row(core.y), lower) };
  if (box.x0 > box.x1 || box.y0 > box.y1) return null;

  const ends = (b: Box) => { const r = rect(b); return endsFigure(text(r), r); };
  /** A line or two by themselves at the top or bottom of the page. */
  const isRunningHead = (band: Box, up: boolean) => {
    const zone = Math.trunc(height * 0.09);
    if (up ? band.y1 >= zone : band.y0 <= height - 1 - zone) return false;
    let first = up ? 0 : band.y0, last = up ? band.y1 : height - 1;
    while (first <= last && !rowHasInk(first, sides[0], sides[1])) first++;
    while (last >= first && !rowHasInk(last, sides[0], sides[1])) last--;
    return first <= last && last - first < 26 * scale && letters(text(rect({ x0: sides[0], x1: sides[1], y0: first, y1: last }))) > 0;
  };
  /** From `start` on by `step` to `limit`, over bands of ink: blank bands are passed unless `stops` at what is beyond. */
  const grown = (start: number, step: number, limit: number, hasInk: (at: number) => boolean, stops: (from: number, to: number) => boolean) => {
    const inside = (at: number) => (step < 0 ? at >= limit : at <= limit);
    let edge = start, blank = 0;
    for (let at = start + step; inside(at);) {
      if (hasInk(at)) { edge = at; blank = 0; at += step; continue; }
      if (++blank < 8) { at += step; continue; }
      let next = at;
      while (inside(next) && !hasInk(next)) next += step;
      if (!inside(next)) break;
      let far = next;
      for (let a = next, gap = 0; inside(a) && gap < 6; a += step) { if (hasInk(a)) { far = a; gap = 0; } else gap++; }
      if (stops(Math.min(next, far), Math.max(next, far))) break;
      edge = far;
      blank = 0;
      at = far + step;
    }
    return edge;
  };
  const rows = (start: number, up: boolean, x0: number, x1: number) => grown(start, up ? -1 : 1, up ? upper : lower, (y) => rowHasInk(y, x0, x1), (y0, y1) => {
    let a = x0, b = x1;
    while (a < b && !columnHasInk(a, y0, y1)) a++;
    while (b > a && !columnHasInk(b, y0, y1)) b--;
    const band = { x0: a, x1: b, y0, y1 };
    return isRunningHead(band, up) || ends(band);
  });
  /** The rows of ink in `b`, apart where there is a blank band between them. */
  const pieces = (b: Box): Box[] => {
    const all: Box[] = [];
    let gap = 6;
    for (let y = b.y0; y <= b.y1; y++) {
      if (!rowHasInk(y, b.x0, b.x1)) { gap++; continue; }
      if (gap >= 6) all.push({ ...b, y0: y, y1: y }); else all[all.length - 1].y1 = y;
      gap = 0;
    }
    return all;
  };
  // (The other column: any of its paragraphs or captions beside the drawing ends it.)
  const columns = (start: number, left: boolean) => grown(start, left ? -1 : 1, left ? sides[0] : sides[1], (x) => columnHasInk(x, box.y0, box.y1),
    (x0, x1) => !wide && pieces({ x0, x1, y0: box.y0, y1: box.y1 }).some(ends));

  // Wider, it may go higher than it did over its labels alone, and the other way round.
  for (let i = 0; i < 4; i++) {
    const before = { ...box };
    const span = wide ? sides : [Math.max(sides[0], box.x0 - 4), Math.min(sides[1], box.x1 + 4)];
    box.y0 = rows(box.y0, true, span[0], span[1]);
    box.y1 = rows(box.y1, false, span[0], span[1]);
    box.x0 = columns(box.x0, true);
    box.x1 = columns(box.x1, false);
    if (box.x0 === before.x0 && box.x1 === before.x1 && box.y0 === before.y0 && box.y1 === before.y1) break;
  }
  const all = union(rect(box), core);
  const fitted = { x: all.x - 5, y: all.y - 5, w: all.w + 10, h: all.h + 10 };
  // Up to the caption, not into it.
  if (caption && under) fitted.h = Math.min(top(fitted), caption.y - 1) - fitted.y;
  else if (caption && fitted.y < top(caption) + 1) { const to = top(fitted); fitted.y = top(caption) + 1; fitted.h = to - fitted.y; }
  return clipped(fitted, page.w, page.h);
}

// MARK: Text

const letters = (text: string) => text.match(/[\p{L}\p{N}]/gu)?.length ?? 0;

/** Text beyond a blank band that is not the figure's: a paragraph, or a caption. */
export const endsFigure = (text: string, r: Rect) =>
  readsAsParagraph(text, r) || /^\s*(?:(?:figure|fig\.?|table|scheme|algorithm)\s*[a-z]?\.?\d|[图表]\s*\d)/i.test(text);

/** Text that fills its rect as a paragraph does: many letters for its size (a figure's labels are sparse). A Chinese
 *  character takes the room of two letters. */
export function readsAsParagraph(text: string, r: Rect): boolean {
  const count = letters(text) + (text.match(/[぀-鿿가-힯]/g)?.length ?? 0);
  return count >= 25 && count >= 0.012 * r.w * r.h;
}

/** The lines that may be the caption of `figure` ("Figure 2", "Fig. 2a", "图 3-1"): its name at the start of a line,
 *  followed by a full stop or colon (2) or not (1). A mention within a sentence is none, nor is "Figure 12" for
 *  "Figure 1". `from`…`to`: the whole line. */
export function captions(figure: string, text: string): { from: number; to: number; score: number }[] {
  const match = /^(.*?)\s*((?:[A-Z]{1,2}[.-]?)?\d+(?:[.\-–]\d+)*)/i.exec(figure.trim());
  if (!match) return [];
  const kinds: [string, RegExp][] = [["(?:figure|fig\\.?|图)", /fig|图/i], ["(?:table|tab\\.?|表)", /tab|表/i], ["scheme", /scheme/i], ["algorithm", /algorithm/i]];
  const kind = (kinds.find(([, named]) => named.test(match[1])) ?? kinds[0])[0];
  const number = [...match[2]].map((c) => (/[-–]/.test(c) ? "[-–]" : c.replace(/[.]/, "\\."))).join("");
  const pattern = new RegExp(`^[ \\t]*(?:extended data |supplementary |supp\\. )?${kind}\\s*${number}(?![0-9])(?![.\\-–][0-9])\\s*([.:：|｜。]?)`, "gim");
  return [...text.matchAll(pattern)].map((found) => {
    const end = text.indexOf("\n", found.index);
    return { from: found.index, to: end < 0 ? text.length : end, score: found[1] ? 2 : 1 };
  });
}

/** Whether `from`…`to` in `text` is a part of a longer word ("Add" in "additional"). */
export function insideWord(text: string, from: number, to: number): boolean {
  const latin = (i: number) => i >= 0 && i < text.length && /[a-zÀ-ɏ]/i.test(text[i]);
  return (latin(from - 1) && latin(from)) || (latin(to - 1) && latin(to));
}
