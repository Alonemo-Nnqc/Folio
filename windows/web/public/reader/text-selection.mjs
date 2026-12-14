// Selection geometry is in CSS pixels. Work along and across each run so the same rules apply to rotated text.
const gap = (a, b, c, d) => Math.max(c - b, a - d, 0);
const overlap = (a, b, c, d) => Math.min(b, d) - Math.max(a, c);
const size = (r) => r.far - r.near;
const middle = (r) => (r.near + r.far) / 2;
const length = (r) => r.end - r.start;

function extend(row, piece) {
  row.start = Math.min(row.start, piece.start);
  row.end = Math.max(row.end, piece.end);
  row.near = Math.min(row.near, piece.near);
  row.far = Math.max(row.far, piece.far);
}

function group(pieces) {
  const rows = [];
  pieces.sort((a, b) => a.start - b.start || a.near - b.near);
  for (const piece of pieces) {
    let best, distance = Infinity;
    for (const row of rows) {
      const base = row.base;
      const small = Math.min(size(base), size(piece));
      const offset = Math.abs(middle(base) - middle(piece));
      const space = gap(row.start, row.end, piece.start, piece.end);
      if (space > 1.35 * small || overlap(base.near, base.far, piece.near, piece.far) < .35 * small ||
          offset > .52 * Math.max(size(base), size(piece))) continue;
      const score = offset + space * .25;
      if (score < distance) { best = row; distance = score; }
    }
    if (!best) { rows.push({ ...piece, base: piece }); continue; }
    extend(best, piece);
    // Use a representative run to test membership, not the expanded box: a tall symbol must not pull in the next line.
    if (length(piece) > length(best.base) && size(piece) >= .75 * size(best.base)) best.base = piece;
  }

  const attached = new Set();
  // Short raised/lowered runs can be entirely outside the baseline band. Attach them only to a close, larger row;
  // like-sized lines, wide fragments and distant columns stay independent.
  for (const script of [...rows].sort((a, b) => size(a) - size(b))) {
    let best, distance = Infinity;
    for (const row of rows) {
      const base = row.base, height = size(base);
      const along = gap(row.start, row.end, script.start, script.end);
      const across = gap(base.near, base.far, script.near, script.far);
      const offset = Math.abs(middle(base) - middle(script));
      if (row === script || attached.has(row) || size(script) > .72 * height || length(script) > 1.6 * height ||
          along > .65 * height || across > .22 * height || offset > .95 * height) continue;
      const score = offset + along;
      if (score < distance) { best = row; distance = score; }
    }
    if (best) { extend(best, script); attached.add(script); }
  }
  return rows.filter((row) => !attached.has(row));
}

/** Cover the selected runs, including raised/lowered symbols, without changing the actual text range. */
export function selectionRows(fragments) {
  const oriented = (vertical) => group(fragments.filter((r) => r.vertical === vertical).map((r) => vertical
    ? { start: r.top, end: r.bottom, near: r.left, far: r.right }
    : { start: r.left, end: r.right, near: r.top, far: r.bottom }));
  const horizontal = oriented(false).map(({ start, end, near, far }) => ({ left: start, right: end, top: near, bottom: far, vertical: false }))
    .sort((a, b) => a.top - b.top || a.left - b.left);
  for (const [i, row] of horizontal.entries()) {
    for (let n = i + 1; n < horizontal.length; n++) {
      const next = horizontal[n];
      if (next.top - row.bottom > (row.bottom - row.top) * .55) break;
      const shared = overlap(row.left, row.right, next.left, next.right);
      if (shared < .55 * Math.min(row.right - row.left, next.right - next.left)) continue;
      // Keep the bounds for markup intact. The shared translucent layer can overlap without darkening the text.
      if (next.top > row.bottom) row.paintBottom = next.top;
      break;
    }
  }
  return horizontal.concat(oriented(true).map(({ start, end, near, far }) => ({ left: near, right: far, top: start, bottom: end, vertical: true })));
}

// Keep native caret positions when there is one. On small gaps and just past the end of a run, look a few pixels
// inward. Probe only locally: dragging in a real gutter or on an illustration must not grab distant text.
export const textProbes = [[0, 0], [-2, 0], [2, 0], [0, -3], [0, 3], [-5, 0], [5, 0], [-4, -3], [4, -3], [-4, 3], [4, 3],
  [0, -6], [0, 6], [-10, 0], [10, 0], [-18, 0], [18, 0], [-28, 0], [28, 0]];

export function textSpan(element) {
  const span = element?.closest?.(".textLayer span:not(.markedContent)");
  return span && !span.closest('[role="img"]') ? span : null;
}

export function nearbyTextCaret(doc, x, y) {
  for (const [dx, dy] of textProbes) {
    const position = doc.caretPositionFromPoint?.(x + dx, y + dy);
    if (position?.offsetNode?.nodeType === 3 && textSpan(position.offsetNode.parentElement)) {
      return { node: position.offsetNode, offset: position.offset, exact: dx === 0 && dy === 0 };
    }
  }
  return null;
}
