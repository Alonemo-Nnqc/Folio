// Each part's box in a figure tour (CHAT-20): the app says where a part's labels are; the module is the box drawn
// around them. The picture's lines are found first — runs of a sharp change of colour along a row or a column, short
// gaps bridged so that dashed borders count — and the part's box is the smallest rectangle around its labels whose
// four sides are such lines (a filled box without a border has them too, where its fill ends). A label written on the
// open page has none: the region of its fill (a flood fill beside it) is tried, then the label with a margin.
import type { FigureRect } from "./figure";

/** The boxes of the parts whose labels are at `labels` (fractions of the picture), in the same fractions. */
export function findBoxes(image: HTMLImageElement, labels: (FigureRect | null)[]): (FigureRect | null)[] {
  const width = image.naturalWidth, height = image.naturalHeight;
  if (!width || !height) return labels;
  const canvas = document.createElement("canvas");
  canvas.width = width;
  canvas.height = height;
  const context = canvas.getContext("2d", { willReadFrequently: true });
  if (!context) return labels;
  context.drawImage(image, 0, 0);
  let pixels: Uint8ClampedArray;
  try { pixels = context.getImageData(0, 0, width, height).data; } catch { return labels; }
  return boxesIn(pixels, width, height, labels);
}

interface Box { x: number; y: number; w: number; h: number }
interface Segment { at: number; from: number; to: number }

/** The work of `findBoxes` on the picture's RGBA pixels. */
export function boxesIn(pixels: Uint8ClampedArray, width: number, height: number, labels: (FigureRect | null)[]): (FigureRect | null)[] {
  const lines = findLines(pixels, width, height);
  const total = width * height;
  return labels.map((label) => {
    if (!label) return null;
    const l = { x: label.x * width, y: label.y * height, w: label.w * width, h: label.h * height };
    const box = rectangleAround(l, lines, width, height) ?? fillAround(pixels, width, height, l, total);
    if (box) return { x: box.x / width, y: box.y / height, w: box.w / width, h: box.h / height };
    return pad(label, 8 / width, 8 / height);
  });
}

function pad(r: FigureRect, dx: number, dy: number): FigureRect {
  return { x: Math.max(0, r.x - dx), y: Math.max(0, r.y - dy), w: Math.min(1, r.w + dx * 2), h: Math.min(1, r.h + dy * 2) };
}

// MARK: Lines

interface Lines {
  /** Runs along rows (a boundary between row `at` and the next), and along columns. */
  rows: Segment[];
  columns: Segment[];
  /** Per column, how many boundaries between columns there are above each row: a side's coverage in one step. */
  columnCount: Int32Array;
  rowCount: Int32Array;
}

/** A change of colour this sharp is an edge (JPEG noise and soft gradients are not). */
const EDGE = 34;

function findLines(pixels: Uint8ClampedArray, width: number, height: number): Lines {
  const differs = (a: number, b: number) =>
    Math.abs(pixels[a] - pixels[b]) > EDGE || Math.abs(pixels[a + 1] - pixels[b + 1]) > EDGE || Math.abs(pixels[a + 2] - pixels[b + 2]) > EDGE;
  // Dashes and the anti-aliased corners of rounded boxes leave gaps; a gap this short is bridged.
  const gap = Math.max(4, Math.round(Math.max(width, height) * 0.006));
  const shortest = Math.max(12, Math.round(Math.min(width, height) * 0.025));
  // horizontal[y * width + x]: a boundary between (x, y) and (x, y + 1); vertical: between (x, y) and (x + 1, y).
  const horizontal = new Uint8Array(width * height), vertical = new Uint8Array(width * height);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const i = (y * width + x) * 4;
      if (y + 1 < height && differs(i, i + width * 4)) horizontal[y * width + x] = 1;
      if (x + 1 < width && differs(i, i + 4)) vertical[y * width + x] = 1;
    }
  }
  // A line one or two pixels thick: its boundary may move by a pixel along it; either row counts.
  const rows: Segment[] = [], columns: Segment[] = [];
  for (let y = 0; y < height; y++) {
    runs(width, (x) => horizontal[y * width + x] === 1 || (y > 0 && horizontal[(y - 1) * width + x] === 1), gap, shortest, (from, to) => rows.push({ at: y, from, to }));
  }
  for (let x = 0; x < width; x++) {
    runs(height, (y) => vertical[y * width + x] === 1 || (x > 0 && vertical[y * width + x - 1] === 1), gap, shortest, (from, to) => columns.push({ at: x, from, to }));
  }
  // Prefix counts for coverage: columnCount[x * (height + 1) + y] boundaries in column x above row y.
  const columnCount = new Int32Array(width * (height + 1)), rowCount = new Int32Array(height * (width + 1));
  for (let x = 0; x < width; x++) {
    let sum = 0;
    for (let y = 0; y < height; y++) {
      columnCount[x * (height + 1) + y] = sum;
      sum += vertical[y * width + x] | (x > 0 ? vertical[y * width + x - 1] : 0);
    }
    columnCount[x * (height + 1) + height] = sum;
  }
  for (let y = 0; y < height; y++) {
    let sum = 0;
    for (let x = 0; x < width; x++) {
      rowCount[y * (width + 1) + x] = sum;
      sum += horizontal[y * width + x] | (y > 0 ? horizontal[(y - 1) * width + x] : 0);
    }
    rowCount[y * (width + 1) + width] = sum;
  }
  return { rows, columns, columnCount, rowCount };
}

function runs(length: number, on: (i: number) => boolean, gap: number, shortest: number, found: (from: number, to: number) => void) {
  let start = -1, last = -1;
  for (let i = 0; i <= length; i++) {
    const lit = i < length && on(i);
    if (lit) {
      if (start < 0) start = i;
      else if (i - last > gap) { if (last - start + 1 >= shortest) found(start, last); start = i; }
      last = i;
    }
  }
  if (start >= 0 && last - start + 1 >= shortest) found(start, last);
}

/** The share of a column's (or a row's) span that lies on an edge, at the best of a few places (listed nearest
 *  first). A side runs the whole way, into the corners: its share is that of its weakest part (the whole span, its
 *  first quarter, its last), so that a box inside the rectangle does not pass for its side. */
function coverage(count: Int32Array, stride: number, places: number[], from: number, to: number): { share: number; at: number } {
  const found = { share: 0, at: places[0] };
  if (to <= from) return found;
  const quarter = Math.max(1, Math.round((to - from) / 4));
  for (const at of places) {
    if (at < 0 || (at + 1) * stride > count.length) continue;
    const part = (a: number, b: number) => (count[at * stride + b] - count[at * stride + a]) / (b - a);
    const share = Math.min(part(from, to), part(from, from + quarter), part(to - quarter, to));
    if (share > found.share + 0.05) { found.share = share; found.at = at; }
  }
  return found;
}

/** The smallest rectangle of lines around the label (holding most of it: a region's title often sits on its border). */
function rectangleAround(label: Box, lines: Lines, width: number, height: number): Box | null {
  const cx = label.x + label.w / 2, cy = label.y + label.h / 2;
  const tolerance = Math.max(6, Math.round(Math.max(width, height) * 0.008));
  const above = lines.rows.filter((s) => s.at < cy && s.from <= cx && s.to >= cx);
  const below = lines.rows.filter((s) => s.at > cy && s.from <= cx && s.to >= cx);
  let best: Box | null = null;
  for (const top of above) {
    for (const bottom of below) {
      if (Math.abs(top.from - bottom.from) > tolerance || Math.abs(top.to - bottom.to) > tolerance) continue;
      const x0 = Math.min(top.from, bottom.from), x1 = Math.max(top.to, bottom.to);
      const y0 = top.at, y1 = bottom.at + 1;
      const box = { x: x0, y: y0, w: x1 - x0 + 1, h: y1 - y0 + 1 };
      if (best && box.w * box.h >= best.w * best.h) continue;
      if (!holds(box, label, width, height)) continue;
      // The sides: columns of edges at either end, the straight part between round corners.
      // A round corner shortens the straight part of the top and bottom: the side may be that much further out.
      const corner = Math.min(16, Math.round(Math.min(box.h, box.w) * 0.25));
      // Nearest the run's end first: of two lines side by side (two boxes touching), the one it turns into.
      const outward = (x: number, step: number) => [x, x - step, x - step * 2, ...Array.from({ length: corner + 3 }, (_, i) => x + step * (i + 1))];
      const stride = height + 1;
      const left = coverage(lines.columnCount, stride, outward(x0, -1), y0 + corner, y1 - corner);
      const right = coverage(lines.columnCount, stride, outward(x1, 1), y0 + corner, y1 - corner);
      if (left.share < 0.45 || right.share < 0.45) continue;
      // The top and bottom themselves, end to end (a run found may be part of a longer line of something else).
      const rowStride = width + 1;
      if (coverage(lines.rowCount, rowStride, [y0, y0 + 1], x0 + 2, x1 - 2).share < 0.5) continue;
      if (coverage(lines.rowCount, rowStride, [y1 - 1, y1], x0 + 2, x1 - 2).share < 0.5) continue;
      best = { x: left.at, y: y0, w: right.at - left.at + 1, h: box.h };
    }
  }
  return best;
}

/** A box for a label: clearly larger than it, holding most of it, and not the whole picture. */
function holds(box: Box, label: Box, width: number, height: number): boolean {
  if (box.w * box.h < label.w * label.h * 1.4) return false;
  if (box.w > width * 0.97 && box.h > height * 0.97) return false;
  const ox = Math.max(0, Math.min(box.x + box.w, label.x + label.w) - Math.max(box.x, label.x));
  const oy = Math.max(0, Math.min(box.y + box.h, label.y + label.h) - Math.max(box.y, label.y));
  return ox * oy >= label.w * label.h * 0.6;
}

// MARK: Fill

/** From just beside the label, the region of its fill's colour (a box without lines of its own), if it is one. */
function fillAround(pixels: Uint8ClampedArray, width: number, height: number, label: Box, total: number): Box | null {
  const lx = Math.round(label.x), ly = Math.round(label.y), lw = Math.max(1, Math.round(label.w)), lh = Math.max(1, Math.round(label.h));
  // By the text size, the shorter side (labels written upwards are tall and narrow).
  const gap = Math.max(3, Math.round(Math.min(lw, lh) * 0.35));
  const seeds = [[lx - gap, ly + lh / 2], [lx + lw + gap, ly + lh / 2], [lx + lw / 2, ly - gap], [lx + lw / 2, ly + lh + gap]]
    .map(([x, y]) => [Math.round(x), Math.round(y)]).filter(([x, y]) => x >= 0 && y >= 0 && x < width && y < height);
  let best: Box | null = null;
  for (const [sx, sy] of seeds) {
    const box = fill(pixels, width, height, sx, sy, { x: lx, y: ly, w: lw, h: lh }, total * 0.3);
    if (!box || !holds(box, { x: lx, y: ly, w: lw, h: lh }, width, height)) continue;
    if (!best || box.w * box.h < best.w * best.h) best = box;
  }
  return best;
}

/** The bounds of the region of the seed's colour (within a tolerance) reachable from it, the label's own pixels
 *  counting as inside; null when it spreads past `limit` pixels (no box: the open page). */
function fill(pixels: Uint8ClampedArray, width: number, height: number, sx: number, sy: number, label: Box, limit: number): Box | null {
  const at = (x: number, y: number) => (y * width + x) * 4;
  const seed = at(sx, sy);
  const r0 = pixels[seed], g0 = pixels[seed + 1], b0 = pixels[seed + 2];
  // A pixel belongs when it is close to the pixel it is reached from (fills are often gradients; borders and letters
  // are sharp steps), and not far from the seed (a slow drift does not carry it out of its box).
  const near = (i: number, j: number, limit: number) =>
    Math.abs(pixels[i] - pixels[j]) <= limit && Math.abs(pixels[i + 1] - pixels[j + 1]) <= limit && Math.abs(pixels[i + 2] - pixels[j + 2]) <= limit;
  const same = (i: number, from: number) => near(i, from, 7) && Math.abs(pixels[i] - r0) <= 48 && Math.abs(pixels[i + 1] - g0) <= 48 && Math.abs(pixels[i + 2] - b0) <= 48;
  const inLabel = (x: number, y: number) => x >= label.x - 1 && x <= label.x + label.w + 1 && y >= label.y - 1 && y <= label.y + label.h + 1;
  const seen = new Uint8Array(width * height);
  const stack = [sy * width + sx];
  seen[sy * width + sx] = 1;
  let minX = sx, maxX = sx, minY = sy, maxY = sy, count = 0;
  while (stack.length) {
    const index = stack.pop()!;
    const x = index % width, y = (index - x) / width;
    count++;
    if (count > limit) return null;
    if (x < minX) minX = x; if (x > maxX) maxX = x;
    if (y < minY) minY = y; if (y > maxY) maxY = y;
    for (const [nx, ny] of [[x + 1, y], [x - 1, y], [x, y + 1], [x, y - 1]]) {
      if (nx < 0 || ny < 0 || nx >= width || ny >= height) continue;
      const next = ny * width + nx;
      if (seen[next]) continue;
      if (!inLabel(nx, ny) && !(inLabel(x, y) ? same(at(nx, ny), seed) : same(at(nx, ny), at(x, y)))) continue;
      seen[next] = 1;
      stack.push(next);
    }
  }
  // Touching the picture's edge all round: the page, not a box.
  if (minX === 0 && minY === 0 && maxX === width - 1 && maxY === height - 1) return null;
  return { x: minX, y: minY, w: maxX - minX + 1, h: maxY - minY + 1 };
}

interface Size { w: number; h: number }

/** Where the canvas' camera stands for a part of a figure (null: the whole of it). Moving in shows the part better without
 *  losing where it is: at most 1.7 times the size the whole figure has, however small the part is, so most of the figure
 *  stays in view; and the figure keeps filling the stage, so a part at its edge is not put in the middle beside nothing. */
export function cameraFor(part: { x: number; y: number; w: number; h: number } | null, figure: Size, stage: Size): { scale: number; x: number; y: number } {
  const fit = Math.min(stage.w * 0.92 / figure.w, stage.h * 0.92 / figure.h);
  const scale = part ? Math.min(Math.max(fit, Math.min(stage.w * 0.5 / (part.w * figure.w), stage.h * 0.5 / (part.h * figure.h))), fit * 1.7) : fit;
  const along = (room: number, length: number, middle: number) => {
    const size = length * scale, margin = room * 0.04;
    return size <= room - margin * 2 ? (room - size) / 2 : Math.min(margin, Math.max(room - margin - size, room / 2 - middle * size));
  };
  return { scale, x: along(stage.w, figure.w, part ? part.x + part.w / 2 : 0.5), y: along(stage.h, figure.h, part ? part.y + part.h / 2 : 0.5) };
}
