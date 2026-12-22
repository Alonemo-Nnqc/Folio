import {
  compare, flowing, glyphsOf, layOutText, pageText, placeAt, placeBeside, quadsOf, rangeBetween, textOf, unitAt, wholePage, wholeText,
} from "./text-selection.mjs";

// The text selected in the reader, kept in page space over any number of pages: neither drawing a page again, zooming, nor
// a page that is not drawn yet changes it. What a drag covers is text-selection.mjs's to say.

const SVG = "http://www.w3.org/2000/svg";
/** How far from the words a press still selects them, along the line and across it (CSS pixels). */
const BESIDE = 28, ABOVE = 6;
const MOST_PAGES = 40;

function pagesOf({ anchor, focus }) {
  const first = Math.min(anchor.page, focus.page);
  return Array.from({ length: Math.abs(anchor.page - focus.page) + 1 }, (_, i) => first + i);
}

export class PageSelection {
  #viewer;
  #pageOf;
  /** Pages laid out. */
  #pages = new Map();
  #loading = new Map();
  #generation = 0;
  /**
   * What is selected: { anchor, focus, unit }, where the drag began and where it is, each { page, x, y, place } (`place` is
   * null until the page's text is there), and what it selects by ("char", "word", "line"). Every press makes a new one.
   */
  #drag = null;
  #frame = 0;

  /** `pageOf(number)`: pdf.js's page as it is shown now. */
  constructor({ viewer, pageOf }) {
    this.#viewer = viewer;
    this.#pageOf = pageOf;
  }

  /** Another document, or one page of it changed: its text is read again. */
  forget(number = null) {
    this.#generation++;
    this.#loading.clear();
    if (number === null) this.#pages.clear(); else this.#pages.delete(number);
    if (number === null || [this.#drag?.anchor.page, this.#drag?.focus.page].includes(number)) this.clear();
  }

  // MARK: The text of the pages

  /** The page's text, read and laid out; at once when it already is. */
  load(number) {
    if (this.#pages.has(number)) return Promise.resolve(this.#pages.get(number));
    if (this.#loading.has(number)) return this.#loading.get(number);
    const generation = this.#generation;
    const loading = (async () => {
      const page = await this.#pageOf(number);
      const content = await page.getTextContent({ disableNormalization: true });
      if (generation !== this.#generation) return null;
      const layout = layOutText(glyphsOf(content));
      this.#keep(number, layout);
      return layout;
    })().finally(() => { if (this.#loading.get(number) === loading) this.#loading.delete(number); });
    this.#loading.set(number, loading);
    return loading;
  }

  #keep(number, layout) {
    this.#pages.set(number, layout);
    const ends = this.#drag ? [this.#drag.anchor, this.#drag.focus] : [], pages = ends.map((end) => end.page), low = Math.min(...pages), high = Math.max(...pages);
    for (const old of this.#pages.keys()) {
      if (this.#pages.size <= MOST_PAGES) break;
      if (old !== number && (old < low || old > high || !pages.length)) this.#pages.delete(old);
    }
    for (const end of ends) if (end.page === number && end.x !== undefined) end.place = null;
    if (number >= low && number <= high) this.repaint();
  }

  #layout(number) { return this.#pages.get(number) ?? null; }

  // MARK: Selecting

  /** The page under a point of the window, or the nearest one, and the point in its space. */
  #at(x, y) {
    let best = null;
    const current = this.#viewer.currentPageNumber;
    for (let number = Math.max(1, current - 8); number <= Math.min(this.#viewer.pagesCount, current + 8); number++) {
      const view = this.#viewer.getPageView(number - 1);
      if (!view?.div || !view.viewport) continue;
      const box = view.div.getBoundingClientRect();
      const distance = Math.hypot(Math.max(box.left - x, x - box.right, 0), Math.max(box.top - y, y - box.bottom, 0));
      if (!best || distance < best.distance) best = { page: number, view, box, distance };
      if (!distance) break;
    }
    if (!best) return null;
    const [px, py] = best.view.viewport.convertToPdfPoint(x - best.box.left, y - best.box.top);
    return { page: best.page, x: px, y: py, scale: best.view.viewport.scale, inside: !best.distance };
  }

  /** Whether a press here is on text, or close beside a line of it (from a margin, say). */
  near(x, y) {
    const at = this.#at(x, y);
    if (!at?.inside) return false;
    const layout = this.#layout(at.page);
    if (!layout) return !!document.elementFromPoint(x, y)?.closest?.(".textLayer span");
    const place = placeAt(layout, at.x, at.y);
    return !!place && place.aside * at.scale <= BESIDE && place.off * at.scale <= ABOVE;
  }

  /** A press: `unit` is what it selects by. */
  begin(x, y, unit = "char") {
    const at = this.#at(x, y);
    if (!at) return;
    const end = { page: at.page, x: at.x, y: at.y, place: null };
    this.#drag = { anchor: end, focus: { ...end }, unit };
    this.load(at.page).catch(() => {});
    this.repaint();
  }

  /** The pointer has moved here, or Shift was held over a press. */
  extend(x, y) {
    const at = this.#drag && this.#at(x, y);
    if (!at) return;
    this.#drag.focus = { page: at.page, x: at.x, y: at.y, place: null };
    for (const page of pagesOf(this.#drag)) if (!this.#layout(page)) this.load(page).catch(() => {});
    this.repaint();
  }

  /** Shift and an arrow key. */
  step(direction) {
    const [range] = this.#ranges(), { anchor, focus, unit } = this.#drag ?? {};
    const place = focus?.place && placeBeside(this.#layout(focus.page), focus.place, direction);
    if (!range || !place) return;
    const start = unit === "char" || anchor.page !== focus.page ? anchor
      : { page: anchor.page, place: compare(anchor.place, focus.place) <= 0 ? range.range.start : range.range.end };
    this.#drag = { anchor: start, focus: { page: focus.page, place }, unit: "char" };
    this.repaint();
  }

  select(page, range) {
    this.#drag = { anchor: { page, place: range.start }, focus: { page, place: range.end }, unit: "char" };
    this.repaint();
  }

  async selectAll(page) {
    const layout = await this.load(page), range = layout && wholePage(layout);
    if (range) this.select(page, range);
  }

  clear() {
    this.#drag = null;
    this.repaint();
  }

  /** The page's text, to find words in: { text, rangeOf(start, end) }. */
  async textOf(page) {
    const layout = await this.load(page);
    return layout ? pageText(layout) : null;
  }

  // MARK: What is selected

  /** The stretch of each page: [{ page, layout, range }]. */
  #ranges(drag = this.#drag) {
    if (!drag) return [];
    const { anchor, focus, unit } = drag;
    for (const end of [anchor, focus]) {
      const layout = !end.place && this.#layout(end.page);
      if (layout) end.place = placeAt(layout, end.x, end.y, end === anchor ? {} : anchor.page === end.page ? { anchor: anchor.place } : { body: true });
    }
    const [first, last] = anchor.page <= focus.page ? [anchor, focus] : [focus, anchor];
    const span = (layout, place) => unit === "char" ? { start: place, end: place } : unitAt(layout, place, unit);
    const found = [];
    for (const page of pagesOf(drag)) {
      const layout = this.#layout(page);
      if (!layout?.rows.length) continue;
      if (page === first.page && !first.place || page === last.page && !last.place) continue;
      let start, end;
      if (first.page === last.page) {
        const a = span(layout, first.place), b = span(layout, last.place);
        start = compare(a.start, b.start) <= 0 ? a.start : b.start;
        end = compare(a.end, b.end) >= 0 ? a.end : b.end;
      } else {
        const place = page === first.page ? first.place : page === last.page ? last.place : null;
        ({ start, end } = wholeText(layout, place, [...this.#pages].filter(([other]) => other !== page).map(([, other]) => other)));
        if (page === first.page) start = span(layout, place).start;
        if (page === last.page) end = span(layout, place).end;
      }
      const range = rangeBetween(start, end);
      if (range) found.push({ page, layout, range });
    }
    return found;
  }

  get isEmpty() { return !this.#ranges().length; }

  /** What the press or drag that just ended chose, once the text of its pages is there (another may have begun by then). */
  async finished() {
    const drag = this.#drag;
    if (drag) for (const page of pagesOf(drag)) await this.load(page).catch(() => {});
    return { found: this.info(drag), current: drag === this.#drag };
  }

  /** The words, a line of the page a line. */
  get lines() { return this.#ranges().map(({ layout, range }) => textOf(layout, range)).join("\n"); }

  /** The words as one paragraph, and the boxes a highlight of them has on each page. */
  info(drag = this.#drag) {
    const ranges = this.#ranges(drag);
    if (!ranges.length) return null;
    return { text: flowing(ranges.map(({ layout, range }) => textOf(layout, range)).join("\n")), pages: ranges.map(({ page, layout, range }) => ({ page, quads: quadsOf(layout, range, true) })) };
  }

  /** Where it is in the window: { rect, end }, all of it and the end of its last line in sight. */
  geometry() {
    const rects = [];
    for (const { page, layout, range } of this.#ranges()) {
      const view = this.#viewer.getPageView(page - 1);
      if (!view?.div || !view.viewport) continue;
      const origin = view.div.getBoundingClientRect();
      for (const q of quadsOf(layout, range)) {
        const corners = [0, 2, 4, 6].map((i) => view.viewport.convertToViewportPoint(q[i], q[i + 1])), xs = corners.map((c) => c[0]), ys = corners.map((c) => c[1]);
        rects.push({ left: origin.left + Math.min(...xs), top: origin.top + Math.min(...ys), right: origin.left + Math.max(...xs), bottom: origin.top + Math.max(...ys) });
      }
    }
    if (!rects.length) return {};
    const visible = rects.filter((r) => r.bottom > 0 && r.top < innerHeight), use = visible.length ? visible : rects, last = use[use.length - 1];
    return {
      rect: { left: Math.min(...use.map((r) => r.left)), top: Math.min(...use.map((r) => r.top)), right: Math.max(...use.map((r) => r.right)), bottom: Math.max(...use.map((r) => r.bottom)) },
      end: { x: last.right, y: last.top, bottom: last.bottom },
    };
  }

  // MARK: Drawing it

  repaint() {
    if (!this.#frame) this.#frame = requestAnimationFrame(() => this.paint());
  }

  /** One shape a page, in the page's own units: no seams between the lines, and it stays in place while the page is resized. */
  paint() {
    cancelAnimationFrame(this.#frame);
    this.#frame = 0;
    const stale = new Set(document.querySelectorAll(".selection-layer"));
    for (const { page, layout, range } of this.#ranges()) {
      const view = this.#viewer.getPageView(page - 1), wrapper = view?.div?.querySelector(".canvasWrapper");
      if (!wrapper) continue; // Painted when the page is drawn.
      const base = view.viewport.clone({ scale: 1 }), P = (x, y) => base.convertToViewportPoint(x, y).map((v) => v.toFixed(2)).join(" ");
      let svg = view.div.querySelector(".selection-layer");
      if (svg) stale.delete(svg);
      else {
        svg = document.createElementNS(SVG, "svg");
        svg.setAttribute("class", "selection-layer");
        svg.setAttribute("preserveAspectRatio", "none");
        svg.appendChild(document.createElementNS(SVG, "path"));
      }
      svg.setAttribute("viewBox", `0 0 ${base.width} ${base.height}`);
      svg.firstChild.setAttribute("d", quadsOf(layout, range).map((q) => `M${P(q[0], q[1])}L${P(q[2], q[3])}L${P(q[6], q[7])}L${P(q[4], q[5])}Z`).join(""));
      if (svg.previousElementSibling !== wrapper) wrapper.after(svg);
    }
    for (const layer of stale) layer.remove();
  }
}
