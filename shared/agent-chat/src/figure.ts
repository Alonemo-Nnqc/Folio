// A tour of a paper's figure (CHAT-20): an agent writes a `folio-figure` block (JSON: the page, the figure, and its
// parts, each with words printed inside the figure as its anchor); the transcript shows the figure as the PDF has it,
// cut out by the app, with a numbered mark on each part and a legend that explains them.
import type MarkdownIt from "markdown-it";
import { escapeHTML } from "./markdown";
import type { Labels, Paper } from "./types";

export interface FigurePart { anchor: string; name: string; note: string }

export interface FigureSpec {
  /** Stable for the same block: results are kept by it. */
  id: string;
  paper: string | null;
  page: number;
  figure: string | null;
  parts: FigurePart[];
}

/** What the app found: the figure as an image, and where each part's mark goes (fractions of the image; null: the
 *  anchor was not found), or why there is no figure. */
export interface FigureResult {
  src?: string;
  width?: number;
  height?: number;
  pins?: ({ x: number; y: number } | null)[];
  error?: string;
}

/** The block's JSON, or null while it is still being written or when it is not a figure tour. */
export function parseFigure(source: string): FigureSpec | null {
  let value: unknown;
  try { value = JSON.parse(source); } catch { return null; }
  if (!value || typeof value !== "object") return null;
  const data = value as Record<string, unknown>;
  const page = Number(data.page);
  if (!Number.isInteger(page) || page < 1 || !Array.isArray(data.parts)) return null;
  const parts = (data.parts as unknown[]).flatMap((raw) => {
    if (!raw || typeof raw !== "object") return [];
    const part = raw as Record<string, unknown>;
    const name = String(part.name ?? part.anchor ?? "").trim();
    if (!name) return [];
    return [{ anchor: String(part.anchor ?? "").trim(), name, note: String(part.note ?? "").trim() }];
  }).slice(0, 12);
  const paper = typeof data.paper === "string" && data.paper.trim() ? data.paper.trim().toUpperCase() : null;
  const figure = typeof data.figure === "string" && data.figure.trim() ? data.figure.trim() : null;
  const key = JSON.stringify([paper, page, figure, parts.map((p) => p.anchor)]);
  let hash = 5381;
  for (let i = 0; i < key.length; i++) hash = ((hash * 33) ^ key.charCodeAt(i)) >>> 0;
  return { id: `fig-${hash.toString(36)}`, paper, page, figure, parts };
}

const circled = (n: number) => (n >= 1 && n <= 20 ? String.fromCodePoint(0x2460 + n - 1) : `(${n})`);

/** The figure with its marks and legend. `md` renders the notes (math, citations); `result` is undefined while the app
 *  is still cutting the figure out. */
export function figureHTML(spec: FigureSpec, result: FigureResult | undefined, md: MarkdownIt, papers: Paper[], labels: Labels): string {
  const paper = spec.paper ? papers.find((p) => p.label.toUpperCase() === spec.paper) : papers.length === 1 ? papers[0] : undefined;
  const title = [spec.figure, labels.page.replace("%@", String(spec.page))].filter(Boolean).join(" · ");
  let canvas: string;
  if (result?.src) {
    const pins = (result.pins ?? []).map((pin, index) => pin
      ? `<button type="button" class="pin" data-n="${index + 1}" style="left:${(pin.x * 100).toFixed(2)}%;top:${(pin.y * 100).toFixed(2)}%" aria-label="${escapeHTML(spec.parts[index]?.name ?? "")}">${index + 1}</button>`
      : "").join("");
    const ratio = result.width && result.height ? ` style="aspect-ratio:${result.width} / ${result.height}"` : "";
    canvas = `<div class="figure-canvas"${ratio}><img src="${escapeHTML(result.src)}" alt="${escapeHTML(title)}" draggable="false">${pins}</div>`;
  } else if (result?.error) {
    canvas = `<div class="figure-missing">${escapeHTML(result.error)}</div>`;
  } else {
    canvas = `<div class="figure-loading"><span class="orb" aria-hidden="true"></span><span class="label">${escapeHTML(labels.figureLoading.replace("%@", spec.figure ?? title))}</span></div>`;
  }
  const legend = spec.parts.map((part, index) => {
    const found = result?.pins ? result.pins[index] != null : true;
    return `<li data-n="${index + 1}"${found ? "" : ` class="unplaced"`}><span class="n">${circled(index + 1)}</span><span class="body"><b>${escapeHTML(part.name)}</b>` +
      (part.note ? `<span class="note">${md.renderInline(part.note)}</span>` : "") + `</span></li>`;
  }).join("");
  return `<figure class="folio-figure" data-key="${spec.id}" data-figure="${spec.id}">` +
    `<figcaption><a class="cite figure-cite" href="#" data-page="${spec.page}" data-label="${escapeHTML(spec.paper ?? "")}" data-item="${escapeHTML(paper?.itemId ?? "")}" data-quote="" title="${escapeHTML(labels.figureOpen)}">${escapeHTML(title)}</a></figcaption>` +
    canvas + (legend ? `<ol class="figure-parts">${legend}</ol>` : "") + `</figure>`;
}

/** The block as a note has it: the figure's name and page, and its parts as a numbered list. */
export function figureMarkdown(spec: FigureSpec, link: (page: number) => string): string {
  const head = `**${spec.figure ?? "Figure"}** ${link(spec.page)}`;
  const parts = spec.parts.map((part, index) => `${index + 1}. **${part.name}**${part.note ? ` — ${part.note}` : ""}`);
  return [head, ...parts].join("\n");
}
