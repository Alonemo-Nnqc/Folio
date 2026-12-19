// A tour of a paper's figure (CHAT-20): an agent writes a `folio-figure` block (JSON: the page, the figure, and its
// parts, each with words printed inside the figure as its anchor), then a `### ① …` section on each part. The
// transcript shows the figure as the PDF has it (cut out by the app), a dashed box around each part (the box drawn
// around its label, found in the picture), and beside it the explanation of the part chosen — no scrolling back up to
// the figure. ⤢ opens it on a canvas of its own (figureCanvas.ts).
import type MarkdownIt from "markdown-it";
import { escapeHTML } from "./markdown";
import { activity, expandIcon } from "./icons";
import type { Labels, Paper } from "./types";

/** A part of the figure: the words printed in it (its labels), its name, a line on what it does, and the operations
 *  inside it in the order the data goes through them (`flow`, shown as numbered steps). */
export interface FigurePart { anchor: string[]; name: string; note: string; detail: string; flow: string[] }

export interface FigureSpec {
  /** Stable for the same block: results are kept by it. */
  id: string;
  paper: string | null;
  page: number;
  figure: string | null;
  parts: FigurePart[];
}

/** A place in the figure, as fractions of its picture (from the top left). */
export interface FigureRect { x: number; y: number; w: number; h: number }

/** What the app found: the figure as an image and where each part's label is in it (null: not found), or why there
 *  is no figure. (`pins`: points, from earlier versions.) */
export interface FigureResult {
  src?: string;
  width?: number;
  height?: number;
  labels?: (FigureRect | null)[];
  pins?: ({ x: number; y: number } | null)[];
  error?: string;
  /** The page it was found on, when the agent named another. */
  page?: number;
  /** The part of the page the picture shows: x, y (from the top left), width, height, in points. */
  crop?: FigureCrop;
  /** Boxes the user adjusted by hand on the canvas, kept by the app (null: the box found in the picture). */
  manual?: (ManualRect | null)[];
}

export type FigureCrop = [number, number, number, number];
/** A box adjusted by hand, in fractions of the picture as it was then: `crop` is the part of the page that one showed
 *  (none from earlier versions), so that the box stays on its module when the figure is cut differently later. */
export type ManualRect = FigureRect & { crop?: FigureCrop };

/** The figure's state in the transcript: the part chosen, and the parts' boxes once found in the picture. */
export interface FigureView { selected: number; boxes?: (FigureRect | null)[] }

/** LaTeX in JSON strings is often written with single backslashes (`\frac`), which JSON reads as escapes or refuses:
 *  a backslash before a command name is doubled first. */
function lenientJSON(source: string): unknown {
  try { return JSON.parse(source); } catch { /* below */ }
  try { return JSON.parse(source.replace(/(?<!\\)\\(?=[A-Za-z]{2,}|[{}(),;! _^%$#&|])/g, "\\\\")); } catch { return null; }
}

/** The block's JSON, or null while it is still being written or when it is not a figure tour. */
export function parseFigure(source: string): FigureSpec | null {
  const value = lenientJSON(source);
  if (!value || typeof value !== "object") return null;
  const data = value as Record<string, unknown>;
  const page = Number(data.page);
  if (!Number.isInteger(page) || page < 1 || !Array.isArray(data.parts)) return null;
  const parts = (data.parts as unknown[]).flatMap((raw) => {
    if (!raw || typeof raw !== "object") return [];
    const part = raw as Record<string, unknown>;
    const anchors = (Array.isArray(part.anchor) ? part.anchor : [part.anchor]).map((a) => String(a ?? "").trim()).filter(Boolean);
    const name = String(part.name ?? anchors[0] ?? "").trim();
    if (!name) return [];
    const flow = (Array.isArray(part.flow) ? part.flow : []).map((step) => String(step ?? "").trim()).filter(Boolean).slice(0, 12);
    return [{ anchor: anchors, name, note: String(part.note ?? "").trim(), detail: String(part.detail ?? "").trim(), flow }];
  }).slice(0, 12);
  const paper = typeof data.paper === "string" && data.paper.trim() ? data.paper.trim().toUpperCase() : null;
  const figure = typeof data.figure === "string" && data.figure.trim() ? data.figure.trim() : null;
  const key = JSON.stringify([paper, page, figure, parts.map((p) => p.anchor)]);
  let hash = 5381;
  for (let i = 0; i < key.length; i++) hash = ((hash * 33) ^ key.charCodeAt(i)) >>> 0;
  return { id: `fig-${hash.toString(36)}`, paper, page, figure, parts };
}

export const circled = (n: number) => (n >= 1 && n <= 20 ? String.fromCodePoint(0x2460 + n - 1) : `(${n})`);
const circledNumber = (c: string) => { const code = c.codePointAt(0) ?? 0; return code >= 0x2460 && code <= 0x2473 ? code - 0x2460 + 1 : 0; };

/** The sections on the parts after a figure block (`### ① Name` … up to the next part, or a heading that is not a
 *  part's): taken out of the text, by part number, so that the figure shows them beside it. */
export function splitFigureSections(markdown: string): { text: string; sections: Map<number, string> } {
  const sections = new Map<number, string>();
  const fence = /```folio-figure[^\n]*\n[\s\S]*?```/.exec(markdown);
  if (!fence) return { text: markdown, sections };
  const end = fence.index + fence[0].length;
  const lines = markdown.slice(end).split("\n");
  const kept: string[] = [];
  let current = 0;
  let level = 0;
  const partHeading = /^(#{1,6})\s*(?:\*\*)?\s*([①-⑳])\s*(.*)$/;
  for (const line of lines) {
    const heading = partHeading.exec(line);
    if (heading) {
      current = circledNumber(heading[2]);
      level = heading[1].length;
      sections.set(current, "");
      continue;
    }
    const other = /^(#{1,6})\s/.exec(line);
    // A heading of the same level or above that is not a part's ends the parts ("### 小结").
    if (current && other && other[1].length <= level) current = 0;
    if (current) sections.set(current, (sections.get(current) ?? "") + line + "\n");
    else kept.push(line);
  }
  return { text: markdown.slice(0, end) + kept.join("\n"), sections };
}

/** Everything a figure needs to be drawn, in the transcript or on its canvas. */
export interface FigureData {
  spec: FigureSpec;
  result?: FigureResult;
  boxes?: (FigureRect | null)[];
  /** Boxes adjusted by hand: before the ones found. */
  manual?: (ManualRect | null)[];
  /** Each part's explanation as Markdown: its section, else its `detail`, else its `note`. */
  explanations: string[];
  itemId: string | null;
}

/** The boxes set by hand, in fractions of the picture as it is cut now. One saved by an earlier version does not say
 *  what its picture showed: it is kept where it still has its part's label inside, else the box found is used. */
export function manualRects(result: FigureResult | undefined): (ManualRect | null)[] | undefined {
  const manual = result?.manual, now = result?.crop;
  if (!manual || !now) return manual;
  const fits = (r: FigureRect, label: FigureRect) => {
    const w = Math.min(r.x + r.w, label.x + label.w) - Math.max(r.x, label.x), h = Math.min(r.y + r.h, label.y + label.h) - Math.max(r.y, label.y);
    return w > 0 && h > 0 && w * h >= label.w * label.h * 0.6;
  };
  // Without a label to tell by, such a box goes with the others.
  const sameCut = manual.every((r, i) => !r || !!r.crop || !result.labels?.[i] || fits(r, result.labels[i]!));
  return manual.map((r, i) => {
    if (!r) return null;
    if (!r.crop) return (result.labels?.[i] ? fits(r, result.labels[i]!) : sameCut) ? r : null;
    const [x, y, w, h] = r.crop;
    const left = (x + r.x * w - now[0]) / now[2], top = (y + r.y * h - now[1]) / now[3];
    const right = Math.min(left + (r.w * w) / now[2], 1), bottom = Math.min(top + (r.h * h) / now[3], 1);
    const box = { x: Math.max(left, 0), y: Math.max(top, 0) };
    // Outside of what is shown now: the box found.
    return right - box.x > 0.005 && bottom - box.y > 0.005 ? { ...box, w: right - box.x, h: bottom - box.y, crop: now } : null;
  });
}

export function figureData(spec: FigureSpec, result: FigureResult | undefined, boxes: (FigureRect | null)[] | undefined,
                           sections: Map<number, string>, papers: Paper[]): FigureData {
  const paper = spec.paper ? papers.find((p) => p.label.toUpperCase() === spec.paper) : papers.length === 1 ? papers[0] : undefined;
  return {
    spec, result, boxes, manual: manualRects(result), itemId: paper?.itemId ?? null,
    explanations: spec.parts.map((part, i) => (sections.get(i + 1)?.trim() || part.detail || part.note || "").trim()),
  };
}

/** Where a part is drawn: the box the user set, else the one found, else around its label. */
export function partRect(data: FigureData, index: number): FigureRect | null {
  const box = data.manual?.[index] ?? data.boxes?.[index];
  if (box) return box;
  const label = data.result?.labels?.[index];
  if (label) return { x: label.x - 0.01, y: label.y - 0.012, w: label.w + 0.02, h: label.h + 0.024 };
  const pin = data.result?.pins?.[index];
  return pin ? { x: pin.x - 0.03, y: pin.y - 0.03, w: 0.06, h: 0.06 } : null;
}

/** A part's operations in order: numbered steps joined by arrows (they wrap in a narrow panel). */
export function flowHTML(flow: string[] | undefined): string {
  if (!flow?.length) return "";
  return `<ol class="figure-flow">${flow.map((step, i) => `<li><span class="k">${i + 1}</span><span class="t">${escapeHTML(step)}</span></li>`).join("")}</ol>`;
}

/** The dashed boxes over the picture (in its own coordinates, so they scale with it), and their numbers (of a fixed
 *  size, at each box's corner). */
export function figureOverlay(data: FigureData, selected: number): string {
  const width = data.result?.width ?? 1000, height = data.result?.height ?? 600;
  let boxes = "", badges = "";
  // Each number at its box's corner — unless another is there already (boxes inside or beside each other): then along
  // the box's top edge, or down its side. Sizes as fractions of the picture shown about 400 pixels wide.
  const bw = 22 / 400, bh = bw * (width / height);
  const placed: { x: number; y: number }[] = [];
  const free = (x: number, y: number) => placed.every((p) => Math.abs(p.x - x) >= bw || Math.abs(p.y - y) >= bh);
  data.spec.parts.forEach((part, i) => {
    const r = partRect(data, i);
    if (!r) return;
    let bx = Math.max(r.x, 0.012), by = Math.max(r.y, 0.02);
    for (let step = 0; step < 12 && !free(bx, by); step++) {
      if (bx + bw < Math.min(r.x + r.w, 0.988)) bx += bw;
      else { bx = Math.max(r.x, 0.012); by = Math.min(by + bh, 0.98); }
    }
    placed.push({ x: bx, y: by });
    const on = i === selected ? " on" : "";
    boxes += `<g class="part${on}" data-n="${i + 1}"><title>${escapeHTML(part.name)}</title>` +
      `<rect class="box" x="${(r.x * width).toFixed(1)}" y="${(r.y * height).toFixed(1)}" width="${(r.w * width).toFixed(1)}" height="${(r.h * height).toFixed(1)}" rx="6"/></g>`;
    badges += `<button type="button" class="badge${on}" data-figure-part="${i}" style="--x:${(bx * 100).toFixed(2)}%;--y:${(by * 100).toFixed(2)}%" ` +
      `aria-label="${escapeHTML(part.name)}">${i + 1}</button>`;
  });
  return `<svg class="figure-overlay" viewBox="0 0 ${width} ${height}" preserveAspectRatio="none" aria-hidden="true">${boxes}</svg>${badges}`;
}

/** The figure in the transcript: the picture with its boxes, then the chosen part's explanation beside it, with the
 *  parts' numbers to go from one to another. */
export function figureHTML(data: FigureData, view: FigureView, md: MarkdownIt, labels: Labels): string {
  const { spec, result } = data;
  const page = result?.page ?? spec.page;
  const title = [spec.figure, labels.page.replace("%@", String(page))].filter(Boolean).join(" · ");
  const selected = Math.min(Math.max(view.selected, 0), Math.max(spec.parts.length - 1, 0));
  let canvas: string;
  if (result?.src) {
    const ratio = result.width && result.height ? ` style="aspect-ratio:${result.width} / ${result.height};--ratio:${(result.width / result.height).toFixed(4)}"` : "";
    canvas = `<div class="figure-canvas"${ratio}><img src="${escapeHTML(result.src)}" alt="${escapeHTML(title)}" draggable="false">` +
      figureOverlay(data, selected) +
      `<button type="button" class="figure-expand" data-figure-expand="${spec.id}" aria-label="${escapeHTML(labels.figureExpand)}" data-tip="${escapeHTML(labels.figureExpand)}">${expandIcon}</button></div>`;
  } else if (result?.error) {
    canvas = `<div class="figure-missing">${escapeHTML(result.error)}</div>`;
  } else {
    canvas = `<div class="figure-loading">${activity}<span class="label">${escapeHTML(labels.figureLoading.replace("%@", spec.figure ?? title))}</span></div>`;
  }
  const part = spec.parts[selected];
  const chips = spec.parts.map((p, i) => `<button type="button" class="figure-chip${i === selected ? " on" : ""}" data-figure-part="${i}" title="${escapeHTML(p.name)}">${circled(i + 1)}</button>`).join("");
  const explanation = data.explanations[selected];
  const focus = part ? `<div class="figure-focus" data-figure-focus>` +
    `<div class="figure-focus-head"><span class="n">${circled(selected + 1)}</span><b>${escapeHTML(part.name)}</b>` +
    `<span class="figure-steps"><button type="button" class="figure-step" data-figure-part="${selected - 1}" ${selected === 0 ? "disabled" : ""} aria-label="‹">‹</button>` +
    `<span class="count">${selected + 1} / ${spec.parts.length}</span>` +
    `<button type="button" class="figure-step" data-figure-part="${selected + 1}" ${selected >= spec.parts.length - 1 ? "disabled" : ""} aria-label="›">›</button></span></div>` +
    flowHTML(part.flow) +
    (explanation ? `<div class="figure-focus-body markdown">${md.render(explanation)}</div>` : "") +
    `<div class="figure-chips">${chips}</div></div>` : "";
  return `<figure class="folio-figure" data-key="${spec.id}" data-figure="${spec.id}">` +
    `<figcaption><a class="cite figure-cite" href="#" data-page="${page}" data-label="${escapeHTML(spec.paper ?? "")}" data-item="${escapeHTML(data.itemId ?? "")}" data-quote="" title="${escapeHTML(labels.figureOpen)}">${escapeHTML(title)}</a></figcaption>` +
    canvas + focus + `</figure>`;
}

/** The block as a note has it: the figure's name and page, and its parts as a numbered list. */
export function figureMarkdown(spec: FigureSpec, link: (page: number) => string, page = spec.page): string {
  const head = `**${spec.figure ?? "Figure"}** ${link(page)}`;
  const parts = spec.parts.map((part, index) => `${index + 1}. **${part.name}**${part.note ? ` — ${part.note}` : ""}` +
    (part.flow.length ? `\n   ${part.flow.join(" → ")}` : ""));
  return [head, ...parts].join("\n");
}
