// Selecting text on a PDF page: what a drag covers, and where it is drawn.
//
// A page is only glyphs at places; the order they are drawn in is not the order they are read in, and the box a font
// gives itself is not the height of a line. So neither the browser's selection (which follows the drawing order) nor
// its boxes are used. The glyphs are put into lines by where they stand, scripts, accents and fractions go to the line
// they belong to, the lines into columns, and the columns into reading order. A drag is then a stretch of that order,
// and every line of it one box of the line's own height.
//
// The same as macOS (FolioTranslate, SelectionLayout.swift): change both, and shared/text-selection/ checks both.
//
// Everything here is in page space (points, y up), whatever the zoom.

const TOP = 0.86, BOTTOM = 0.26; // a line's box, in ems above and below its baseline
const mathSigns = /[=+−×÷±<>≤≥≈≠∈∑∏∫√→∞]/u;
const cjk = /[\u2E80-\u9FFF\uAC00-\uD7AF\uF900-\uFAFF\uFE30-\uFE4F\uFF00-\uFFEF\u{20000}-\u{3FFFF}]/u;

const rightToLeft = /[\u0590-\u08FF\uFB1D-\uFDFF\uFE70-\uFEFC]/u;

/** Full-width signs whose ink is in one half of their box: at the edge of a column the other half may reach past it. */
const closing = new Set("）」』】》〉〕，。、；：！？’”"), opening = new Set("（「『【《〈〔‘“");

const overlap = (a0, a1, b0, b1) => Math.min(a1, b1) - Math.max(a0, b0);
const clamp = (x, lo, hi) => Math.min(Math.max(x, lo), hi);
const median = (list) => list.sort((a, b) => a - b)[list.length >> 1];

/**
 * The page's text laid out for selecting.
 * `glyphs`: { text, x, y, dx, dy, size, space, hangs, loose } in the order they are drawn — where the baseline starts, the advance
 * as a vector, the em; `space`: a space was drawn before it; `hangs`: it stands on nothing (TeX's large signs hang from
 * their top), so its baseline says little; `loose`: read off a scan, so its em is only about right. Glyphs of white space
 * are left out.
 */
export function layOutText(glyphs) {
  const frames = framesOf(glyphs);
  const rows = [];
  for (const [number, frame] of frames.entries()) {
    for (const row of rowsOfFrame(frame)) rows.push({ ...row, frame: number });
  }
  return { frames: frames.map(({ cos, sin, gutters }) => ({ cos, sin, gutters: gutters.map(({ a, b }) => ({ a, b })) })), rows };
}

// MARK: Directions

/** The glyphs by the direction they run in, each turned so that its lines run to the right; the one with most text first. */
function framesOf(glyphs) {
  const groups = new Map();
  let last = 0;
  for (const g of glyphs) {
    const angle = Math.hypot(g.dx, g.dy) > g.size * 0.01 ? Math.atan2(g.dy, g.dx) : last;
    last = angle;
    const turn = Math.round(angle / (Math.PI / 2)), tilt = angle - turn * Math.PI / 2;
    // A page scanned a little askew is still upright; a watermark across it is not.
    const upright = Math.abs(tilt) < 0.2;
    const key = upright ? ((turn % 4) + 4) % 4 : `${Math.round(angle * 180 / Math.PI)}`;
    if (!groups.has(key)) groups.set(key, { base: upright ? turn * Math.PI / 2 : angle, tilts: [], glyphs: [] });
    const group = groups.get(key);
    group.glyphs.push(g);
    if (upright) group.tilts.push(tilt);
  }
  return [...groups.values()].sort((a, b) => b.glyphs.length - a.glyphs.length).map(({ base, tilts, glyphs: members }) => {
    const tilt = tilts.length ? median(tilts) : 0;
    const angle = base + (Math.abs(tilt) > 0.001 ? tilt : 0);
    const cos = Math.cos(angle), sin = Math.sin(angle);
    const placed = [];
    const seen = new Map();
    let space = false;
    for (const g of members) {
      const a = g.x * cos + g.y * sin, b = (g.x + g.dx) * cos + (g.y + g.dy) * sin, v = g.y * cos - g.x * sin;
      const u0 = Math.min(a, b), u1 = Math.max(a, b);
      space ||= !!g.space;
      // Drawn twice at one place (made bold, or filled and then outlined): it is one letter.
      const cell = (x) => Math.round(x / 3);
      let twin = false;
      for (let i = -1; i <= 1 && !twin; i++) for (let j = -1; j <= 1 && !twin; j++) {
        for (const o of seen.get(`${g.text}|${cell(u0) + i}|${cell(v) + j}`) ?? []) {
          if (Math.abs(o.u0 - u0) < g.size * 0.15 && Math.abs(o.v - v) < g.size * 0.15 && Math.abs(o.s - g.size) < g.size * 0.1) { twin = true; break; }
        }
      }
      if (twin) continue;
      const glyph = { text: g.text, u0, u1, v, s: g.size, space, hangs: !!g.hangs, loose: !!g.loose, order: placed.length, id: g.id };
      space = false;
      placed.push(glyph);
      const key = `${g.text}|${cell(u0)}|${cell(v)}`;
      if (seen.has(key)) seen.get(key).push(glyph); else seen.set(key, [glyph]);
    }
    return { cos, sin, glyphs: placed, gutters: [] };
  });
}

// MARK: Pieces of lines

/** Glyphs drawn one after the other on one baseline. */
function makePiece(glyphs) {
  const first = glyphs[0], last = glyphs[glyphs.length - 1];
  let u0 = Infinity, u1 = -Infinity;
  for (const g of glyphs) { u0 = Math.min(u0, g.u0); u1 = Math.max(u1, g.u1); }
  const run = last.u0 - first.u0;
  if (closing.has(last.text) && last.u1 - last.u0 > 0.7 * last.s) u1 -= 0.5 * last.s;
  if (opening.has(first.text) && first.u1 - first.u0 > 0.7 * first.s) u0 += 0.5 * first.s;
  return { glyphs, u0, u1, v: first.v, from: first.u0, slope: run > first.s * 4 ? (last.v - first.v) / run : 0, s: first.s,
    n: glyphs.length, order: first.order, hangs: glyphs.every((g) => g.hangs) };
}
const width = (p) => p.u1 - p.u0;
/** The height of a piece's baseline at `u` (lines of a scan are not quite level). */
const level = (p, u) => p.v + p.slope * (clamp(u, p.u0, p.u1) - p.from);
const between = (a, b) => a.u1 <= b.u0 ? (a.u1 + b.u0) / 2 : b.u1 <= a.u0 ? (b.u1 + a.u0) / 2 : (Math.max(a.u0, b.u0) + Math.min(a.u1, b.u1)) / 2;
const rise = (a, b) => { const u = between(a, b); return level(a, u) - level(b, u); };
const distance = (a, b) => Math.max(a.u0 - b.u1, b.u0 - a.u1, 0);

function piecesOf(glyphs) {
  const pieces = [];
  let current = [];
  for (const g of glyphs) {
    const last = current[current.length - 1];
    if (last) {
      const gap = g.u0 - last.u1, size = Math.max(g.s, last.s);
      if (Math.abs(g.v - last.v) > 0.08 * size || Math.abs(g.s - last.s) > 0.08 * size || gap > 0.6 * size || gap < -0.6 * size || g.hangs !== last.hangs) {
        pieces.push(makePiece(current));
        current = [];
      }
    }
    current.push(g);
  }
  if (current.length) pieces.push(makePiece(current));
  // What stands on one baseline a word space apart is one piece, whenever it was drawn.
  const joined = [];
  const byLevel = [...pieces].sort((a, b) => b.v - a.v || a.u0 - b.u0);
  for (let i = 0; i < byLevel.length;) {
    const group = [byLevel[i++]];
    while (i < byLevel.length && group[0].v - byLevel[i].v <= 0.12 * Math.min(group[0].s, byLevel[i].s)) group.push(byLevel[i++]);
    group.sort((a, b) => a.u0 - b.u0 || a.order - b.order);
    let run = [group[0]];
    const close = () => {
      if (run.length === 1) { joined.push(run[0]); return; }
      const lead = run.reduce((a, b) => width(b) > width(a) ? b : a);
      const all = run.flatMap((p) => p.glyphs);
      joined.push({ ...makePiece(all), v: lead.v, from: lead.from, slope: lead.slope, s: lead.s, order: Math.min(...run.map((p) => p.order)) });
    };
    for (const p of group.slice(1)) {
      const before = run[run.length - 1], size = Math.max(p.s, before.s), gap = p.u0 - before.u1;
      if (gap <= 0.6 * size && gap >= -0.15 * size && !p.hangs && !before.hangs && Math.min(p.s, before.s) > 0.85 * size) run.push(p);
      else { close(); run = [p]; }
    }
    close();
  }
  return joined;
}

// MARK: Columns

/**
 * The empty strips between columns of text, { a, b, top, bottom }: where lines side by side leave the same space between
 * them, and from which height to which. The columns of a table do not count: a table is read by its rows.
 */
function guttersOf(pieces, total) {
  if (total < 100) return [];
  const text = pieces.filter((p) => !p.hangs && width(p) >= total * 0.12 && width(p) < total * 0.75).sort((a, b) => b.v - a.v);
  let gaps = [];
  for (const [i, p] of text.entries()) {
    let next = null;
    for (const step of [-1, 1]) {
      for (let k = i + step; k >= 0 && k < text.length && Math.abs(text[k].v - p.v) <= 0.75 * p.s; k += step) {
        if (text[k].u0 >= p.u1 - 1 && (!next || text[k].u0 < next.u0)) next = text[k];
      }
    }
    // Two columns of text, or text with notes in the margin.
    const [narrow, wide] = next ? [width(p), width(next)].sort((a, b) => a - b) : [0, 0];
    if (narrow >= total * 0.2 || wide >= total * 0.5) gaps.push({ a: p.u1, b: next.u0, p, q: next });
  }
  const found = [];
  while (gaps.length >= 3) {
    let best = [], at = 0;
    for (const { a, b } of gaps) {
      for (const x of [a + 0.5, b - 0.5]) {
        const here = gaps.filter((g) => g.a <= x && g.b >= x);
        if (here.length > best.length) { best = here; at = x; }
      }
    }
    gaps = gaps.filter((g) => !(g.a <= at && g.b >= at));
    // Lines across the page divide the columns. One or two lines that happen to break there, above or below, are not columns.
    const over = pieces.filter((p) => p.u0 < at && p.u1 > at && width(p) > total * 0.1).map((p) => p.v);
    const runs = new Map();
    for (const g of best) {
      const run = over.filter((v) => v > g.p.v).length;
      runs.set(run, [...(runs.get(run) ?? []), g]);
    }
    const parts = [...runs.entries()].sort((x, y) => x[0] - y[0]).map(([, part]) => part);
    while (parts.length && parts[0].length < 3) parts.shift();
    while (parts.length && parts[parts.length - 1].length < 3) parts.pop();
    if (parts.length) best = parts.flat();
    if (new Set(best.map((g) => g.p)).size < 3 || new Set(best.map((g) => g.q)).size < 3) continue;
    const ends = best.map((g) => g.a).sort((x, y) => x - y), starts = best.map((g) => g.b).sort((x, y) => x - y);
    const a = ends[Math.floor((ends.length - 1) * 0.9)], b = starts[Math.ceil((starts.length - 1) * 0.1)];
    if (b - a < 4) continue;
    const levels = best.flatMap((g) => [g.p.v, g.q.v]), top = Math.max(...levels), bottom = Math.min(...levels);
    // What stands in between belongs to one of the columns: the numbers of a list of references, the pages of a table of contents.
    const inner = pieces.filter((p) => p.v <= top && p.v >= bottom && p.u1 > a && p.u0 < b && !(p.u0 <= a - p.s && p.u1 >= b + p.s));
    const bins = Math.ceil((b - a) * 2), taken = new Uint16Array(bins);
    for (const p of inner) for (let k = Math.max(0, Math.floor((p.u0 - a) * 2)); k < Math.min(bins, Math.ceil((p.u1 - a) * 2)); k++) taken[k]++;
    const widest = (most) => {
      let from = 0, to = 0;
      for (let k = 0, start = 0; k <= bins; k++) {
        if (k < bins && taken[k] <= most) continue;
        if (k - start > to - from) { from = start; to = k; }
        start = k + 1;
      }
      return { a: a + from / 2, b: a + to / 2, top, bottom };
    };
    // Now and then a formula or a long word reaches into it.
    const strip = [0, 1, best.length * 0.1].map(widest).find((g) => g.b - g.a >= 4);
    if (strip) found.push(strip);
  }
  return found.sort((x, y) => x.a - y.a);
}

/** The numbers of the lines in the margin of a manuscript: pieces of their own beside the text, never part of it. */
function lineNumbers(pieces) {
  const numbers = pieces.filter((p) => p.n <= 4 && /^\d+$/.test(p.glyphs.map((g) => g.text).join("")));
  const found = new Set();
  for (const edge of ["u0", "u1"]) {
    const stacks = [];
    for (const p of numbers) {
      const stack = stacks.find((s) => Math.abs(s[0][edge] - p[edge]) < 2);
      if (stack) stack.push(p); else stacks.push([p]);
    }
    for (const stack of stacks) {
      if (stack.length < 8) continue;
      stack.sort((a, b) => b.v - a.v);
      const value = (p) => +p.glyphs.map((g) => g.text).join("");
      const step = value(stack[1]) - value(stack[0]);
      if (step < 1 || step > 10) continue;
      const even = stack.filter((p, i) => i > 0 && value(p) - value(stack[i - 1]) === step).length;
      if (even < (stack.length - 1) * 0.8) continue;
      // Beside the text, not in it (a table's first column has the row right after it).
      const lo = Math.min(...stack.map((p) => p.u0)), hi = Math.max(...stack.map((p) => p.u1));
      const others = pieces.filter((p) => !stack.includes(p));
      const inner = others.filter((p) => overlap(p.u0, p.u1, lo, hi) > 0).length;
      const left = others.filter((p) => p.u1 <= lo).length, right = others.filter((p) => p.u0 >= hi).length;
      const small = stack[0].s < 0.9 * median(others.map((p) => p.s));
      if (inner <= stack.length * 0.1 && (small || Math.min(left, right) <= stack.length * 0.1)) stack.forEach((p) => found.add(p));
    }
  }
  return found;
}

/** A frame's lines in reading order: lines across the columns divide the page, and between them each column is read down. */
function rowsOfFrame(frame) {
  const all = piecesOf(frame.glyphs);
  const aside = lineNumbers(all);
  const pieces = all.filter((p) => !aside.has(p));
  let lo = Infinity, hi = -Infinity;
  for (const p of pieces) { lo = Math.min(lo, p.u0); hi = Math.max(hi, p.u1); }
  const gutters = frame.gutters = pieces.length ? guttersOf(pieces, hi - lo) : [];
  const cells = [];
  if (!gutters.length) cells.push({ left: -1, right: gutters.length, pieces });
  else {
    const crosses = (p, { a, b }) => !p.hangs && (p.u0 < a - 0.5 * p.s && p.u1 > b + 0.5 * p.s || p.u0 > a - 0.5 * p.s && p.u1 < b + 0.5 * p.s);
    // Columns go on past the lines that showed them, to the next line set across.
    for (const g of gutters) {
      g.from = Infinity; g.to = -Infinity;
      for (const p of pieces) if (crosses(p, g)) {
        if (p.v > g.top) g.from = Math.min(g.from, p.v);
        if (p.v < g.bottom) g.to = Math.max(g.to, p.v);
      }
    }
    const here = (p) => gutters.filter((g) => p.v < g.from && p.v > g.to);
    const across = [], rest = new Set();
    for (const p of pieces) {
      const near = here(p);
      if (!near.length || near.some((g) => crosses(p, g))) across.push(p); else rest.add(p);
    }
    const side = (p) => {
      const near = here(p), middle = (p.u0 + p.u1) / 2;
      const left = near.filter((g) => (g.a + g.b) / 2 <= middle).pop(), right = near.find((g) => (g.a + g.b) / 2 > middle);
      return [left ? gutters.indexOf(left) : -1, right ? gutters.indexOf(right) : gutters.length];
    };
    // The rest of such a line, and the short last line of a paragraph set across the columns.
    for (let i = 0; i < across.length; i++) {
      const p = across[i];
      for (const q of rest) {
        const dv = rise(p, q);
        const sameLine = Math.abs(dv) <= 0.3 * Math.min(p.s, q.s);
        const lastLine = dv > 0 && dv < 1.7 * p.s && Math.abs(p.s - q.s) < 0.1 * p.s && Math.abs(p.u0 - q.u0) < p.s && width(p) > (hi - lo) * 0.6
          && ![...rest].some((r) => r !== q && distance(r, q) > q.s && Math.abs(rise(r, q)) < 0.6 * q.s);
        if (sameLine || lastLine) { across.push(q); rest.delete(q); }
      }
    }
    // Above where the columns show: names side by side under a title. At the very top and bottom: the running head and foot.
    const levels = [...rest].map((p) => p.v), highest = Math.max(...levels), lowest = Math.min(...levels);
    const outside = [...rest].filter((p) => p.v < lowest + 0.3 * p.s || here(p).every((g) => p.v > g.top + 0.5 * p.s));
    const body = median([...rest].flatMap((p) => p.glyphs.map(() => p.s)));
    /** How a line stands in its column: at its left edge ("flush"), in its middle, at its right edge, or none of these (""). */
    const stance = (line) => {
      const [left, right] = side(line[0]), from = gutters[left]?.b ?? lo, to = gutters[right]?.a ?? hi;
      const u0 = Math.min(...line.map((p) => p.u0)), u1 = Math.max(...line.map((p) => p.u1)), near = 3 * line[0].s;
      return u0 - from < (u1 - u0 > 0.5 * (to - from) ? near : line[0].s) ? "flush" : Math.abs(u0 + u1 - from - to) < near ? "middle" : to - u1 < near ? "right" : "";
    };
    for (const p of outside) {
      if (!rest.has(p)) continue;
      const line = outside.filter((q) => Math.abs(rise(p, q)) <= 0.3 * Math.min(p.s, q.s)), sides = new Map();
      for (const q of line) sides.set(side(q)[0], [...(sides.get(side(q)[0]) ?? []), q]);
      if (sides.size < 2) continue;
      const parts = [...sides].sort((a, b) => a[0] - b[0]).map(([, part]) => ({ size: part[0].s, stance: stance(part) }));
      const head = line.some((q) => q.v === highest || q.v === lowest) && ["right", ""].includes(parts.at(-1).stance);
      const names = parts.every((part) => part.stance !== "flush") && parts.some((part) => !part.stance || part.stance === "middle" && part.size > 1.05 * body);
      // Two or three short ones around the middle of the page.
      const u0 = Math.min(...line.map((q) => q.u0)), u1 = Math.max(...line.map((q) => q.u1));
      const centered = u0 - lo > 0.1 * (hi - lo) && Math.abs(u0 + u1 - lo - hi) < 3 * p.s && parts.every((part) => part.stance !== "middle");
      if (head || names || centered) for (const q of line) { across.push(q); rest.delete(q); }
    }
    const dividers = rowsOf(across).sort((a, b) => b.v - a.v);
    const bands = Array.from({ length: dividers.length + 1 }, () => new Map());
    for (const p of rest) {
      const band = bands[dividers.filter((d) => d.v > level(p, (p.u0 + p.u1) / 2) + 0.3 * p.s).length], [left, right] = side(p);
      if (!band.has(left)) band.set(left, { left, right, pieces: [] });
      band.get(left).pieces.push(p);
    }
    for (const [i, band] of bands.entries()) {
      cells.push(...[...band.values()].sort((a, b) => a.left - b.left));
      if (i < dividers.length) cells.push({ left: -1, right: gutters.length, rows: [dividers[i]] });
    }
  }
  if (aside.size) cells.push({ left: -1, right: gutters.length, aside: true, pieces: [...aside] });
  const rows = cells.flatMap((cell) => (cell.rows ?? evened(rowsOf(cell.pieces).sort((a, b) => b.v - a.v)))
    .map((row) => ({ ...row, left: cell.left, right: cell.right, aside: !!cell.aside })));
  setBands(rows);
  return rows;
}

// MARK: Lines

/** The lines among some pieces: what stands on one baseline, with the scripts, accents, fractions and large signs beside it. */
function rowsOf(pieces) {
  const rows = [];
  const weight = (p) => width(p) * p.s;
  for (const p of [...pieces].sort((a, b) => a.hangs - b.hangs || weight(b) - weight(a) || a.order - b.order)) {
    const home = p.hangs ? null : rows.find((row) => {
      if (row.base[0].hangs) return false;
      const near = row.base.reduce((a, b) => distance(b, p) < distance(a, p) ? b : a);
      return Math.abs(rise(p, near)) <= 0.22 * Math.min(p.s, near.s)
        && row.base.every((b) => overlap(b.u0, b.u1, p.u0, p.u1) <= 0.3 * Math.min(width(b), width(p)));
    });
    if (home) home.base.push(p); else rows.push({ base: [p], raised: [] });
  }
  for (const row of rows) measure(row);
  // The lesser ones first: a script of a numerator goes to the numerator, and with it to the line.
  const order = [...rows].sort((a, b) => a.weight - b.weight);
  for (const row of order) {
    for (const p of [...row.base]) {
      let best = null, least = Infinity;
      for (const other of rows) {
        if (other === row || !other.base.length || other.weight <= row.weight && !p.hangs) continue;
        const score = belongs(p, other);
        if (score < least) { best = other; least = score; }
      }
      if (!best) continue;
      best.raised.push(p);
      row.base.splice(row.base.indexOf(p), 1);
      // Its own scripts follow it.
      for (const q of [...row.raised]) {
        if (row.base.length && distance(q, p) > p.s) continue;
        best.raised.push(q);
        row.raised.splice(row.raised.indexOf(q), 1);
      }
    }
  }
  return rows.filter((row) => row.base.length).map(finish);
}

function measure(row) {
  const lead = row.base.reduce((a, b) => width(b) * b.s > width(a) * a.s ? b : a);
  row.lead = lead;
  row.s = lead.s;
  row.v = lead.v;
  row.u0 = Math.min(...row.base.map((p) => p.u0));
  row.u1 = Math.max(...row.base.map((p) => p.u1));
  row.weight = row.base.reduce((sum, p) => sum + width(p) * p.s, 0) * (lead.hangs ? 0.01 : 1);
  row.math = row.base.some((p) => p.glyphs.some((g) => mathSigns.test(g.text)));
}

/** How well a piece fits into a line it does not stand on: less is better, Infinity not at all. */
function belongs(p, row) {
  const s = row.s;
  let covered = 0, near = Infinity, at = row.lead;
  for (const b of row.base) {
    if (distance(b, p) < near) { near = distance(b, p); at = b; }
    if (overlap(b.u0, b.u1, p.u0, p.u1) > 0) for (const g of b.glyphs) covered += Math.max(0, overlap(g.u0, g.u1, p.u0, p.u1));
  }
  const over = covered / Math.max(width(p), 0.1 * p.s), up = rise(p, at) / s;
  const inside = p.u0 > row.u0 - s && p.u1 < row.u1 + s;
  if (p.hangs) return up >= -0.3 && up <= 2.4 && over <= 0.3 && near <= 0.8 * s ? over * 4 + Math.abs(up - 0.85) + near / s : Infinity;
  const score = Math.abs(up) + near / s * 0.5 + over * 0.5;
  // A script: smaller, and right beside or over what it is set to.
  if (p.s <= 0.85 * s && up >= -0.7 && up <= 1 && near <= 0.6 * s && width(p) <= Math.min(width(row), 12 * s)) return score;
  // An accent, half of a fraction: as large as the line, but short, and closer to it than any line of its own could be.
  const accent = p.n === 1 && Math.abs(up) <= 0.6 && near <= 0.2 * s;
  if (Math.abs(up) <= 0.85 && width(p) <= 10 * s && p.s < 1.2 * s && near <= 1.2 * s && (accent || over <= 0.25)) return score;
  // The bounds of a sum, over and under its sign.
  if (Math.abs(up) <= 1.7 && row.math && inside && width(p) <= 6 * s && over <= 0.25 && p.s < s * 1.1) return score + 1;
  return Infinity;
}

/**
 * What runs against the direction of its line (a number in Arabic, an Arabic name in English) turned around: from the order
 * on the page to the order it is read in, or back.
 */
function turnRuns(list, textOf, backwards) {
  const against = (x) => backwards === rightToLeft.test(textOf(x)) ? false : backwards ? /[\p{L}\p{N}]/u.test(textOf(x)) : true;
  const withIt = (x) => backwards ? rightToLeft.test(textOf(x)) : /[\p{L}\p{N}]/u.test(textOf(x)) && !rightToLeft.test(textOf(x));
  const out = [...list], turned = new Set();
  for (let i = 0; i < out.length; i++) {
    if (!against(out[i])) continue;
    let end = i;
    for (let k = i; k < out.length && !withIt(out[k]); k++) if (against(out[k])) end = k;
    const run = out.slice(i, end + 1).reverse();
    out.splice(i, run.length, ...run);
    run.forEach((x) => turned.add(x));
    i = end;
  }
  return { list: out, turned };
}

/** Glyphs from left to right, in the order they are read; `back`: read from right to left. */
function readingOrder(glyphs) {
  const back = glyphs.filter((g) => rightToLeft.test(g.text)).length;
  if (!back) return glyphs;
  const backwards = back > glyphs.filter((g) => /[\p{L}]/u.test(g.text)).length / 2;
  const { list, turned } = turnRuns(backwards ? [...glyphs].reverse() : glyphs, (g) => g.text, backwards);
  for (const g of list) g.back = backwards !== turned.has(g);
  return list;
}

/** The line's glyphs in the order they are read, its height, and how it leans. */
function finish(row) {
  const raised = [...row.raised].sort((a, b) => a.u0 - b.u0);
  // What stands above each other (both halves of a fraction, both scripts of a letter) is read as it was drawn.
  for (let i = 1; i < raised.length; i++) {
    for (let k = i; k > 0 && overlap(raised[k - 1].u0, raised[k - 1].u1, raised[k].u0, raised[k].u1) > 0.15 * Math.min(width(raised[k - 1]), width(raised[k]))
      && raised[k - 1].order > raised[k].order; k--) [raised[k - 1], raised[k]] = [raised[k], raised[k - 1]];
  }
  const base = row.base.flatMap((p) => p.glyphs).sort((a, b) => a.u0 - b.u0 || a.order - b.order);
  const glyphs = [];
  let next = 0;
  for (const g of base) {
    while (next < raised.length && raised[next].u0 + 0.01 < g.u0) glyphs.push(...raised[next++].glyphs);
    glyphs.push(g);
  }
  while (next < raised.length) glyphs.push(...raised[next++].glyphs);
  let { u0, u1 } = row, top = TOP * row.s, bottom = -BOTTOM * row.s;
  for (const p of raised) {
    u0 = Math.min(u0, p.u0); u1 = Math.max(u1, p.u1);
    if (p.hangs) continue;
    const up = level(p, (p.u0 + p.u1) / 2) - lineLevel(row.lead, (p.u0 + p.u1) / 2);
    // Scripts stay within the line's own height; a fraction does not.
    if (up + 0.8 * p.s > top + 0.25 * row.s) top = up + 0.8 * p.s;
    if (up - 0.22 * p.s < bottom - 0.25 * row.s) bottom = up - 0.22 * p.s;
  }
  const { lead } = row;
  return { glyphs: readingOrder(glyphs), u0, u1, s: row.s, v: lineLevel(lead, (u0 + u1) / 2), slope: lead.slope, top, bottom };
}
const lineLevel = (p, u) => p.v + p.slope * (u - p.from);

/**
 * Lines read off a scan are each as high as their letters happened to be: a line without a "p" is lower than the next.
 * What the letters take along the line says better which lines are set alike, and those get one height.
 */
function evened(rows) {
  const sorts = rows.map((row) => {
    if (!row.glyphs.every((g) => g.loose)) return null;
    const steps = [];
    for (const [i, g] of row.glyphs.entries()) if (i && cjk.test(g.text) && cjk.test(row.glyphs[i - 1].text)) steps.push(Math.abs(g.u0 - row.glyphs[i - 1].u0));
    const chinese = steps.length >= 2 && steps.length * 2 >= row.glyphs.length;
    // Chinese letters are as wide as they are high.
    if (chinese) return { chinese, step: clamp(median(steps), 0.65 * row.s, 1.1 * row.s), few: false };
    const count = row.glyphs.length + row.glyphs.filter((g, i) => i && g.space).length;
    return { chinese, step: (row.u1 - row.u0) / count, few: count < 20 };
  });
  const near = (a, b, most) => Math.max(a, b) <= most * Math.min(a, b);
  const alike = (i, k) => sorts[i] && sorts[k] && sorts[i].chinese === sorts[k].chinese && near(rows[i].s, rows[k].s, sorts[i].few || sorts[k].few ? 1.25 : 1.4)
    && (sorts[i].few || sorts[k].few || near(sorts[i].step, sorts[k].step, 1.15));
  for (let from = 0, to; from < rows.length; from = to) {
    for (to = from + 1; to < rows.length && alike(to - 1, to);) to++;
    if (!sorts[from]) continue;
    const group = rows.slice(from, to), steps = group.slice(1).map((row, i) => group[i].v - row.v).filter((step) => step > 0);
    const set = { leading: steps.length ? median(steps) : 0 }, size = median(group.map((row, i) => sorts[from].chinese ? sorts[from + i].step : row.s));
    for (const row of group) {
      if (row.top === TOP * row.s) row.top = TOP * size;
      if (row.bottom === -BOTTOM * row.s) row.bottom = -BOTTOM * size;
      row.v += (TOP - BOTTOM) / 2 * (row.s - size); // About its middle.
      row.s = size;
      row.set = set;
    }
  }
  return rows;
}

/** Lines set at an ordinary distance meet halfway, so a selection has neither holes nor darker seams between them. */
function setBands(rows) {
  for (const row of rows) { row.above = row.top; row.below = row.bottom; }
  const down = [...rows].sort((a, b) => b.v - a.v);
  for (const [i, upper] of down.entries()) {
    let nearest = null;
    for (let k = i + 1; k < down.length; k++) {
      const lower = down[k];
      if (upper.v - lower.v > 6 * upper.s) break;
      if (upper.v - lower.v < 0.3 * Math.min(upper.s, lower.s)) continue;
      if (overlap(upper.u0, upper.u1, lower.u0, lower.u1) < 0.3 * Math.min(upper.u1 - upper.u0, lower.u1 - lower.u0)) continue;
      if (upper.aside !== lower.aside) continue;
      nearest = lower;
      break;
    }
    if (!nearest) continue;
    const from = upper.v + upper.bottom, to = nearest.v + nearest.top, step = upper.v - nearest.v;
    // All the lines set alike on a scan, or none.
    const usual = upper.set && upper.set === nearest.set && Math.abs(step - upper.set.leading) < 0.25 * upper.set.leading ? upper.set.leading : step;
    if (from - to + usual - step > 0.5 * Math.min(upper.s, nearest.s)) continue;
    // Never into the letters of either line.
    const seam = clamp((from + to) / 2, nearest.v + 0.5 * nearest.s, Math.max(upper.v - 0.05 * upper.s, nearest.v + 0.5 * nearest.s));
    upper.below = seam - upper.v;
    nearest.above = seam - nearest.v;
  }
}

// MARK: Where the pointer is

const turned = (frame, x, y) => [x * frame.cos + y * frame.sin, y * frame.cos - x * frame.sin];
const back = (frame, u, v) => [u * frame.cos - v * frame.sin, u * frame.sin + v * frame.cos];
const heightAt = (row, u) => row.v + row.slope * (u - (row.u0 + row.u1) / 2);

/**
 * The place in the text a point stands for: { row, index, aside, off } — before glyph `index` of line `row`, and how far the
 * point is from that line's words, along it and across it. `anchor`: the place a drag began, whose direction and column it
 * keeps to: a pointer in the space between two columns is still beside the first. `body`: only the page's main text.
 */
export function placeAt(layout, x, y, { anchor = null, body = false } = {}) {
  let best = null;
  const from = anchor ? layout.rows[anchor.row] : null;
  for (const [number, frame] of layout.frames.entries()) {
    if (from ? from.frame !== number : body && number > 0) continue;
    const [u, v] = turned(frame, x, y);
    // The middle of each space between columns, or most of the way across it from the column the drag began in.
    const edges = frame.gutters.map(({ a, b }, i) => a + (b - a) * (from?.right === i ? 0.85 : from?.left === i ? 0.15 : 0.5));
    for (const [index, row] of layout.rows.entries()) {
      if (row.frame !== number || u <= (edges[row.left] ?? -Infinity) || u > (edges[row.right] ?? Infinity)) continue;
      const aside = Math.max(row.u0 - u, u - row.u1, 0);
      if (row.aside ? (from ? !from.aside : body || aside > row.s) : from?.aside) continue;
      const height = v - heightAt(row, clamp(u, row.u0, row.u1));
      const off = Math.max(height - row.above, row.below - height, 0);
      const far = Math.hypot(aside, off);
      // By height first: beside a short line is that line, however long its neighbours are. (Lines of another direction by how near they are.)
      if (!best || (best.frame === number ? off < best.off || off === best.off && aside < best.aside : far < best.distance)) {
        best = { row: index, u, v, off, aside, distance: far, frame: number };
      }
    }
  }
  return best && { row: best.row, index: indexAt(layout.rows[best.row], best.u, best.v), aside: best.aside, off: best.off };
}

function indexAt(row, u, v) {
  if (u <= row.u0) return row.glyphs[0].back ? row.glyphs.length : 0;
  if (u >= row.u1) return row.glyphs[0].back ? 0 : row.glyphs.length;
  let best = 0, least = Infinity;
  for (const [i, g] of row.glyphs.entries()) {
    const aside = Math.max(g.u0 - u, u - g.u1, 0);
    // Of glyphs above each other, the one at the pointer's height.
    const score = aside * 1000 + Math.abs(v - g.v - 0.3 * g.s);
    if (score < least) { least = score; best = i; }
  }
  const g = row.glyphs[best];
  return u < (g.u0 + g.u1) / 2 !== !!g.back ? best : best + 1;
}

// MARK: What is selected

export const compare = (a, b) => a.row - b.row || a.index - b.index;

/** From one place to the other, whichever comes first; null when nothing lies between them. */
export function rangeBetween(a, b) {
  const [start, end] = compare(a, b) <= 0 ? [a, b] : [b, a];
  return compare(start, end) === 0 ? null : { start: { row: start.row, index: start.index }, end: { row: end.row, index: end.index } };
}

export function wholePage(layout) {
  const last = layout.rows.length - 1;
  return last < 0 ? null : { start: { row: 0, index: 0 }, end: { row: last, index: layout.rows[last].glyphs.length } };
}

const pageNumber = /^[\s\-–—|·.]*(\p{Nd}{1,4}|[ivxlc]{1,6})[\s\-–—|·.]*$/iu;

/** The words at the top (`from` 0) or bottom (`from` -1) of a page's main text, without numbers, to know a running head by. */
function edgeWords(layout, from) {
  const rows = layout.rows.filter((row) => row.frame === 0 && !row.aside), row = rows.at(from);
  return row ? lineText(row).text.replace(/[\p{Nd}\s]+/gu, "") : "";
}

/**
 * All of the text a place is in (the page's main text without one): what a drag to another page takes from this one. Its
 * page number is left out, and so is a running head or foot: a line that `others`, further pages, have there too.
 */
export function wholeText(layout, place = null, others = []) {
  const own = layout.rows[place?.row ?? 0], rows = [...layout.rows.keys()].filter((i) => layout.rows[i].frame === own.frame && layout.rows[i].aside === own.aside);
  const running = (from) => {
    const text = lineText(layout.rows[rows.at(from)]).text, words = text.replace(/[\p{Nd}\s]+/gu, "");
    return pageNumber.test(text) || words.length > 3 && others.some((other) => edgeWords(other, 0) === words || edgeWords(other, -1) === words);
  };
  for (let i = 0; i < 2 && rows.length > 1 && rows[0] !== place?.row && running(0); i++) rows.shift();
  for (let i = 0; i < 2 && rows.length > 1 && rows.at(-1) !== place?.row && running(-1); i++) rows.pop();
  const last = Math.max(rows.at(-1), place?.row ?? 0);
  return { start: { row: Math.min(rows[0], place?.row ?? rows[0]), index: 0 }, end: { row: last, index: layout.rows[last].glyphs.length } };
}

/** The place one letter ("left", "right") or one line ("up", "down") further, or null at the end of the page. */
export function placeBeside(layout, place, direction) {
  const row = layout.rows[place.row];
  if (direction === "left" || direction === "right") {
    const index = place.index + (direction === "right" ? 1 : -1);
    if (index >= 0 && index <= row.glyphs.length) return { row: place.row, index };
  }
  const step = direction === "left" || direction === "up" ? -1 : 1, next = layout.rows[place.row + step];
  if (!next || next.frame !== row.frame || next.aside !== row.aside) return null;
  if (direction === "left") return { row: place.row + step, index: next.glyphs.length };
  if (direction === "right") return { row: place.row + step, index: 0 };
  const g = row.glyphs[Math.min(place.index, row.glyphs.length - 1)], u = place.index < row.glyphs.length === !g.back ? g.u0 : g.u1;
  return { row: place.row + step, index: indexAt(next, u, next.v) };
}

function* parts(layout, range) {
  for (let r = range.start.row; r <= range.end.row; r++) {
    const row = layout.rows[r];
    if (row.aside && !layout.rows[range.start.row].aside) continue; // The numbers of the lines are not part of the text.
    const from = r === range.start.row ? range.start.index : 0, to = r === range.end.row ? range.end.index : row.glyphs.length;
    if (to > from) yield { row, from, to };
  }
}

/** One four-cornered box a line: top left, top right, bottom left, bottom right as the text runs (the order of QuadPoints).
 *  `marked`: for a highlight that stays, each line at its own height, instead of one line meeting the next. */
export function quadsOf(layout, range, marked = false) {
  const quads = [];
  for (const { row, from, to } of parts(layout, range)) {
    let u0 = Infinity, u1 = -Infinity;
    for (let i = from; i < to; i++) { u0 = Math.min(u0, row.glyphs[i].u0); u1 = Math.max(u1, row.glyphs[i].u1); }
    if (u1 - u0 < 0.05 * row.s) u1 = u0 + 0.1 * row.s;
    const top = marked ? Math.min(row.top, row.above) : row.above, bottom = marked ? Math.max(row.bottom, row.below) : row.below;
    const frame = layout.frames[row.frame];
    const corner = (u, up) => back(frame, u, heightAt(row, u) + up);
    quads.push([...corner(u0, top), ...corner(u1, top), ...corner(u0, bottom), ...corner(u1, bottom)]);
  }
  return quads;
}

const ligatures = { "\uFB00": "ff", "\uFB01": "fi", "\uFB02": "fl", "\uFB03": "ffi", "\uFB04": "ffl", "\uFB05": "st", "\uFB06": "st", "\u00AD": "-" };

/** A line's words, and which glyph each character came from. */
function lineText(row, from = 0, to = row.glyphs.length) {
  let text = "";
  const origin = [];
  for (let i = from; i < to; i++) {
    const g = row.glyphs[i], last = i > from ? row.glyphs[i - 1] : null;
    if (last) {
      const gap = Math.max(g.u0 - last.u1, last.u0 - g.u1), size = Math.max(g.s, last.s);
      const words = !(cjk.test(last.text) && cjk.test(g.text));
      if (g.space && gap > 0.05 * size && words || gap > (words ? 0.25 : 0.9) * size) { text += " "; origin.push(i); }
    }
    const shown = ligatures[g.text] ?? g.text;
    text += shown;
    for (let k = 0; k < shown.length; k++) origin.push(i);
  }
  return { text, origin };
}

/** The words of a range, a line of the page a line. */
export function textOf(layout, range) {
  return [...parts(layout, range)].map(({ row, from, to }) => lineText(row, from, to).text).join("\n");
}

/** The words under a highlight (its quads as a flat list of corners): the glyphs whose middle is in one of its boxes. */
export function textUnder(layout, flat) {
  const areas = [];
  for (let i = 0; i + 7 < flat.length; i += 8) {
    const at = (k) => [flat[i + k], flat[i + k + 1]];
    areas.push([at(0), at(2), at(6), at(4)]);
  }
  const covers = (area, x, y) => {
    let side = 0;
    for (const [i, a] of area.entries()) {
      const b = area[(i + 1) % 4], cross = (b[0] - a[0]) * (y - a[1]) - (b[1] - a[1]) * (x - a[0]);
      if (cross * side < 0) return false;
      if (cross) side = cross;
    }
    return true;
  };
  const lines = [];
  for (const row of layout.rows) {
    // The middle of the letter along the line, and of the line's small letters across it: a script goes with its line.
    const stretches = [];
    for (const [i, g] of row.glyphs.entries()) {
      const u = (g.u0 + g.u1) / 2, [x, y] = back(layout.frames[row.frame], u, heightAt(row, u) + 0.25 * row.s);
      if (!areas.some((area) => covers(area, x, y))) continue;
      // Each stretch of the line by itself: what lies between two highlights is not part of either.
      if (stretches.length && stretches.at(-1).to === i) stretches.at(-1).to = i + 1; else stretches.push({ from: i, to: i + 1 });
    }
    if (stretches.length) lines.push(stretches.map(({ from, to }) => lineText(row, from, to).text).join(" "));
  }
  return lines.join("\n");
}

/** Copied or quoted text as one paragraph: a word broken at a line's end is joined again, and so are lines of Chinese. */
export function flowing(text) {
  return text.replace(/-[^\S\n]*\n\s*/g, "").replace(/\s*\n\s*/g, (gap, at, all) => cjk.test(all[at - 1] ?? "") && cjk.test(all[at + gap.length] ?? "") ? "" : " ")
    .replace(/\s+/g, " ").trim();
}

/** The page's text in reading order, and the range between two offsets in it. */
export function pageText(layout) {
  let text = "";
  const places = [];
  for (const [index, row] of layout.rows.entries()) {
    if (row.aside) continue;
    const line = lineText(row);
    for (const glyph of line.origin) places.push({ row: index, index: glyph });
    places.push({ row: index, index: row.glyphs.length });
    text += line.text + "\n";
  }
  return { text, rangeOf: (start, end) => ({ start: places[start], end: { row: places[end - 1].row, index: places[end - 1].index + 1 } }) };
}

/** The word around a place ("word"), or its line ("line"): what a double and a triple click select. */
export function unitAt(layout, place, unit) {
  const row = layout.rows[place.row];
  const whole = (start, end) => ({ start: { row: place.row, index: start }, end: { row: place.row, index: end } });
  if (unit === "line") return whole(0, row.glyphs.length);
  const { text, origin } = lineText(row);
  const glyph = clamp(place.index, 0, row.glyphs.length - 1);
  for (const part of new Intl.Segmenter(undefined, { granularity: "word" }).segment(text)) {
    const first = origin[part.index], last = origin[part.index + part.segment.length - 1];
    if (part.segment.trim() && glyph >= first && glyph <= last) return whole(first, last + 1);
  }
  return whole(glyph, glyph + 1);
}

// MARK: The glyphs of a page, from pdf.js

/**
 * What `getTextContent({ disableNormalization: true })` gives, as glyphs. An item's `at` says of each glyph what it is and
 * where it starts and ends (added to pdf.js by scripts/copy-pdfjs.mjs), white space being " ".
 */
export function glyphsOf(content) {
  const glyphs = [];
  let space = false;
  for (const item of content.items) {
    if (!item.str || !item.at) { space ||= !!item.str; continue; }
    const [a, b, c, d] = item.transform, down = item.dir === "ttb";
    const size = Math.hypot(c, d) || Math.hypot(a, b);
    if (!(size > 0.5)) continue;
    // Upright letters set downwards stand to both sides of their line.
    const sx = down ? -0.3 * d : 0, sy = down ? 0.3 * c : 0;
    const name = content.styles?.[item.fontName]?.name ?? "";
    const hangs = item.at.length <= 10 && /CMEX|MathExt|MTEX|Extension/i.test(name), loose = /GlyphLess|HiddenHorzOCR/i.test(name);
    let first = true;
    for (let i = 0; i < item.at.length; i += 5) {
      const [text, x, y, ex, ey] = item.at.slice(i, i + 5);
      if (!text.trim()) { space = true; continue; }
      if (!first && /^\p{M}+$/u.test(text)) { glyphs[glyphs.length - 1].text += text; continue; }
      glyphs.push({ text, x: x + sx, y: y + sy, dx: ex - x, dy: ey - y, size, space, loose, hangs });
      space = first = false;
    }
  }
  return glyphs;
}
