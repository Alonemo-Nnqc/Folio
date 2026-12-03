// Each part's box in a figure tour (CHAT-20): the app says where a part's label is; the module is usually the box
// drawn around that label. From just beside the label, the box's own colour is followed (a flood fill) up to its
// border; what it covers is the module. When the label stands on the open page (no box around it), the fill runs far
// and the label itself, with a margin, stands for the part.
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
  const total = width * height;
  return labels.map((label) => {
    if (!label) return null;
    const lx = Math.round(label.x * width), ly = Math.round(label.y * height);
    const lw = Math.max(1, Math.round(label.w * width)), lh = Math.max(1, Math.round(label.h * height));
    const fallback = pad(label, 8 / width, 8 / height);
    // Seeds around the label, a few pixels out: the box's fill beside the words.
    // By the text size, the shorter side (labels written upwards are tall and narrow).
    const gap = Math.max(3, Math.round(Math.min(lw, lh) * 0.35));
    const seeds = [[lx - gap, ly + lh / 2], [lx + lw + gap, ly + lh / 2], [lx + lw / 2, ly - gap], [lx + lw / 2, ly + lh + gap]]
      .map(([x, y]) => [Math.round(x), Math.round(y)]).filter(([x, y]) => x >= 0 && y >= 0 && x < width && y < height);
    let best: FigureRect | null = null;
    for (const [sx, sy] of seeds) {
      const box = fill(pixels, width, height, sx, sy, { x: lx, y: ly, w: lw, h: lh }, total * 0.3);
      if (!box) continue;
      // A box is clearly larger than its label and holds most of it (a region's title often sits on its border).
      const area = box.w * box.h;
      const ox = Math.max(0, Math.min(box.x + box.w, lx + lw) - Math.max(box.x, lx));
      const oy = Math.max(0, Math.min(box.y + box.h, ly + lh) - Math.max(box.y, ly));
      if (area < lw * lh * 1.4 || ox * oy < lw * lh * 0.6) continue;
      if (!best || area < best.w * best.h) best = box;
    }
    return best ? { x: best.x / width, y: best.y / height, w: best.w / width, h: best.h / height } : fallback;
  });
}

function pad(r: FigureRect, dx: number, dy: number): FigureRect {
  return { x: Math.max(0, r.x - dx), y: Math.max(0, r.y - dy), w: Math.min(1, r.w + dx * 2), h: Math.min(1, r.h + dy * 2) };
}

/** The bounds of the region of the seed's colour (within a tolerance) reachable from it, the label's own pixels
 *  counting as inside; null when it spreads past `limit` pixels (no box: the open page). */
function fill(pixels: Uint8ClampedArray, width: number, height: number, sx: number, sy: number,
              label: { x: number; y: number; w: number; h: number }, limit: number): { x: number; y: number; w: number; h: number } | null {
  const at = (x: number, y: number) => (y * width + x) * 4;
  const seed = at(sx, sy);
  const r0 = pixels[seed], g0 = pixels[seed + 1], b0 = pixels[seed + 2];
  // The seed must be a fill, not a line or a letter: not much darker than its surroundings would be.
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
