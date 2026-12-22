import { LatestPdfOpen, untilAborted, waitForPages } from "./pdf-open.mjs";
import { nearbyTextCaret, selectionRows, textProbes, textSpan } from "./text-selection.mjs";

// Folio's reader page: pdf.js's viewer components plus Folio's tools. Talks to its parent page (reader/ReaderTab.tsx) through
// window messages.
//
// Commands from the app: open, reload, tool, zoom, layout, find, findStep, goto, step, history, theme, shadows, sidebar,
// sidebarTab, scrollTo, selectAnnotation, print, clearSelection, markSelection, textboxAtSelection.
// Messages to the app: ready, error, loaded, page, position, scale, scroll, selection, markup, note, textbox, ink, rectangle, erase,
// eraserStep, link, contextMenu, annotationEdit, annotationClick, annotationComment, annotationDelete, annotationMoved, annotationResized, key, findCount, toolReset.

// The page runs in an iframe of the interface (reader/ReaderTab.tsx), which holds the app's end of the conversation.
const host = {
  postMessage: (message) => parent.postMessage({ folioReader: message }, location.origin),
  addEventListener: (type, listener) => window.addEventListener(type, (e) => { if (e.source === parent) listener(e); }),
};
const post = (message) => host.postMessage(message);
window.addEventListener("error", (e) => {
  if (String(e.message).startsWith("ResizeObserver loop")) return; // harmless, and normal while zooming
  post({ type: "error", message: String(e.message), detail: `${e.filename}:${e.lineno}` });
});
window.addEventListener("unhandledrejection", (e) => post({ type: "error", message: String(e.reason?.message ?? e.reason), detail: String(e.reason?.stack ?? "") }));

// Older WebView2 runtimes first get what pdf.js expects of a current one.
await import("./compat.js");
const pdfjsLib = await import("../pdfjs/build/pdf.min.mjs");
globalThis.pdfjsLib = pdfjsLib;
const { EventBus, PDFViewer, PDFLinkService, PDFFindController } = await import("../pdfjs/web/pdf_viewer.mjs");
pdfjsLib.GlobalWorkerOptions.workerSrc = "./pdf-worker.js";   // pdf.worker.min.mjs, behind compat.js

const container = document.getElementById("viewerContainer");
const eventBus = new EventBus();
const linkService = new PDFLinkService({ eventBus, externalLinkTarget: pdfjsLib.LinkTarget?.BLANK ?? 2 });
const findController = new PDFFindController({ eventBus, linkService });
const viewer = new PDFViewer({
  container, eventBus, linkService, findController,
  textLayerMode: 1,
  // Reads the annotation storage: how annotations changed since loading are taken off the page (syncCanvas).
  annotationMode: pdfjsLib.AnnotationMode.ENABLE_STORAGE,
  annotationEditorMode: pdfjsLib.AnnotationEditorType.DISABLE,
  removePageBorders: false,
  imageResourcesPath: "../pdfjs/web/images/",
  // Keep high-DPI scans from allocating a 256 MiB canvas per page in WebView2.
  maxCanvasPixels: 2 ** 24,
  maxCanvasDim: 8192,
  // pdf.js would paint a selection of its own under Folio's (paintSelection).
  enableSelectionRendering: false,
});
linkService.setViewer(viewer);

let pdf = null;
let pendingPassword = null;
let passwordSequence = 0;
const opens = new LatestPdfOpen();
const renderFailures = new Map();
let tool = "select";
let color = "yellow";
const currentColor = () => color;
/** The pen's width and new text boxes' size, in page points (the tools' menus on the app's toolbar). */
let inkWidth = 2, textSize = 13, rectangleWidth = 2;
/** Each tool's colour (the app's toolbar): markup made from a menu takes its own tool's. */
let toolColors = {};
const markupTool = { Highlight: "highlight", Underline: "underline", StrikeOut: "strike" };
/** Notes and text boxes are drawn by Folio (as on the Mac), whoever wrote them: pdf.js's own icons and text are hidden. */
const ownDrawn = new Set(["Text", "FreeText"]);
let labels = {};
let suppressScroll = 0;
let autoFit = null; // the pdf.js scale keyword while the zoom follows the window
let pageAnnotations = new Map(); // page number -> Folio-editable annotations
let selected = null; // { page, id }
let annotationAuthor = "";
/** Colours from 设置 ▸ 阅读 ▸ 工具条 ▸ 批注颜色与含义: hex, name, enabled, meaning. */
let colorRules = [];
/** The 批注 sidebar's filters: words and chosen colour hexes. */
let annotationQuery = "";
const annotationColorFilter = new Set();
let originals = new Map(); // id -> the entry as the loaded file has it (drawn on the canvas by pdf.js)
let hiddenOnCanvas = new Set();
const undoStack = [], redoStack = [];

const colors = {
  yellow: "rgb(255,217,51)", green: "rgb(115,217,102)", blue: "rgb(102,178,255)",
  pink: "rgb(255,140,191)", purple: "rgb(191,140,255)", red: "rgb(255,89,89)",
  orange: "rgb(255,158,51)", black: "rgb(28,28,31)",
};
const editableTypes = new Set(["Highlight", "Underline", "StrikeOut", "Squiggly", "Text", "FreeText", "Ink", "Square", "Circle", "Line"]);
const movableTypes = new Set(["Text", "FreeText", "Ink", "Square", "Circle", "Line"]);
/** Text markup whose editing bar the app shows when it is clicked. */
const markupAnnotationTypes = new Set(["Highlight", "Underline", "StrikeOut", "Squiggly"]);

const label = (key, fallback = "") => labels[key] ?? fallback;
/** The author written for an automatically translated reply (as the app does); it is shown as 自动翻译, not as a person. */
const TRANSLATION_AUTHOR = "Folio 翻译";
const isTranslation = (a) => !!a && a.author === TRANSLATION_AUTHOR;

// MARK: Opening

async function open({ url, page, scale, top, left, layout, zoom, keepPanes, author, onSwap }) {
  const load = opens.start();
  pendingPassword = null;
  followedZoom = 1;
  performance.clearMarks();
  performance.mark("open-start");
  if (author !== undefined) annotationAuthor = author;
  // A tab that just came forward may not have its size yet.
  for (let i = 0; opens.owns(load) && i < 90 && container.clientWidth === 0; i++) await new Promise((r) => setTimeout(r, 16));
  if (!opens.owns(load)) return null;
  let doc;
  try {
    const task = load.task = pdfjsLib.getDocument({
      url, cMapUrl: "../pdfjs/cmaps/", cMapPacked: true,
      standardFontDataUrl: "../pdfjs/standard_fonts/", wasmUrl: "../pdfjs/wasm/",
      enableXfa: false, isEvalSupported: false, enableHWA: false,
    });
    task.onPassword = (update, reason) => {
      if (!opens.owns(load)) return;
      const request = ++passwordSequence;
      pendingPassword = { update, load, request };
      post({ type: "password", request, wrong: reason === pdfjsLib.PasswordResponses?.INCORRECT_PASSWORD });
    };
    doc = await untilAborted(task.promise, load.signal);
    // Do not discard a readable document for a replacement whose first page cannot even be loaded.
    await untilAborted(doc.getPage(1), AbortSignal.any([load.signal, AbortSignal.timeout(30000)]));
    if (!opens.owns(load)) return null;
    onSwap?.();
    const panes = keepPanes ? scrollTops() : null;
    await waitForPages(viewer, eventBus, doc, load.signal, () => {
      pdf = doc;
      renderFailures.clear();
      swappedPages.clear();
      settling.clear();
      for (const d of swappedDocs.splice(0)) d.destroy().catch(() => {});
      showMessage("");
      pageAnnotations = new Map();
      if (!keepPanes) {
        annotationQuery = "";
        annotationColorFilter.clear();
        const queryInput = document.getElementById("annotationQuery");
        if (queryInput) queryInput.value = "";
      }
      post({ type: "highlights", items: [] });
      originals = new Map();
      hiddenOnCanvas = new Set();
      undoStack.length = redoStack.length = 0;
      selected = null;
      viewer.setDocument(doc);
      linkService.setDocument(doc, null);
      opens.display(load);
    });
    if (!opens.owns(load)) return null;
    if (layout) viewer.spreadMode = layout === "twoUp" ? 1 : 0;
    if (scale) { viewer.currentScale = scale; autoFit = null; }
    else {
      autoFit = zoom === "actualSize" ? "page-actual" : "page-width";
      viewer.currentScaleValue = autoFit;
      if (autoFit === "page-actual") autoFit = null;
    }
    if (page) {
      viewer.scrollPageIntoView({ pageNumber: Math.min(page, doc.numPages), destArray: top != null ? [null, { name: "XYZ" }, left ?? 0, top, null] : undefined });
    }
    post({ type: "loaded", pages: doc.numPages });
    if (editMode) { textBlocks.clear(); asked.clear(); para = null; setTimeout(() => { if (pdf === doc) askForVisibleBlocks(); }, 300); }
    post({ type: "page", page: viewer.currentPageNumber, pages: doc.numPages });
    // Render the page first; populate the side panels only for the document still on screen.
    let begun = false;
    const begin = () => {
      if (begun) return;
      begun = true;
      eventBus.off("pagerendered", rendered);
      setTimeout(async () => {
        const report = (e) => { if (pdf === doc) post({ type: "error", message: String(e?.message ?? e) }); };
        if (pdf !== doc) return;
        buildThumbnails().catch(report);
        buildOutline().catch(report);
        try { await refreshAnnotations(); } catch (e) { report(e); }
        if (pdf !== doc) return;
        if (panes) restoreScrollTops(panes);
        if (lastQuery) find(lastQuery, false, true);
      }, 30);
    };
    const rendered = ({ pageNumber, source, error }) => {
      if (!error && pdf === doc && source === viewer.getPageView(pageNumber - 1)) begin();
    };
    eventBus.on("pagerendered", rendered);
    setTimeout(begin, 1200);
    return load;
  } catch (e) {
    if (!opens.owns(load)) return null;
    pendingPassword = null;
    if (doc && pdf === doc) {
      pdf = null;
      viewer.setDocument(null);
      linkService.setDocument(null, null);
      opens.clear(load);
    } else opens.discard(load);
    post({ type: "error", fatal: true, name: e?.name ?? "", message: String(e?.message ?? e) });
    // A failed reload shouldn't cover up the document that we kept on screen.
    if (!pdf) showMessage(e?.name === "PasswordException" ? label("encrypted") : label("openFailed"));
    return null;
  }
}

function showMessage(text) {
  const box = document.getElementById("message");
  box.textContent = text;
  box.hidden = !text;
}

/** Reload after the app wrote into the file: same place and zoom, and the old picture stays up until the new one is drawn. */
async function reload(url) {
  if (!pdf) return open({ url });
  const position = currentPosition();
  let freeze, loaded;
  suppressScroll++;
  const keepAuto = autoFit;
  selected = null;
  try {
    loaded = await open({ url, page: position.page, scale: viewer.currentScale, top: position.top, left: position.left,
      keepPanes: true, onSwap: () => { freeze = freezeVisiblePages(); } });
    if (!loaded || !opens.owns(loaded)) return;
    autoFit = keepAuto;
    container.scrollLeft = position.scrollLeft;
    container.scrollTop = position.scrollTop;
  } finally {
    suppressScroll--;
    if (freeze) releaseFreeze(freeze, loaded && opens.owns(loaded) ? pdf : null);
  }
}

function freezeVisiblePages() {
  const overlay = document.createElement("div");
  overlay.className = "freeze";
  const box = container.getBoundingClientRect();
  overlay.style.cssText = `left:${box.left}px;top:${box.top}px;width:${box.width}px;height:${box.height}px`;
  for (const canvas of container.querySelectorAll(".page canvas")) {
    if (canvas.closest(".ink-preview")) continue;
    const r = canvas.getBoundingClientRect();
    if (r.bottom < box.top || r.top > box.bottom || r.width === 0) continue;
    const copy = document.createElement("canvas");
    // The temporary overlay needs only screen resolution, not another full PDF page backing store.
    const scale = Math.min(1, Math.sqrt((2 ** 20) / Math.max(1, r.width * r.height)));
    copy.width = Math.max(1, Math.ceil(r.width * scale)); copy.height = Math.max(1, Math.ceil(r.height * scale));
    try { copy.getContext("2d").drawImage(canvas, 0, 0, copy.width, copy.height); } catch { continue; }
    copy.style.cssText = `left:${r.left - box.left}px;top:${r.top - box.top}px;width:${r.width}px;height:${r.height}px`;
    overlay.appendChild(copy);
  }
  overlay.style.background = getComputedStyle(container).backgroundColor;
  document.body.appendChild(overlay);
  return overlay;
}

function releaseFreeze(overlay, doc) {
  if (!doc) { overlay.remove(); return; }
  const finish = () => { clearTimeout(timer); eventBus.off("pagerendered", rendered); overlay.remove(); };
  const rendered = ({ pageNumber, source, error }) => {
    if (pdf !== doc || (!error && source === viewer.getPageView(pageNumber - 1) && pageNumber === viewer.currentPageNumber)) finish();
  };
  const timer = setTimeout(finish, 1500);
  eventBus.on("pagerendered", rendered);
}

function currentPosition() {
  const page = viewer.currentPageNumber;
  const view = viewer.getPageView(page - 1);
  let top = null, left = null;
  if (view?.div) {
    const rect = view.div.getBoundingClientRect();
    const box = container.getBoundingClientRect();
    [left, top] = view.viewport.convertToPdfPoint(box.left - rect.left, box.top - rect.top);
  }
  return { page, top, left, scale: viewer.currentScale, autoScale: autoFit != null, scrollTop: container.scrollTop, scrollLeft: container.scrollLeft };
}

// The zoom follows the window while it is on "fit width", also when the tab first shows (a hidden tab has no size).
new ResizeObserver(() => {
  if (!pdf || container.clientWidth === 0) return;
  if (hold) { followHold(); return; }
  if (autoFit) viewer.currentScaleValue = autoFit;
  viewer.update();
}).observe(container);

// While the panes beside the pages slide, refitting for real on every frame would redraw them all. pdf.js stretches what it has drawn
// (the same way as during a pinch), and draws afresh once, at the end.
const HOLD_MS = 220;
const FIT_PADDING = 40; // what pdf.js leaves beside a page when it fits the width
let hold = null;

function holdFit() {
  clearTimeout(hold?.timer);
  document.body.classList.add("moving");
  hold = {
    scale: hold?.scale ?? viewer.currentScale,
    width: hold?.width ?? container.clientWidth,
    timer: setTimeout(() => {
      hold = null;
      document.body.classList.remove("moving");
      if (!pdf || container.clientWidth === 0) return;
      if (autoFit) viewer.currentScaleValue = autoFit;
      viewer.update();
    }, HOLD_MS),
  };
}

function followHold() {
  if (autoFit !== "page-width" || hold.width <= FIT_PADDING) return;
  const target = hold.scale * Math.max(1, container.clientWidth - FIT_PADDING) / (hold.width - FIT_PADDING);
  const factor = target / viewer.currentScale;
  if (Math.abs(factor - 1) < 0.005) return;
  const box = container.getBoundingClientRect();
  viewer.updateScale({ scaleFactor: factor, origin: [box.left + box.width / 2, box.top + box.height / 2], drawingDelay: HOLD_MS * 2 });
}

// MARK: Events to the app

let positionTimer = 0;
container.addEventListener("scroll", () => {
  if (suppressScroll) return;
  clearTimeout(positionTimer);
  positionTimer = setTimeout(() => post({ type: "position", ...currentPosition() }), 400);
  const view = viewer.getPageView(viewer.currentPageNumber - 1);
  if (view?.div) {
    const fraction = (container.scrollTop - view.div.offsetTop) / Math.max(1, view.div.clientHeight);
    post({ type: "scroll", page: viewer.currentPageNumber, fraction });
  }
}, { passive: true });

eventBus.on("pagechanging", (e) => {
  post({ type: "page", page: e.pageNumber, pages: pdf?.numPages ?? 0 });
  document.querySelectorAll(".thumb").forEach((t) => {
    const current = +t.dataset.page === e.pageNumber;
    t.classList.toggle("current", current);
    if (current && document.getElementById("thumbnails").classList.contains("active")) t.scrollIntoView({ block: "nearest" });
  });
});
eventBus.on("scalechanging", (e) => post({ type: "scale", scale: e.scale }));
// Only retry explicit render failures or a lost 2D context. Black artwork is valid PDF content.
function recoverPage(pageNumber, source, error) {
  if (!pdf || !source || source !== viewer.getPageView(pageNumber - 1)) return;
  const failed = renderFailures.get(pageNumber) ?? 0;
  if (failed >= 2) return;
  renderFailures.set(pageNumber, failed + 1);
  if (failed === 1) {
    post({ type: "error", renderFailure: true, page: pageNumber, message: String(error?.message ?? error) });
    return;
  }
  const doc = pdf;
  requestAnimationFrame(() => {
    if (pdf !== doc || source !== viewer.getPageView(pageNumber - 1)) return;
    source.reset();
    viewer.update();
  });
}
container.addEventListener("contextlost", (event) => {
  const number = Number(event.target.closest?.(".page")?.dataset.pageNumber);
  const view = viewer.getPageView(number - 1);
  if (view?.canvas === event.target) recoverPage(number, view, "Canvas context lost");
}, true);
eventBus.on("pagerendered", ({ pageNumber, source, error }) => {
  if (source !== viewer.getPageView(pageNumber - 1)) return;
  if (error) { recoverPage(pageNumber, source, error); return; }
  drawSelection(pageNumber, source);
  drawMarks(pageNumber, source);
  restoreSelection();
  paintSelection();
});
eventBus.on("pagerender", ({ pageNumber, source }) => drawMarks(pageNumber, source));
eventBus.on("annotationlayerrendered", ({ pageNumber }) => hideSections(viewer.getPageView(pageNumber - 1)));

// MARK: Selection and markup

/**
 * The current selection as lines, per page, in the page's own CSS pixels. The browser still owns character offsets;
 * combine only the rectangles that intersect its range.
 */
function selectionLines() {
  const selection = document.getSelection();
  if (!selection || selection.isCollapsed || selection.rangeCount === 0) return null;
  const range = selection.getRangeAt(0);
  const common = range.commonAncestorContainer;
  const root = common.nodeType === Node.ELEMENT_NODE ? common : common.parentElement;
  if (!root?.closest?.("#viewerContainer") && !root?.querySelector?.(".textLayer")) return null;
  const byPage = new Map();
  const pageOrigins = new Map();
  const piece = document.createRange();
  const walker = document.createTreeWalker(common, NodeFilter.SHOW_TEXT);
  const first = common.nodeType === Node.TEXT_NODE ? common : walker.nextNode();
  for (let node = first; node; node = walker.nextNode()) {
    const inner = textSpan(node.parentElement);
    if (!inner || !range.intersectsNode(node)) continue;
    const start = node === range.startContainer ? range.startOffset : 0;
    const end = node === range.endContainer ? range.endOffset : node.length;
    const text = node.data.slice(start, end).trim();
    if (!text) continue;
    const span = inner.closest('span[role="presentation"]') ?? inner; // a find highlight can be nested inside the run
    const textLayer = span.closest(".textLayer");
    const pageDiv = textLayer?.closest(".page");
    if (!pageDiv || textLayer.hidden) continue;
    piece.setStart(node, start);
    piece.setEnd(node, end);
    const number = +pageDiv.dataset.pageNumber;
    if (!pageOrigins.has(number)) pageOrigins.set(number, pageDiv.getBoundingClientRect());
    const origin = pageOrigins.get(number);
    const box = span.getBoundingClientRect();
    const own = new DOMMatrix(getComputedStyle(span).transform);
    const vertical = (Math.abs(own.b) > Math.abs(own.a)) !== ((+textLayer.dataset.mainRotation || 0) % 180 !== 0);
    for (const rect of piece.getClientRects()) {
      // Keep the exact selected extent along the run, and both the run and range's extent across it (fallback fonts
      // can differ). A separate combining mark can have ink even when it has no advance of its own.
      const advance = vertical ? rect.height : rect.width;
      const crossSize = vertical ? box.width : box.height;
      const pad = advance <= .01 && /^\p{M}+$/u.test(text) ? crossSize * .2 : 0;
      if ((advance <= .01 && !pad) || crossSize <= .01) continue;
      const fragment = vertical
        ? { left: Math.min(box.left, rect.left), right: Math.max(box.right, rect.right), top: rect.top - pad, bottom: rect.bottom + pad }
        : { left: rect.left - pad, right: rect.right + pad, top: Math.min(box.top, rect.top), bottom: Math.max(box.bottom, rect.bottom) };
      if (!byPage.has(number)) byPage.set(number, []);
      byPage.get(number).push({ left: fragment.left - origin.left, right: fragment.right - origin.left,
        top: fragment.top - origin.top, bottom: fragment.bottom - origin.top, vertical });
    }
  }
  if (!byPage.size) return null;
  for (const [page, fragments] of byPage) byPage.set(page, selectionRows(fragments));
  return byPage;
}

/** The current text selection: text plus quads (PDF space, per page). */
function selectionInfo() {
  const byPage = selectionLines();
  if (!byPage) return null;
  const pages = [];
  for (const [page, lines] of byPage) {
    const view = viewer.getPageView(page - 1);
    const quads = lines.map((l) => {
      const [x1, y1] = view.viewport.convertToPdfPoint(l.left, l.top);
      const [x2, y2] = view.viewport.convertToPdfPoint(l.right, l.bottom);
      const left = Math.min(x1, x2), right = Math.max(x1, x2), top = Math.max(y1, y2), bottom = Math.min(y1, y2);
      return [left, top, right, top, left, bottom, right, bottom];
    });
    pages.push({ page, quads });
  }
  const text = document.getSelection().toString().replace(/-\s*\n\s*/g, "").replace(/\s+/g, " ").trim();
  return { text, pages };
}

// The browser only paints a selection over text runs, which leaves holes between words; Folio paints it itself.
let selectionFrame = 0;
// pdf.js hides the text layer while it redraws a page at a new scale, and the browser then drops the selection: it comes back afterwards.
let keptSelection = null;
document.addEventListener("selectionchange", () => {
  const selection = document.getSelection();
  if (selection?.rangeCount && !selection.isCollapsed) {
    const { startContainer, startOffset, endContainer, endOffset } = selection.getRangeAt(0);
    if (startContainer.parentElement?.closest(".textLayer")) keptSelection = { startContainer, startOffset, endContainer, endOffset };
  }
  cancelAnimationFrame(selectionFrame);
  selectionFrame = requestAnimationFrame(paintSelection);
});
document.addEventListener("pointerdown", (e) => { if (e.button === 0) keptSelection = null; }, true);

// MARK: The reading chat (CHAT-08, CHAT-12): showing quoted words, and highlights an agent asks for.

/** Selects `quote` on page `pageNumber` (1-based) and scrolls to it; the whole quote, else the longest run of its first
 *  words found (PDF text breaks lines and hyphenates). Returns selectionInfo() or null. */
let citationFlash = 0;
// Finds the words a citation quotes on a page however the PDF laid them out — line breaks, hyphenation, ligatures,
// curly quotes, Folio's "[Table 2]" markers — by comparing letters and digits only; when the whole quote is not there,
// the longest stretch of its beginning or end that is. As CitationLocator in Swift.
function normalizedChars(text) {
  const out = [];
  let offset = 0;
  for (const ch of text) {
    const folded = ch.normalize("NFKD").toLowerCase();
    for (const c of folded) if (/[\p{L}\p{N}]/u.test(c) && !/\p{Mn}/u.test(c)) out.push({ c, offset, length: ch.length });
    offset += ch.length;
  }
  return out;
}

function locateQuote(quote, text) {
  const cleaned = quote.replace(/^\s*\[(?:Table|Figure|Fig\.?|Equation|Eq\.?|Algorithm|Listing)[^\]]*\]\s*/i, "");
  const needle = normalizedChars(cleaned).map((e) => e.c).join("");
  if (needle.length < 4) return null;
  const hay = normalizedChars(text);
  const joined = hay.map((e) => e.c).join("");
  const range = (start, length) => ({ start: hay[start].offset, end: hay[start + length - 1].offset + hay[start + length - 1].length });
  // Indices in `joined` are per character only when each normalized unit is one UTF-16 unit; map through an array.
  const units = hay.map((e) => e.c);
  const find = (part) => {
    const at = joined.indexOf(part);
    if (at < 0) return -1;
    // Count units before `at` (each unit may be longer than one code unit).
    let length = 0, index = 0;
    while (length < at) length += units[index++].length;
    return index;
  };
  let at = find(needle);
  if (at >= 0) return range(at, [...needle].length);
  const chars = [...needle];
  let length = chars.length - 1;
  while (length >= 12) {
    const head = chars.slice(0, length).join("");
    if ((at = find(head)) >= 0) return range(at, length);
    const tail = chars.slice(chars.length - length).join("");
    if ((at = find(tail)) >= 0) return range(at, length);
    length = length > 40 ? Math.floor(length * 3 / 4) : length - 4;
  }
  return null;
}

async function textLayerOf(pageNumber) {
  let layer = null;
  for (let i = 0; i < 40 && !(layer = viewer.getPageView(pageNumber - 1)?.div?.querySelector(".textLayer:not([hidden])"))?.childNodes.length; i++)
    await new Promise((r) => setTimeout(r, 50));
  return layer;
}

/** Shows `pageNumber` and selects `quote` there, or on a page next to it (agents are sometimes one off). */
async function selectQuote(pageNumber, quote) {
  if (!pdf || pageNumber < 1 || pageNumber > pdf.numPages) throw new Error(`Page ${pageNumber} does not exist.`);
  viewer.currentPageNumber = pageNumber;
  if (!quote) return null;
  for (const number of [pageNumber, pageNumber - 1, pageNumber + 1]) {
    if (number < 1 || number > pdf.numPages) continue;
    if (number !== pageNumber) viewer.currentPageNumber = number;
    const layer = await textLayerOf(number);
    if (!layer) continue;
    const nodes = [];
    const walker = document.createTreeWalker(layer, NodeFilter.SHOW_TEXT);
    let text = "";
    for (let n = walker.nextNode(); n; n = walker.nextNode()) { nodes.push({ node: n, start: text.length }); text += n.data; }
    const found = locateQuote(quote, text);
    if (!found) continue;
    const at = (offset) => {
      const entry = nodes.findLast((e) => e.start <= offset) ?? nodes[0];
      return [entry.node, Math.min(offset - entry.start, entry.node.data.length)];
    };
    const [startNode, startOffset] = at(found.start);
    const [endNode, endOffset] = at(found.end);
    document.getSelection().setBaseAndExtent(startNode, startOffset, endNode, endOffset);
    startNode.parentElement?.scrollIntoView({ block: "center" });
    return selectionInfo();
  }
  viewer.currentPageNumber = pageNumber;
  return null;
}

function clearSelection() {
  keptSelection = null;
  document.getSelection()?.removeAllRanges();
}

function restoreSelection(tries = 10) {
  if (!keptSelection || !document.getSelection()?.isCollapsed) return;
  const { startContainer, startOffset, endContainer, endOffset } = keptSelection;
  if (!startContainer.isConnected || !endContainer.isConnected) { keptSelection = null; return; }
  const hidden = (node) => node.parentElement?.closest(".textLayer")?.hidden;
  if (hidden(startContainer) || hidden(endContainer)) {
    if (tries > 0) setTimeout(() => restoreSelection(tries - 1), 50);
    return;
  }
  document.getSelection().setBaseAndExtent(startContainer, startOffset, endContainer, endOffset);
}

function paintSelection() {
  document.querySelectorAll(".selection-layer").forEach((layer) => layer.remove());
  const byPage = selectionLines();
  if (!byPage) return;
  for (const [page, lines] of byPage) {
    const view = viewer.getPageView(page - 1);
    if (!view?.div) continue;
    const layer = document.createElement("div");
    layer.className = "selection-layer";
    // In shares of the page, so it stays in place while a pinch resizes the page.
    const { width, height } = view.div.getBoundingClientRect();
    for (const l of lines) {
      const box = document.createElement("div");
      const bottom = l.paintBottom ?? l.bottom;
      box.style.cssText = `left:${100 * l.left / width}%;top:${100 * l.top / height}%;width:${100 * (l.right - l.left) / width}%;height:${100 * (bottom - l.top) / height}%`;
      layer.appendChild(box);
    }
    const wrapper = view.div.querySelector(".canvasWrapper");
    if (wrapper) wrapper.after(layer); else view.div.prepend(layer);
  }
}

let lastSelection = null;
let tempCounter = 0;
const tempId = () => `pending-${++tempCounter}`;

function addMarkup(subtype, found, colorOverride = null, contents = "") {
  const color = colorOverride ?? toolColors[markupTool[subtype]] ?? currentColor();
  const changes = [], pages = [], created = [], prior = [];
  for (const { page, quads } of found.pages) {
    const merged = subtype === "Highlight" ? mergeHighlights(page, quads, rgbOfKey(color), contents) : { quads, contents, replaced: [] };
    const temp = tempId(), flat = merged.quads.flat();
    const entry = {
      id: temp, page, subtype, quads: flat, rect: boundsOf(flat), strokes: null, colorKey: color, colorRgb: rgbOfKey(color),
      contents: merged.contents, quoted: found.text, author: annotationAuthor, modified: Date.now(), live: true,
    };
    for (const old of merged.replaced) {
      if (selected?.id === old.id) select(null);
      if (old.quoted) prior.push(old.quoted);
      changes.push({ page, before: old, after: null });
      // Its replies go with it, as they do in the file.
      for (const child of childAnnotations(old.id)) {
        if (selected?.id === child.id) select(null);
        changes.push({ page: child.page, before: child, after: null });
      }
    }
    changes.push({ page, before: null, after: entry });
    created.push({ page, entry });
    pages.push({ page, quads: merged.quads, temp, contents: merged.contents, replaced: merged.replaced.map((a) => a.id) });
    // The words of the whole highlight, once the page's text is read; and each page's own when it runs over two.
    if (merged.replaced.length || found.pages.length > 1) {
      const doc = pdf;
      pageOf(doc, page).then((p) => p.getTextContent()).then((content) => { if (doc === pdf) { entry.quoted = quotedText(content, { quadPoints: entry.quads }); renderAnnotationList(); } }).catch(() => {});
    }
  }
  commit(changes);
  // A highlight merged with earlier ones stands for their words too, so its translation does.
  const earlier = [...new Set(prior)].join(" ");
  const text = earlier ? (earlier.includes(found.text) ? earlier : `${earlier} ${found.text}`) : found.text;
  post({ type: "markup", subtype, color, pages, text });
  return created;
}

/** A new highlight over earlier ones of the same colour on the same lines becomes one with them (as on the Mac): two
 *  over each other would be darker where they cross. Another author's, one with another comment, and one that is not
 *  made of upright rectangles stay as they are. */
function mergeHighlights(page, quads, rgb, contents) {
  const box = (q) => boundsOf(q);
  const boxes = (flat) => {
    const list = [];
    for (let i = 0; i + 7 < flat.length; i += 8) {
      const q = flat.slice(i, i + 8), [l, b, r, t] = box(q);
      if (r - l < 0.5 || t - b < 0.5) return null;
      const corner = (x, y) => [0, 2, 4, 6].some((k) => Math.abs(q[k] - x) < 0.01 && Math.abs(q[k + 1] - y) < 0.01);
      if (![[l, b], [r, b], [l, t], [r, t]].every(([x, y]) => corner(x, y))) return null;
      list.push([l, b, r, t]);
    }
    return list.length ? list : null;
  };
  const sameLine = (a, c) => Math.min(a[2], c[2]) - Math.max(a[0], c[0]) > 0.5 && Math.min(a[3], c[3]) > Math.max(a[1], c[1])
    && Math.abs((a[1] + a[3]) - (c[1] + c[3])) / 2 <= Math.min(a[3] - a[1], c[3] - c[1]) * 0.35;
  let rects = boxes(quads.flat());
  if (!rects) return { quads, contents, replaced: [] };
  const candidates = (pageAnnotations.get(page) ?? [])
    .filter((a) => a.subtype === "Highlight" && !a.parentId && !hasChildren(a.id) && !isPending(a.id) && a.quads?.length && (!a.author || a.author === annotationAuthor)
      && a.colorRgb.every((v, i) => Math.abs(v - rgb[i]) <= 1))
    .map((a) => ({ a, boxes: boxes(a.quads) })).filter((c) => c.boxes);
  const replaced = [];
  for (;;) {
    const index = candidates.findIndex((c) => (!contents || !c.a.contents || contents === c.a.contents) && c.boxes.some((o) => rects.some((r) => sameLine(o, r))));
    if (index < 0) break;
    const [{ a, boxes: old }] = candidates.splice(index, 1);
    replaced.push(a);
    rects.push(...old);
    contents ||= a.contents;
  }
  if (!replaced.length) return { quads, contents, replaced };
  const joined = [];
  for (let rect of rects) {
    for (let i; (i = joined.findIndex((o) => sameLine(o, rect))) >= 0;) {
      const [o] = joined.splice(i, 1);
      rect = [Math.min(o[0], rect[0]), Math.min(o[1], rect[1]), Math.max(o[2], rect[2]), Math.max(o[3], rect[3])];
    }
    joined.push(rect);
  }
  joined.sort((a, c) => (c[1] + c[3]) - (a[1] + a[3]) || a[0] - c[0]);
  return { quads: joined.map(([l, b, r, t]) => [l, t, r, t, l, b, r, b]), contents, replaced };
}

document.addEventListener("mouseup", (e) => {
  if (e.button !== 0) return;
  setTimeout(() => {
    const found = selectionInfo();
    if (!found) { post({ type: "selection", text: "" }); return; }
    if (["highlight", "underline", "strike"].includes(tool)) {
      addMarkup({ highlight: "Highlight", underline: "Underline", strike: "StrikeOut" }[tool], found);
      clearSelection();
      post({ type: "selection", text: "" });
    } else {
      post({ type: "selection", text: found.text, pages: found.pages, done: true, ...selectionGeometry(), clickCount: e.detail });
    }
  }, 0);
});

/** Where the selection is on screen (this page's coordinates): all of it, and the end of its last line (for 划词翻译). */
function selectionGeometry() {
  const selection = document.getSelection();
  if (!selection?.rangeCount) return {};
  const rects = [...selection.getRangeAt(0).getClientRects()].filter((r) => r.width > 0.5 && r.height > 0.5);
  if (!rects.length) return {};
  const visible = rects.filter((r) => r.bottom > 0 && r.top < innerHeight);
  const use = visible.length ? visible : rects;
  const last = use[use.length - 1];
  const union = use.reduce((a, r) => ({ left: Math.min(a.left, r.left), top: Math.min(a.top, r.top), right: Math.max(a.right, r.right), bottom: Math.max(a.bottom, r.bottom) }),
    { left: Infinity, top: Infinity, right: -Infinity, bottom: -Infinity });
  return { rect: union, end: { x: last.right, y: last.top, bottom: last.bottom } };
}
document.addEventListener("pointerdown", (e) => { if (e.button === 0) post({ type: "pointerDown" }); }, true);
// The app's floating layers (menus, popovers, 划词翻译) close on a press here as on one in the app's window, which never sees
// presses inside this page (WIN-30, ui/dismiss.ts): every button, before any tool acts on it.
document.addEventListener("pointerdown", (e) => post({ type: "press", button: e.button }), true);
window.addEventListener("blur", () => post({ type: "blur" }));
// While a layer of the app is open, Esc is the app's: it closes the layer instead of leaving a tool or a selection.
let overlayOpen = false;
container.addEventListener("scroll", () => { post({ type: "viewMoved" }); postTracked(); }, { passive: true });

/** What the app keeps beside a place on a page (a note's card, a text box being written): { page, rect } in page
 *  coordinates. Where it is on screen is sent again as the page scrolls or zooms. */
let tracked = null;
function postTracked() {
  if (!tracked) return;
  const view = viewer.getPageView(tracked.page - 1);
  if (!view?.div || !view.viewport) return;
  const origin = view.div.getBoundingClientRect();
  const [x1, y1] = view.viewport.convertToViewportPoint(tracked.rect[0], tracked.rect[3]);
  const [x2, y2] = view.viewport.convertToViewportPoint(tracked.rect[2], tracked.rect[1]);
  post({ type: "tracked", key: tracked.key, scale: view.viewport.scale,
    anchor: { left: origin.left + Math.min(x1, x2), top: origin.top + Math.min(y1, y2), right: origin.left + Math.max(x1, x2), bottom: origin.top + Math.max(y1, y2) } });
}
eventBus.on("scalechanging", () => requestAnimationFrame(postTracked));
eventBus.on("pagerendered", (e) => { if (tracked && e.pageNumber === tracked.page) postTracked(); });
addEventListener("resize", () => requestAnimationFrame(postTracked));

// MARK: Annotations added or changed since the file was loaded
//
// A change goes into the file at once, but the document on screen is not reloaded: that would redraw every page. New and
// changed annotations are drawn by Folio in a layer over the page; those pdf.js drew from the file are taken off its
// canvas (one page is redrawn, and only when such an old one changes).

function boundsOf(flat) {
  let l = Infinity, b = Infinity, r = -Infinity, t = -Infinity;
  for (let i = 0; i + 1 < flat.length; i += 2) {
    l = Math.min(l, flat[i]); r = Math.max(r, flat[i]);
    b = Math.min(b, flat[i + 1]); t = Math.max(t, flat[i + 1]);
  }
  return [l, b, r, t];
}

/** A preset's name, or a colour mixed by the user ("#RRGGBB"). */
function rgbOfKey(key) {
  if (typeof key === "string" && /^#[0-9a-f]{6}$/i.test(key)) return [1, 3, 5].map((i) => parseInt(key.slice(i, i + 2), 16));
  return (colors[key] ?? colors.yellow).match(/\d+/g).map(Number);
}
const hexOfRgb = (c) => "#" + c.map((v) => Math.round(v).toString(16).padStart(2, "0")).join("").toUpperCase();

function commit(changes) {
  applyChanges(changes, "after");
  undoStack.push(changes);
  redoStack.length = 0;
}

function applyChanges(changes, side) {
  const pages = new Set();
  for (const change of changes) {
    const list = pageAnnotations.get(change.page) ?? [];
    pageAnnotations.set(change.page, list);
    const target = change[side], other = change[side === "after" ? "before" : "after"];
    const id = (target ?? other).id;
    const index = list.findIndex((a) => a.id === id);
    if (target) { if (index >= 0) list[index] = target; else list.push(target); }
    else if (index >= 0) list.splice(index, 1);
    pages.add(change.page);
  }
  for (const page of pages) {
    syncCanvas(page);
    drawMarks(page);
    repaintThumbnail(page);
  }
  renderAnnotationList();
  if (selected) drawSelection(selected.page);
}

/** Old annotations that were changed or deleted must not show from the canvas any more; undoing brings them back. */
function syncCanvas(page) {
  if (!pdf) return;
  const list = pageAnnotations.get(page) ?? [];
  let changed = false;
  for (const original of originals.values()) {
    if (original.page !== page) continue;
    const hide = !list.includes(original) || ownDrawn.has(original.subtype);
    if (hide === hiddenOnCanvas.has(original.id)) continue;
    if (hide) hiddenOnCanvas.add(original.id); else hiddenOnCanvas.delete(original.id);
    pdf.annotationStorage.setValue(original.id, { noView: hide });
    changed = true;
  }
  if (!changed) return;
  const view = viewer.getPageView(page - 1);
  if (!view) return;
  view.reset({ keepAnnotationLayer: true, keepTextLayer: true, keepCanvasWrapper: true });
  viewer.update();
  hideSections(view);
}

/** Notes without a drawing are HTML in pdf.js's annotation layer. */
function hideSections(view) {
  view?.div?.querySelectorAll(".annotationLayer section[data-annotation-id]").forEach((section) => {
    const id = section.dataset.annotationId;
    section.style.display = hiddenOnCanvas.has(id) ? "none" : "";
    // Text boxes have the same tint as while they are being added.
    const entry = originals.get(id);
    if (entry?.subtype === "FreeText") section.style.backgroundColor = `rgba(${entry.colorRgb.join(",")},.25)`;
  });
}

const SVG = "http://www.w3.org/2000/svg";

/** A sticky note as on the Mac: a small upright card in its colour, its top right corner folded, a soft shadow, and
 *  two lines on it once something is written. */
function drawNote(make, a, P) {
  const [x1, y1] = P(a.rect[0], a.rect[3]);
  const [x2, y2] = P(a.rect[2], a.rect[1]);
  const unit = Math.abs(P(1, 0)[0] - P(0, 0)[0]) || 1;
  let width = Math.min(Math.abs(x2 - x1), 16 * unit), height = width * 1.2;
  if (height > Math.abs(y2 - y1)) { height = Math.abs(y2 - y1); width = height / 1.2; }
  const left = Math.min(x1, x2) + (Math.abs(x2 - x1) - width) / 2, top = Math.min(y1, y2);
  const [r, g, b] = a.colorRgb;
  const shade = (k) => `rgb(${Math.round(r * k)},${Math.round(g * k)},${Math.round(b * k)})`;
  const group = make("g", { transform: `translate(${left} ${top}) scale(${width / 16})`, class: "note-card" });
  make("path", { d: "M2.6 0H10.9L16 5.1V16.6A2.6 2.6 0 0 1 13.4 19.2H2.6A2.6 2.6 0 0 1 0 16.6V2.6A2.6 2.6 0 0 1 2.6 0Z", fill: `rgb(${r},${g},${b})`,
    stroke: shade(0.6), "stroke-opacity": 0.35, "stroke-width": 0.5, style: "filter: drop-shadow(0 0.6px 1.4px rgba(0,0,0,.25))" }, group);
  make("path", { d: "M10.9 0L11.7 4.3L16 5.1Z", fill: shade(0.82) }, group);
  if ((a.contents ?? "").trim()) {
    make("path", { d: "M3.5 9.2H12.5M3.5 13H10", stroke: shade(0.45), "stroke-opacity": 0.6, "stroke-width": 1.2, "stroke-linecap": "round", fill: "none" }, group);
  }
}

/** Text boxes as real text over the page, at the page's zoom: sharp at every size. */
function drawTextBoxes(page, view) {
  if (!view?.div || !view.viewport) return;
  const boxes = (pageAnnotations.get(page) ?? []).filter((a) => a.subtype === "FreeText" && !a.parentId && (a.live || ownDrawn.has(a.subtype)) && editingBox !== a.id);
  let layer = view.div.querySelector(".folio-text-boxes");
  if (!boxes.length) { layer?.remove(); return; }
  if (!layer) { layer = document.createElement("div"); layer.className = "folio-text-boxes"; }
  const marks = view.div.querySelector(".folio-marks") ?? view.div.querySelector(".canvasWrapper");
  if (layer.parentElement !== view.div) { if (marks) marks.after(layer); else view.div.prepend(layer); }
  layer.textContent = "";
  const scale = view.viewport.scale;
  for (const a of boxes) {
    const [x1, y1] = view.viewport.convertToViewportPoint(a.rect[0], a.rect[3]);
    const [x2, y2] = view.viewport.convertToViewportPoint(a.rect[2], a.rect[1]);
    const box = document.createElement("div");
    box.className = "free-text";
    Object.assign(box.style, { left: `${Math.min(x1, x2)}px`, top: `${Math.min(y1, y2)}px`, width: `${Math.abs(x2 - x1)}px`, minHeight: `${Math.abs(y2 - y1)}px`,
      fontSize: `${(a.fontSize || 12) * scale}px`, padding: `${2 * scale}px`, color: `rgb(${(a.textRgb ?? [0, 0, 0]).join(",")})` });
    if (a.fillRgb) box.style.background = `rgba(${a.fillRgb.join(",")},.25)`;
    box.textContent = a.contents;
    layer.appendChild(box);
  }
}

function drawMarks(page, source) {
  const view = source ?? viewer.getPageView(page - 1);
  if (!view?.div || !view.viewport) return;
  drawTextBoxes(page, view);
  const live = (pageAnnotations.get(page) ?? []).filter((a) => !a.parentId && (a.live || ownDrawn.has(a.subtype)));
  let svg = view.div.querySelector(".folio-marks");
  if (!live.length) { svg?.remove(); view.div.querySelector(".folio-notes")?.remove(); return; }
  const base = view.viewport.clone({ scale: 1 });
  if (!svg) svg = document.createElementNS(SVG, "svg");
  svg.setAttribute("class", "folio-marks");
  svg.setAttribute("viewBox", `0 0 ${base.width} ${base.height}`);
  svg.setAttribute("preserveAspectRatio", "none");
  svg.textContent = "";
  const wrapper = view.div.querySelector(".canvasWrapper");
  if (svg.parentElement !== view.div || svg.previousElementSibling !== wrapper) {
    if (wrapper) wrapper.after(svg); else view.div.prepend(svg);
  }
  // Notes are paper over the page: drawn apart from the marks, which multiply with it.
  let notes = view.div.querySelector(".folio-notes");
  if (live.some((a) => a.subtype === "Text")) {
    if (!notes) { notes = document.createElementNS(SVG, "svg"); notes.setAttribute("class", "folio-notes"); }
    notes.setAttribute("viewBox", `0 0 ${base.width} ${base.height}`);
    notes.setAttribute("preserveAspectRatio", "none");
    notes.textContent = "";
    if (notes.previousElementSibling !== svg) svg.after(notes);
  } else { notes?.remove(); notes = null; }
  const P = (x, y) => base.convertToViewportPoint(x, y);
  const make = (name, attributes, parent = svg) => {
    const element = document.createElementNS(SVG, name);
    for (const [k, v] of Object.entries(attributes)) element.setAttribute(k, v);
    parent.appendChild(element);
    return element;
  };
  for (const a of live) {
    const fill = `rgb(${a.colorRgb.join(",")})`;
    // One transparency for a whole annotation: where its lines touch, it does not get darker.
    const shapes = a.subtype === "Highlight" ? make("g", { opacity: 0.5 }) : svg;
    if (a.subtype === "Ink") {
      for (const stroke of a.strokes ?? []) {
        const points = [];
        for (let i = 0; i + 1 < stroke.length; i += 2) points.push(P(stroke[i], stroke[i + 1]).join(","));
        make("polyline", { points: points.join(" "), fill: "none", stroke: fill, "stroke-width": a.width || 2, "stroke-linecap": "round", "stroke-linejoin": "round", style: "mix-blend-mode:normal" });
      }
    } else if (a.subtype === "Square") {
      make("rect", { ...rectangleBox(a, P), fill: "none", stroke: fill, "stroke-width": a.width || 1, style: "mix-blend-mode:normal" });
    } else if (a.quads?.length) {
      for (let i = 0; i + 7 < a.quads.length; i += 8) {
        const q = a.quads;
        const [x1, y1] = P(q[i], q[i + 1]), [x2, y2] = P(q[i + 2], q[i + 3]), [x3, y3] = P(q[i + 4], q[i + 5]), [x4, y4] = P(q[i + 6], q[i + 7]);
        if (a.subtype === "Highlight") {
          make("path", { d: `M${x1} ${y1}L${x2} ${y2}L${x4} ${y4}L${x3} ${y3}Z`, fill }, shapes);
        } else {
          const t = a.subtype === "Underline" ? 0.92 : 0.5;
          make("line", { x1: x1 + (x3 - x1) * t, y1: y1 + (y3 - y1) * t, x2: x2 + (x4 - x2) * t, y2: y2 + (y4 - y2) * t, stroke: fill, "stroke-width": Math.max(0.7, Math.hypot(x3 - x1, y3 - y1) * 0.07) });
        }
      }
    } else if (a.subtype === "FreeText") {
      continue; // Text boxes are HTML over the page (drawTextBoxes): text in a scaled SVG comes out soft.
    } else if (a.subtype === "Text") {
      drawNote((name, attributes, parent = notes) => make(name, attributes, parent), a, P);
    }
  }
}

/** A rectangle's line as drawn: inside its bounds, in page units (viewport scale 1) from its top left. */
function rectangleBox(a, P) {
  const [x1, y1] = P(a.rect[0], a.rect[3]), [x2, y2] = P(a.rect[2], a.rect[1]);
  const w = Math.abs(x2 - x1), h = Math.abs(y2 - y1), line = Math.min(a.width || 1, w, h);
  return { x: Math.min(x1, x2) + line / 2, y: Math.min(y1, y2) + line / 2, width: w - line, height: h - line };
}

/** The same marks on a plain canvas: thumbnails and printing. */
function paintMarks(ctx, viewport, page) {
  for (const a of (pageAnnotations.get(page) ?? []).filter((x) => x.live && !x.parentId)) {
    const P = (x, y) => viewport.convertToViewportPoint(x, y);
    const fill = `rgb(${a.colorRgb.join(",")})`;
    ctx.save();
    if (a.subtype === "Ink") {
      ctx.strokeStyle = fill; ctx.lineWidth = 2 * viewport.scale; ctx.lineCap = "round"; ctx.lineJoin = "round";
      for (const stroke of a.strokes ?? []) {
        ctx.beginPath();
        for (let i = 0; i + 1 < stroke.length; i += 2) { const [x, y] = P(stroke[i], stroke[i + 1]); i === 0 ? ctx.moveTo(x, y) : ctx.lineTo(x, y); }
        ctx.stroke();
      }
    } else if (a.subtype === "Square") {
      const line = (a.width || 1) * viewport.scale, [x1, y1] = P(a.rect[0], a.rect[3]), [x2, y2] = P(a.rect[2], a.rect[1]);
      ctx.strokeStyle = fill; ctx.lineWidth = line;
      ctx.strokeRect(Math.min(x1, x2) + line / 2, Math.min(y1, y2) + line / 2, Math.abs(x2 - x1) - line, Math.abs(y2 - y1) - line);
    } else if (a.quads?.length) {
      for (let i = 0; i + 7 < a.quads.length; i += 8) {
        const q = a.quads;
        const [x1, y1] = P(q[i], q[i + 1]), [x2, y2] = P(q[i + 2], q[i + 3]), [x3, y3] = P(q[i + 4], q[i + 5]), [x4, y4] = P(q[i + 6], q[i + 7]);
        if (a.subtype === "Highlight") {
          ctx.globalCompositeOperation = "multiply"; ctx.globalAlpha = 0.5; ctx.fillStyle = fill;
          ctx.beginPath(); ctx.moveTo(x1, y1); ctx.lineTo(x2, y2); ctx.lineTo(x4, y4); ctx.lineTo(x3, y3); ctx.closePath(); ctx.fill();
        } else {
          const t = a.subtype === "Underline" ? 0.92 : 0.5;
          ctx.strokeStyle = fill; ctx.lineWidth = Math.max(0.7, Math.hypot(x3 - x1, y3 - y1) * 0.07);
          ctx.beginPath(); ctx.moveTo(x1 + (x3 - x1) * t, y1 + (y3 - y1) * t); ctx.lineTo(x2 + (x4 - x2) * t, y2 + (y4 - y2) * t); ctx.stroke();
        }
      }
    } else {
      const [x1, y1] = P(a.rect[0], a.rect[3]), [x2, y2] = P(a.rect[2], a.rect[1]);
      ctx.globalAlpha = a.subtype === "FreeText" ? 0.25 : 1; ctx.fillStyle = fill;
      ctx.fillRect(Math.min(x1, x2), Math.min(y1, y2), Math.abs(x2 - x1), Math.abs(y2 - y1));
      if (a.subtype === "FreeText") {
        ctx.globalAlpha = 1; ctx.fillStyle = "#000"; ctx.font = `${12 * viewport.scale}px sans-serif`; ctx.textBaseline = "top";
        ctx.fillText(a.contents, Math.min(x1, x2) + 3 * viewport.scale, Math.min(y1, y2) + 3 * viewport.scale, Math.abs(x2 - x1));
      }
    }
    ctx.restore();
  }
}

async function repaintThumbnail(page) {
  const canvas = document.querySelector(`.thumb[data-page="${page}"]`);
  if (!canvas?.dataset.done || !pdf) return;
  const doc = pdf;
  const pdfPage = await pageOf(doc, page);
  if (doc !== pdf) return;
  const scale = (parseFloat(canvas.style.width) * devicePixelRatio) / pdfPage.getViewport({ scale: 1 }).width;
  const viewport = pdfPage.getViewport({ scale });
  try { await pdfPage.render({ canvas, canvasContext: canvas.getContext("2d"), viewport, annotationMode: pdfjsLib.AnnotationMode.ENABLE_STORAGE }).promise; } catch { return; }
  paintMarks(canvas.getContext("2d"), viewport, page);
}

function findEntry(page, id) { return (pageAnnotations.get(page) ?? []).find((a) => a.id === id); }

/** The replies under an annotation, in the order they were written (children live on the parent's page). */
function childAnnotations(id) {
  const result = [];
  for (const list of pageAnnotations.values()) for (const a of list) if (a.parentId === id) result.push(a);
  return result.sort((a, b) => (a.modified ?? 0) - (b.modified ?? 0));
}
function hasChildren(id) {
  for (const list of pageAnnotations.values()) for (const a of list) if (a.parentId === id) return true;
  return false;
}
function repliesOf(page, parentId) {
  return childAnnotations(parentId).map((r) => ({ id: r.id, contents: r.contents ?? "", author: r.author ?? "", modified: r.modified ?? null, colorKey: r.colorKey ?? null, translation: isTranslation(r) }));
}
function postReplies(page, parentId) {
  if (parentId) post({ type: "annotationReplies", page, parentId, replies: repliesOf(page, parentId) });
}

/** Takes an annotation off the page together with everything written under it, in one undo step. */
function removeEntries(ids, silent = false) {
  const removing = new Set(ids);
  let grew = true;
  while (grew) {
    grew = false;
    for (const list of pageAnnotations.values()) for (const a of list) {
      if (a.parentId && removing.has(a.parentId) && !removing.has(a.id)) { removing.add(a.id); grew = true; }
    }
  }
  const changes = [];
  const parents = new Map();
  for (const page of pageAnnotations.keys()) for (const a of pageAnnotations.get(page) ?? []) {
    if (!removing.has(a.id)) continue;
    if (selected?.id === a.id) select(null);
    if (a.parentId && !removing.has(a.parentId)) parents.set(a.parentId, page);
    changes.push({ page, before: a, after: null });
  }
  if (!changes.length) return;
  (silent ? (c) => applyChanges(c, "after") : commit)(changes);
  for (const [parentId, page] of parents) postReplies(page, parentId);
}

function changedCopy(entry, change) {
  const copy = { ...entry, ...change, live: true };
  return copy;
}

function shifted(entry, dx, dy) {
  const offset = (values) => values && Array.from(values, (v, i) => v + (i % 2 === 0 ? dx : dy));
  return changedCopy(entry, {
    rect: [entry.rect[0] + dx, entry.rect[1] + dy, entry.rect[2] + dx, entry.rect[3] + dy],
    quads: offset(entry.quads),
    strokes: entry.strokes?.map(offset) ?? null,
  });
}

// MARK: Pointer tools: notes, text boxes, ink, selecting and moving annotations

const isPending = (id) => String(id).startsWith("pending-");

/** The text box being written in the app's field (it is not drawn meanwhile). */
let editingBox = null;

/** What the app needs to edit an annotation: its kind, text, colour, author, and for a text box where it stands on
 *  screen (the field is laid over it) with its text's size at this zoom. */
/** A PDF date ("D:20261115103000+08'00'") as milliseconds, or null. */
function pdfDate(value) {
  const m = /^D?:?(\d{4})(\d{2})?(\d{2})?(\d{2})?(\d{2})?(\d{2})?([Zz+-])?(\d{2})?'?(\d{2})?/.exec(String(value ?? ""));
  if (!m) return null;
  const [y, mo = "01", d = "01", h = "00", mi = "00", sec = "00", sign, oh = "00", om = "00"] = m.slice(1);
  const offset = sign === "+" || sign === "-" ? `${sign}${oh}:${om}` : sign ? "Z" : "";
  const time = Date.parse(`${y}-${mo}-${d}T${h}:${mi}:${sec}${offset}`);
  return isNaN(time) ? null : time;
}

function annotationMessage(annotation, hit) {
  const message = { page: hit.number, id: annotation.id, subtype: annotation.subtype, contents: annotation.contents, quoted: annotation.quoted,
    colorKey: annotation.colorKey, author: annotation.author, modified: annotation.modified, scale: hit.view.viewport.scale, rect: annotation.rect,
    parentId: annotation.parentId ?? null, replies: repliesOf(hit.number, annotation.id) };
  {
    const origin = hit.div.getBoundingClientRect();
    const [x1, y1] = hit.view.viewport.convertToViewportPoint(annotation.rect[0], annotation.rect[3]);
    const [x2, y2] = hit.view.viewport.convertToViewportPoint(annotation.rect[2], annotation.rect[1]);
    message.anchor = { left: origin.left + Math.min(x1, x2), top: origin.top + Math.min(y1, y2), right: origin.left + Math.max(x1, x2), bottom: origin.top + Math.max(y1, y2) };
  }
  if (annotation.subtype === "FreeText") {
    const origin = hit.div.getBoundingClientRect();
    const [x1, y1] = hit.view.viewport.convertToViewportPoint(annotation.rect[0], annotation.rect[3]);
    const [x2, y2] = hit.view.viewport.convertToViewportPoint(annotation.rect[2], annotation.rect[1]);
    Object.assign(message, { box: { left: origin.left + Math.min(x1, x2), top: origin.top + Math.min(y1, y2), width: Math.abs(x2 - x1), height: Math.abs(y2 - y1) },
      fontSize: annotation.fontSize || 12, textRgb: annotation.textRgb ?? [0, 0, 0], rect: annotation.rect });
  }
  return message;
}

function pageAt(event) {
  const pageDiv = event.target.closest?.(".page");
  if (!pageDiv) return null;
  const number = +pageDiv.dataset.pageNumber;
  const view = viewer.getPageView(number - 1);
  const origin = pageDiv.getBoundingClientRect();
  const [x, y] = view.viewport.convertToPdfPoint(event.clientX - origin.left, event.clientY - origin.top);
  return { div: pageDiv, number, view, x, y, cssX: event.clientX - origin.left, cssY: event.clientY - origin.top };
}

function annotationAt(hit) {
  const list = pageAnnotations.get(hit.number) ?? [];
  const within = (l, b, r, t) => hit.x >= l - 3 && hit.x <= r + 3 && hit.y >= b - 3 && hit.y <= t + 3;
  for (let i = list.length - 1; i >= 0; i--) {
    if (list[i].parentId) continue;
    const quads = list[i].quads;
    if (quads?.length >= 8) {
      // Markup is its lines: the text beside a short first or last line stays selectable.
      for (let q = 0; q + 7 < quads.length; q += 8) {
        const [l, b, r, t] = boundsOf(quads.slice(q, q + 8));
        if (within(l, b, r, t)) return list[i];
      }
    } else {
      const [l, b, r, t] = list[i].rect;
      // A rectangle is its line: what it frames stays selectable and clickable.
      const reach = (list[i].width || 1) + 3;
      if (list[i].subtype === "Square" && hit.x > l + reach && hit.x < r - reach && hit.y > b + reach && hit.y < t - reach) continue;
      if (within(l, b, r, t)) return list[i];
    }
  }
  return null;
}

function select(annotation, pageNumber) {
  const previous = selected;
  selected = annotation ? { page: pageNumber, id: annotation.id } : null;
  if (previous) drawSelection(previous.page);
  if (selected) drawSelection(selected.page);
}

function drawSelection(pageNumber, source) {
  const view = source ?? viewer.getPageView(pageNumber - 1);
  if (!view?.div) return;
  view.div.querySelector(".annotation-selection")?.remove();
  if (selected?.page !== pageNumber) return;
  const annotation = (pageAnnotations.get(pageNumber) ?? []).find((a) => a.id === selected.id);
  if (!annotation) return;
  const [x1, y1] = view.viewport.convertToViewportPoint(annotation.rect[0], annotation.rect[1]);
  const [x2, y2] = view.viewport.convertToViewportPoint(annotation.rect[2], annotation.rect[3]);
  const box = document.createElement("div");
  box.className = "annotation-selection";
  const sized = annotation.subtype === "Square" && !isPending(annotation.id), gap = sized ? 0 : 3;
  box.style.cssText = `left:${Math.min(x1, x2) - gap}px;top:${Math.min(y1, y2) - gap}px;width:${Math.abs(x2 - x1) + 2 * gap}px;height:${Math.abs(y2 - y1) + 2 * gap}px`;
  if (sized) {
    // Handles to size it by; the dashes would double its own line.
    box.classList.add("sized");
    for (const [hx, hy] of HANDLES) {
      const dot = document.createElement("i");
      dot.style.cssText = `left:${(hx + 1) * 50}%;top:${(hy + 1) * 50}%;cursor:${hx === 0 ? "ns" : hy === 0 ? "ew" : hx === hy ? "nwse" : "nesw"}-resize`;
      box.appendChild(dot);
    }
  }
  view.div.appendChild(box);
}

/** A selected rectangle's handles, as on screen: -1 the left (top), 1 the right (bottom), 0 the middle. */
const HANDLES = [[-1, -1], [0, -1], [1, -1], [1, 0], [1, 1], [0, 1], [-1, 1], [-1, 0]];
/** The least side of a rectangle, in points: less is a click that slipped. */
const LEAST_RECTANGLE = 5;

let drag = null;
let stroke = null;
/** The rectangle being drawn: { hit, preview, start: [x, y], rect } in page space. */
let drawing = null;
/** The rectangle being sized by a handle: { annotation, hit, hx, hy, rect, preview } (hx, hy in page space: up is 1). */
let sizing = null;

/** The page's own box, [left, bottom, right, top]. */
const pageBox = (hit) => boundsOf(Array.from(hit.view.pdfPage.view));
const clamp = (v, low, high) => Math.min(Math.max(v, low), high);

/** A rectangle shown while it is drawn or sized, as it will stay (drawMarks). */
function rectanglePreview(hit, rgb, width) {
  const base = hit.view.viewport.clone({ scale: 1 });
  const svg = document.createElementNS(SVG, "svg");
  svg.setAttribute("class", "ink-preview");
  svg.setAttribute("viewBox", `0 0 ${base.width} ${base.height}`);
  svg.setAttribute("preserveAspectRatio", "none");
  svg.style.mixBlendMode = "normal";
  const shape = document.createElementNS(SVG, "rect");
  for (const [k, v] of Object.entries({ fill: "none", stroke: `rgb(${rgb.join(",")})`, "stroke-width": width })) shape.setAttribute(k, v);
  svg.appendChild(shape);
  hit.div.appendChild(svg);
  return {
    show: (rect) => { for (const [k, v] of Object.entries(rectangleBox({ rect, width }, (x, y) => base.convertToViewportPoint(x, y)))) shape.setAttribute(k, v); },
    remove: () => svg.remove(),
  };
}

/** The pointer on the page a drag started on, in page space, even past its edge. */
function pointOn(hit, e) {
  const origin = hit.div.getBoundingClientRect();
  return hit.view.viewport.convertToPdfPoint(e.clientX - origin.left, e.clientY - origin.top);
}

/** The rectangle with its handle dragged to the pointer, at least LEAST_RECTANGLE a side and on the page. */
function sizedRect({ annotation, hit, hx, hy, offset }, e) {
  let [l, b, r, t] = annotation.rect;
  const [x, y] = pointOn(hit, e), box = pageBox(hit);
  if (hx < 0) l = Math.min(Math.max(x - offset[0], Math.min(box[0], l)), r - LEAST_RECTANGLE);
  if (hx > 0) r = Math.max(Math.min(x - offset[0], Math.max(box[2], r)), l + LEAST_RECTANGLE);
  if (hy < 0) b = Math.min(Math.max(y - offset[1], Math.min(box[1], b)), t - LEAST_RECTANGLE);
  if (hy > 0) t = Math.max(Math.min(y - offset[1], Math.max(box[3], t)), b + LEAST_RECTANGLE);
  return [l, b, r, t];
}

// MARK: Eraser (READER-30)
//
// Dragging erases what the ring passes over from ink annotations (pdf.js's and Folio's), drawn as it goes; on release the
// app cuts the same tracks out of the file (Folio.Core InkEraser), one undo step for the whole drag. Ink still being
// written (a moment after it was drawn) is left alone.

const { eraseStrokes } = await import("./eraser.js");
const ERASER_DIAMETERS = { small: 8, medium: 16, large: 32 };
let eraserSize = "medium";
let erasing = null;

const eraserRadius = () => (ERASER_DIAMETERS[eraserSize] ?? 16) / 2;

/** The ring under the pointer, as large on screen as the eraser at this zoom. */
/** The note tool's pointer is a little note in its colour; the pen's, its tip: a dot as wide as its line. */
function updatePlacingCursors() {
  const scale = viewer.getPageView(Math.max(0, viewer.currentPageNumber - 1))?.viewport?.scale ?? viewer.currentScale * 4 / 3;
  const [r, g, b] = rgbOfKey(toolColors.note ?? "yellow");
  const note = `<svg xmlns="http://www.w3.org/2000/svg" width="18" height="21"><path d="M3.6 1.5H11.4L15.5 5.6V17A2 2 0 0 1 13.5 19H3.6A2 2 0 0 1 1.6 17V3.5A2 2 0 0 1 3.6 1.5Z" fill="rgb(${r},${g},${b})" stroke="rgba(0,0,0,.55)" stroke-width=".8"/><path d="M11.4 1.5V5.6H15.5" fill="none" stroke="rgba(0,0,0,.35)" stroke-width=".7"/></svg>`;
  document.body.style.setProperty("--note-cursor", `url("data:image/svg+xml,${encodeURIComponent(note)}") 8 10, default`);
  const [pr, pg, pb] = rgbOfKey(toolColors.ink ?? "black");
  const dot = Math.max(3, Math.min(40, inkWidth * scale)), size = Math.ceil(dot + 6), half = size / 2;
  const pen = `<svg xmlns="http://www.w3.org/2000/svg" width="${size}" height="${size}"><circle cx="${half}" cy="${half}" r="${dot / 2 + 1.2}" fill="none" stroke="rgba(255,255,255,.9)" stroke-width="1.4"/><circle cx="${half}" cy="${half}" r="${dot / 2 + 2}" fill="none" stroke="rgba(0,0,0,.4)" stroke-width=".6"/><circle cx="${half}" cy="${half}" r="${dot / 2}" fill="rgb(${pr},${pg},${pb})"/></svg>`;
  document.body.style.setProperty("--pen-cursor", `url("data:image/svg+xml,${encodeURIComponent(pen)}") ${Math.floor(half)} ${Math.floor(half)}, default`);
}
eventBus.on("scalechanging", () => { if (tool === "ink") requestAnimationFrame(updatePlacingCursors); });

function updateEraserCursor() {
  const scale = viewer.getPageView(Math.max(0, viewer.currentPageNumber - 1))?.viewport?.scale ?? viewer.currentScale * 4 / 3;
  const size = Math.round(Math.max(6, Math.min(120, (ERASER_DIAMETERS[eraserSize] ?? 16) * scale)));
  const half = size / 2, r = Math.max(1.5, half - 1.5);
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="${size}" height="${size}"><circle cx="${half}" cy="${half}" r="${r}" fill="rgba(255,255,255,.28)" stroke="rgba(0,0,0,.7)" stroke-width="1.2"/><circle cx="${half}" cy="${half}" r="${Math.max(0.5, r - 1.2)}" fill="none" stroke="rgba(255,255,255,.85)" stroke-width="1"/></svg>`;
  document.body.style.setProperty("--eraser-cursor", `url("data:image/svg+xml,${encodeURIComponent(svg)}") ${Math.floor(half)} ${Math.floor(half)}, crosshair`);
}
eventBus.on("scalechanging", () => { if (tool === "eraser") requestAnimationFrame(updateEraserCursor); });

function startErasing(hit) {
  erasing = { page: hit.number, view: hit.view, div: hit.div, path: [], before: new Map(), current: new Map(), frame: 0 };
  continueErasing(hit.x, hit.y);
}

/** One more point of the track: the ink under the newest stretch is cut, and the page redrawn on the next frame. */
function continueErasing(x, y) {
  const e = erasing;
  const last = e.path.length ? e.path.slice(-2) : null;
  e.path.push(x, y);
  const segment = last ? [...last, x, y] : [x, y];
  let changed = false;
  for (const entry of pageAnnotations.get(e.page) ?? []) {
    if (entry.subtype !== "Ink" || isPending(entry.id) || !entry.strokes?.length) continue;
    // Pieces shorter than one and a half line widths are specks: they go too (as on the Mac).
    const left = eraseStrokes(entry.strokes, segment, eraserRadius() + (entry.width ?? 1) / 2, Math.max(1, (entry.width ?? 1) * 1.5));
    if (!left) continue;
    if (!e.before.has(entry.id)) e.before.set(entry.id, entry);
    e.current.set(entry.id, left.length ? changedCopy(entry, { strokes: left, rect: boundsOf(left.flat()) }) : null);
    changed = true;
  }
  if (changed && !e.frame) e.frame = requestAnimationFrame(() => { e.frame = 0; showErasing(e); });
}

/** What the drag has erased so far, on screen (not in the undo history yet). */
function showErasing(e) {
  const list = (pageAnnotations.get(e.page) ?? []).filter((a) => !e.current.has(a.id) || e.current.get(a.id));
  const ids = new Map(list.map((a, i) => [a.id, i]));
  for (const [id, entry] of e.current) if (entry && ids.has(id)) list[ids.get(id)] = entry;
  pageAnnotations.set(e.page, list);
  syncCanvas(e.page);
  drawMarks(e.page);
}

function finishErasing() {
  const e = erasing;
  erasing = null;
  cancelAnimationFrame(e.frame);
  if (!e.before.size) return;
  // Back to how it was, then the whole drag as one change: one undo step, and the thumbnails and list follow.
  const list = pageAnnotations.get(e.page) ?? [];
  for (const [id, original] of e.before) {
    const index = list.findIndex((a) => a.id === id);
    if (index >= 0) list[index] = original; else list.push(original);
  }
  commit([...e.before].map(([id, before]) => ({ page: e.page, before, after: e.current.get(id) ?? null })));
  // The file gets what the page shows: the strokes left of each (none when it was erased completely).
  const results = [...e.before.keys()].map((id) => ({ id, strokes: e.current.get(id)?.strokes ?? [] }));
  post({ type: "erase", page: e.page, ids: [...e.before.keys()], paths: [e.path], radius: eraserRadius(), results });
}

// MARK: Moving the page with the mouse
//
// Dragging from an empty part of the page moves it, as with a hand tool, while dragging from text still selects it. The
// middle button moves the page from anywhere.

let pan = null;

/** Text on this row at the point or close beside it: a drag from there is a selection (from a margin, say). */
function textBeside(x, y) {
  return textProbes.some(([dx, dy]) => textSpan(document.elementFromPoint(x + dx, y + dy)));
}

const canScroll = () => container.scrollHeight > container.clientHeight + 1 || container.scrollWidth > container.clientWidth + 1;
const overScrollbar = (e) => {
  const box = container.getBoundingClientRect();
  return e.clientX - box.left >= container.clientWidth || e.clientY - box.top >= container.clientHeight;
};

function startPan(e) {
  pan = { x: e.clientX, y: e.clientY, left: container.scrollLeft, top: container.scrollTop };
  container.setPointerCapture(e.pointerId);
  document.body.classList.add("panning");
}

function panFromEmptySpace(e) {
  if (tool !== "select" || !canScroll() || overScrollbar(e) || e.target.closest?.("a, .linkAnnotation") || textBeside(e.clientX, e.clientY)) return;
  clearSelection();
  startPan(e);
}

container.addEventListener("pointermove", (e) => {
  if (pan) {
    container.scrollLeft = pan.left - (e.clientX - pan.x);
    container.scrollTop = pan.top - (e.clientY - pan.y);
  } else if (!e.buttons) {
    // A hand over what a drag would move.
    const hand = tool === "select" && canScroll() && !overScrollbar(e) && !e.target.closest?.("a, .linkAnnotation") && !textBeside(e.clientX, e.clientY);
    document.body.classList.toggle("can-pan", hand);
  }
}, true);
container.addEventListener("pointerleave", () => document.body.classList.remove("can-pan"));

function endPan() {
  if (!pan) return false;
  pan = null;
  document.body.classList.remove("panning");
  return true;
}

// MARK: Following a selection to the edge of the view
//
// Past the edge the browser scrolls by itself; this does it already on the way there, and brings the selection along.

const edgeBand = 44;
let selecting = false;
let selectPoint = null;
let edgeFrame = 0;
let textDrag = null;

function beginTextSelection(e) {
  selecting = true;
  selectPoint = null;
  if (e.pointerType !== "mouse" || e.shiftKey || e.ctrlKey || e.metaKey || e.altKey || e.target.closest?.("a, .linkAnnotation")) return;
  const start = nearbyTextCaret(document, e.clientX, e.clientY);
  if (start) textDrag = { start, x: e.clientX, y: e.clientY, moved: false, manual: false };
}

// Chromium can leave a caret in the page container (not in the word) at a small gap or just outside a run.
// Anchor a drag from there on the nearby text; clicks inside a run keep native double-click and word selection.
container.addEventListener("mousedown", (e) => {
  if (pan) { e.preventDefault(); return; }
  if (e.button !== 0 || !textDrag) return;
  if (e.detail !== 1) { textDrag = null; return; }
  const { start } = textDrag;
  if (start.exact) return;
  e.preventDefault();
  start.node.parentElement.closest(".textLayer").focus({ preventScroll: true });
  document.getSelection().collapse(start.node, start.offset);
  textDrag.manual = true;
}, true);

function extendTextSelection(x, y, scrolled = false) {
  const selection = document.getSelection();
  const anchor = selection?.anchorNode;
  if (!textSpan(anchor?.nodeType === Node.TEXT_NODE ? anchor.parentElement : anchor)) return;
  const caret = nearbyTextCaret(document, x, y);
  if (!caret || (!scrolled && caret.exact && !textDrag?.manual)) return;
  if (selection.focusNode !== caret.node || selection.focusOffset !== caret.offset) selection.extend(caret.node, caret.offset);
}

function followSelection() {
  edgeFrame = 0;
  if (!selecting || !selectPoint || pan) return;
  const box = container.getBoundingClientRect();
  const { x, y } = selectPoint;
  const speed = (toEdge) => toEdge >= edgeBand ? 0 : 1 + 7 * (1 - Math.max(toEdge, 0) / edgeBand);
  const down = speed(box.top + container.clientHeight - y) - speed(y - box.top);
  const right = speed(box.left + container.clientWidth - x) - speed(x - box.left);
  if (down || right) {
    const before = [container.scrollLeft, container.scrollTop];
    container.scrollBy(right, down);
    const moved = container.scrollLeft !== before[0] || container.scrollTop !== before[1];
    const inside = x > box.left && x < box.left + container.clientWidth && y > box.top && y < box.top + container.clientHeight;
    // The pointer has not moved, so the browser will not extend the selection over what just came under it.
    if (inside && (moved || textDrag?.moved)) extendTextSelection(x, y, moved);
  } else if (textDrag?.moved) {
    extendTextSelection(x, y);
    return; // No need to keep probing without another mouse move.
  }
  if (down || right) edgeFrame = requestAnimationFrame(followSelection);
}

document.addEventListener("pointermove", (e) => {
  if (!selecting) return;
  selectPoint = { x: e.clientX, y: e.clientY };
  if (textDrag && Math.hypot(selectPoint.x - textDrag.x, selectPoint.y - textDrag.y) >= 3) textDrag.moved = true;
  if (!edgeFrame) edgeFrame = requestAnimationFrame(followSelection);
}, true);
for (const type of ["pointerup", "pointercancel"]) {
  document.addEventListener(type, () => {
    selecting = false;
    cancelAnimationFrame(edgeFrame);
    edgeFrame = 0;
    if (type === "pointercancel") textDrag = null;
  }, true);
}
document.addEventListener("mouseup", (e) => {
  if (e.button !== 0 || !textDrag) return;
  if (textDrag.moved || Math.hypot(e.clientX - textDrag.x, e.clientY - textDrag.y) >= 3) extendTextSelection(e.clientX, e.clientY);
  textDrag = null;
}, true);
window.addEventListener("blur", () => {
  selecting = false;
  textDrag = null;
  cancelAnimationFrame(edgeFrame);
  edgeFrame = 0;
});

container.addEventListener("pointerdown", (e) => {
  // The edit layer's paragraphs, editor and buttons are its own: no selecting, no panning (which would capture the
  // pointer and take the click from 完成).
  if (editMode && e.target.closest?.(".folio-edit-layer")) return;
  if (e.button === 1 && e.pointerType === "mouse") {
    e.preventDefault();
    startPan(e);
    return;
  }
  if (e.button !== 0) return;
  textDrag = null;
  const hit = pageAt(e);
  if (!hit) {
    if (tool === "select") select(null);
    panFromEmptySpace(e);
    return;
  }
  if (tool === "note" || tool === "textbox") {
    e.preventDefault();
    clearSelection();
    // On a note (or a text box) of its own kind, the tool opens it rather than adding another.
    const existing = annotationAt(hit);
    if (existing && !isPending(existing.id) && existing.subtype === (tool === "note" ? "Text" : "FreeText")) {
      select(existing, hit.number);
      post({ type: "annotationEdit", ...annotationMessage(existing, hit), clientX: e.clientX, clientY: e.clientY });
      return;
    }
    post({ type: tool, page: hit.number, x: hit.x, y: hit.y, clientX: e.clientX, clientY: e.clientY, color, textSize, scale: hit.view.viewport.scale });
    return;
  }
  if (tool === "eraser") {
    e.preventDefault();
    clearSelection();
    container.setPointerCapture(e.pointerId);
    startErasing(hit);
    return;
  }
  if (tool === "ink") {
    e.preventDefault();
    container.setPointerCapture(e.pointerId);
    // The stroke is drawn as it will stay: the same line in the same kind of layer as the finished one (drawMarks), so
    // nothing changes on screen when it is let go.
    const base = hit.view.viewport.clone({ scale: 1 });
    const canvas = document.createElementNS(SVG, "svg");
    canvas.setAttribute("class", "ink-preview");
    canvas.setAttribute("viewBox", `0 0 ${base.width} ${base.height}`);
    canvas.setAttribute("preserveAspectRatio", "none");
    const line = document.createElementNS(SVG, "polyline");
    const [r, g, b] = rgbOfKey(color);
    for (const [k, v] of Object.entries({ fill: "none", stroke: `rgb(${r},${g},${b})`, "stroke-width": inkWidth, "stroke-linecap": "round", "stroke-linejoin": "round" })) line.setAttribute(k, v);
    canvas.appendChild(line);
    hit.div.appendChild(canvas);
    stroke = { canvas, line, base, hit, points: [[hit.cssX, hit.cssY]], drawn: [] };
    extendStroke(hit.cssX, hit.cssY);
    return;
  }
  if (tool === "rectangle") {
    e.preventDefault();
    clearSelection();
    container.setPointerCapture(e.pointerId);
    const box = pageBox(hit), start = [clamp(hit.x, box[0], box[2]), clamp(hit.y, box[1], box[3])];
    drawing = { hit, start, rect: null, preview: rectanglePreview(hit, rgbOfKey(color), rectangleWidth) };
    return;
  }
  if (tool !== "select") {
    select(null);
    if (["highlight", "underline", "strike"].includes(tool)) beginTextSelection(e);
    return;
  }
  const clicks = pressCount(e); // A pointer event does not count clicks itself.
  // The handles of the rectangle selected come first: they reach past its line.
  const chosen = selected?.page === hit.number && !isPending(selected.id) ? findEntry(hit.number, selected.id) : null;
  let best = null;
  if (chosen?.subtype === "Square") {
    for (const [sx, sy] of HANDLES) {
      const [x1, y1] = hit.view.viewport.convertToViewportPoint(chosen.rect[0], chosen.rect[1]);
      const [x2, y2] = hit.view.viewport.convertToViewportPoint(chosen.rect[2], chosen.rect[3]);
      const cx = (Math.min(x1, x2) + Math.max(x1, x2)) / 2 + sx * Math.abs(x2 - x1) / 2, cy = (Math.min(y1, y2) + Math.max(y1, y2)) / 2 + sy * Math.abs(y2 - y1) / 2;
      const distance = Math.hypot(cx - hit.cssX, cy - hit.cssY);
      if (distance <= 8 && (!best || distance < best.distance)) best = { distance, at: hit.view.viewport.convertToPdfPoint(cx, cy) };
    }
    if (best && clicks !== 2) {
      e.preventDefault();
      container.setPointerCapture(e.pointerId);
      // Which sides it moves, in page space (a turned page turns them).
      const [l, b, r, t] = chosen.rect, [px, py] = best.at;
      const side = (v, low, high) => (Math.abs(v - low) < 0.01 ? -1 : Math.abs(v - high) < 0.01 ? 1 : 0);
      sizing = { annotation: chosen, hit, hx: side(px, l, r), hy: side(py, b, t), offset: [hit.x - px, hit.y - py], rect: null, preview: null };
      return;
    }
  }
  const annotation = best ? chosen : annotationAt(hit);
  if (!annotation) {
    select(null);
    panFromEmptySpace(e);
    if (!pan) beginTextSelection(e);
    return;
  }
  // An annotation under the pointer wins over text selection, as in the macOS reader.
  e.preventDefault();
  clearSelection();
  select(annotation, hit.number);
  if (isPending(annotation.id)) return; // Still being written: a moment later it can be edited.
  if (clicks === 2 && ["Text", "FreeText", "Square"].includes(annotation.subtype)) {
    post({ type: "annotationEdit", ...annotationMessage(annotation, hit), clientX: e.clientX, clientY: e.clientY });
  } else if (markupAnnotationTypes.has(annotation.subtype)) {
    post({ type: "annotationClick", ...annotationMessage(annotation, hit), clientX: e.clientX, clientY: e.clientY });
  } else if (movableTypes.has(annotation.subtype)) {
    container.setPointerCapture(e.pointerId);
    drag = { annotation, hit, startX: e.clientX, startY: e.clientY, moved: false, box: hit.div.querySelector(".annotation-selection") };
  }
}, true);

container.addEventListener("pointermove", (e) => {
  if (erasing) {
    // Over the page it started on, even past its edge (the track just goes on outside).
    const origin = erasing.div.getBoundingClientRect();
    const events = e.getCoalescedEvents?.() ?? [];
    for (const event of events.length ? events : [e]) {
      const [x, y] = erasing.view.viewport.convertToPdfPoint(event.clientX - origin.left, event.clientY - origin.top);
      continueErasing(x, y);
    }
    return;
  }
  if (drawing) {
    const box = pageBox(drawing.hit), [px, py] = pointOn(drawing.hit, e), [sx, sy] = drawing.start;
    const x = clamp(px, box[0], box[2]), y = clamp(py, box[1], box[3]);
    drawing.rect = [Math.min(sx, x), Math.min(sy, y), Math.max(sx, x), Math.max(sy, y)];
    drawing.preview.show(drawing.rect);
    return;
  }
  if (sizing) {
    sizing.rect = sizedRect(sizing, e);
    if (!sizing.preview) {
      sizing.preview = rectanglePreview(sizing.hit, sizing.annotation.colorRgb, sizing.annotation.width || 1);
      sizing.hit.div.querySelector(".annotation-selection")?.remove();
    }
    sizing.preview.show(sizing.rect);
    return;
  }
  if (stroke) {
    const origin = stroke.hit.div.getBoundingClientRect();
    const p = [e.clientX - origin.left, e.clientY - origin.top];
    stroke.points.push(p);
    extendStroke(p[0], p[1]);
  } else if (drag) {
    const dx = e.clientX - drag.startX, dy = e.clientY - drag.startY;
    drag.moved = drag.moved || Math.abs(dx) + Math.abs(dy) > 2;
    if (drag.box) drag.box.style.transform = `translate(${dx}px, ${dy}px)`;
    const section = drag.hit.div.querySelector(`[data-annotation-id="${drag.annotation.id}"]`);
    if (section) section.style.transform = `translate(${dx}px, ${dy}px)`;
  }
}, true);

// What a note or a comment says, when the pointer rests on it (pdf.js's own popups would run off the page).
const tip = document.getElementById("tip");
let tipTimer = 0;
/** 设置 ▸ 阅读 ▸ 指针停留时显示便签和评论的内容. */
let tooltips = true;
container.addEventListener("pointermove", (e) => {
  clearTimeout(tipTimer);
  tip.hidden = true;
  if (!tooltips || drag || stroke || drawing || sizing || tool !== "select" || e.buttons) return;
  const hit = pageAt(e);
  const annotation = hit && annotationAt(hit);
  const tipText = annotation ? [annotation.contents, ...childAnnotations(annotation.id).map((r) => r.contents)].filter((x) => (x ?? "").trim()).join("\n") : "";
  if (!tipText) return;
  tipTimer = setTimeout(() => {
    tip.textContent = tipText;
    tip.hidden = false;
    const x = Math.min(e.clientX + 12, innerWidth - tip.offsetWidth - 8), y = Math.min(e.clientY + 16, innerHeight - tip.offsetHeight - 8);
    tip.style.left = `${x}px`; tip.style.top = `${y}px`;
  }, 350);
});
container.addEventListener("pointerleave", () => { clearTimeout(tipTimer); tip.hidden = true; });

/** The stroke being drawn takes another point (page CSS pixels), placed as drawMarks places the finished stroke's. */
function extendStroke(cssX, cssY) {
  const [x, y] = stroke.hit.view.viewport.convertToPdfPoint(cssX, cssY);
  stroke.drawn.push(stroke.base.convertToViewportPoint(x, y).join(","));
  stroke.line.setAttribute("points", stroke.drawn.join(" "));
}

/** The parts of a stroke (x y x y … in page space) inside the page box [x0, y0, x1, y1], cut where it crosses the edge. */
function runsInside(flat, box) {
  const [x0, y0, x1, y1] = [Math.min(box[0], box[2]), Math.min(box[1], box[3]), Math.max(box[0], box[2]), Math.max(box[1], box[3])];
  const inside = (x, y) => x >= x0 && x <= x1 && y >= y0 && y <= y1;
  const edge = (ax, ay, bx, by) => {
    let t = 1; const dx = bx - ax, dy = by - ay;
    if (dx > 0) t = Math.min(t, (x1 - ax) / dx); else if (dx < 0) t = Math.min(t, (x0 - ax) / dx);
    if (dy > 0) t = Math.min(t, (y1 - ay) / dy); else if (dy < 0) t = Math.min(t, (y0 - ay) / dy);
    t = Math.max(0, t);
    return [ax + dx * t, ay + dy * t];
  };
  const runs = [];
  let current = inside(flat[0], flat[1]) ? [flat[0], flat[1]] : [];
  for (let i = 2; i + 1 < flat.length; i += 2) {
    const ax = flat[i - 2], ay = flat[i - 1], bx = flat[i], by = flat[i + 1];
    const inA = inside(ax, ay), inB = inside(bx, by);
    if (inA && inB) current.push(bx, by);
    else if (inA) { current.push(...edge(ax, ay, bx, by)); runs.push(current); current = []; }
    else if (inB) current = [...edge(bx, by, ax, ay), bx, by];
  }
  if (current.length) runs.push(current);
  return runs.filter((r) => r.length >= 4);
}

function finishPointer(e) {
  if (endPan()) return;
  if (erasing) { finishErasing(); return; }
  if (drawing) {
    const { hit, rect, preview } = drawing;
    drawing = null;
    preview.remove();
    if (!rect || rect[2] - rect[0] < LEAST_RECTANGLE || rect[3] - rect[1] < LEAST_RECTANGLE || e.type === "pointercancel") return;
    const temp = tempId();
    const entry = {
      id: temp, page: hit.number, subtype: "Square", quads: null, strokes: null, rect, colorKey: color, colorRgb: rgbOfKey(color), width: rectangleWidth,
      contents: "", quoted: "", author: annotationAuthor, modified: Date.now(), live: true,
    };
    commit([{ page: hit.number, before: null, after: entry }]);
    post({ type: "rectangle", page: hit.number, color, width: rectangleWidth, rect, temp });
    return;
  }
  if (sizing) {
    const { annotation, hit, rect, preview } = sizing;
    sizing = null;
    preview?.remove();
    if (rect && e.type !== "pointercancel") {
      const sized = changedCopy(annotation, { rect });
      commit([{ page: hit.number, before: annotation, after: sized }]);
      post({ type: "annotationResized", page: hit.number, id: annotation.id, rect });
      select(sized, hit.number);
    } else drawSelection(hit.number);
    return;
  }
  if (stroke) {
    const { canvas, hit, points } = stroke;
    stroke = null;
    const flat = points.flatMap(([x, y]) => hit.view.viewport.convertToPdfPoint(x, y));
    canvas.remove();
    // Only what is on the page (as on the Mac): a stroke run off its edge would leave ink nobody can see or erase.
    const strokes = points.length > 1 ? runsInside(flat, hit.view.pdfPage.view) : [];
    if (strokes.length) {
      const temp = tempId();
      commit([{ page: hit.number, before: null, after: {
        id: temp, page: hit.number, subtype: "Ink", quads: null, strokes, rect: boundsOf(strokes.flat()), colorKey: color, colorRgb: rgbOfKey(color), width: inkWidth,
        contents: "", quoted: "", author: annotationAuthor, modified: Date.now(), live: true,
      } }]);
      post({ type: "ink", page: hit.number, color, width: inkWidth, strokes, temp });
    }
  } else if (drag) {
    const { annotation, hit, moved, startX, startY, box } = drag;
    drag = null;
    if (box) box.style.transform = "";
    const section = hit.div.querySelector(`[data-annotation-id="${annotation.id}"]`);
    if (section) section.style.transform = "";
    if (moved && !isPending(annotation.id)) {
      const [x1, y1] = hit.view.viewport.convertToPdfPoint(0, 0);
      const [x2, y2] = hit.view.viewport.convertToPdfPoint(e.clientX - startX, e.clientY - startY);
      const dx = x2 - x1, dy = y2 - y1;
      commit([{ page: hit.number, before: annotation, after: shifted(annotation, dx, dy) }]);
      post({ type: "annotationMoved", page: hit.number, id: annotation.id, dx, dy });
      const current = findEntry(hit.number, annotation.id);
      if (current) select(current, hit.number);
    }
  }
}
container.addEventListener("pointerup", finishPointer, true);
container.addEventListener("pointercancel", finishPointer, true);

// The menus are the app's own.
document.addEventListener("contextmenu", (e) => {
  e.preventDefault();
  if (e.target.closest?.("input, textarea")) return;
  const hit = e.target.closest?.("#viewerContainer") ? pageAt(e) : null;
  const message = { type: "contextMenu", clientX: e.clientX, clientY: e.clientY, kind: "none" };
  // While erasing, the menu picks the eraser's size.
  if (hit && tool === "eraser") { post({ ...message, kind: "eraser" }); return; }
  if (hit) {
    const annotation = annotationAt(hit);
    const info = selectionInfo();
    lastSelection = info;
    if (annotation && !isPending(annotation.id)) {
      select(annotation, hit.number);
      Object.assign(message, { kind: "annotation", ...annotationMessage(annotation, hit) });
    } else if (info?.text) {
      Object.assign(message, { kind: "selection", text: info.text, pages: info.pages, ...selectionGeometry() });
    } else {
      Object.assign(message, { kind: "page", page: hit.number });
    }
  }
  post(message);
});

// MARK: Zoom gestures

let pendingZoom = 1;
/** What the other pane's zooming asked of this one and pdf.js's rounding has not shown yet (syncZoom). */
let followedZoom = 1;
let zoomOrigin = null;
let zoomFrame = 0;
let zoomSaved = 0;

function zoomBy(factor, x, y) {
  if (!pdf) return;
  pendingZoom *= factor;
  zoomOrigin = [x, y];
  if (zoomFrame) return;
  zoomFrame = requestAnimationFrame(() => {
    zoomFrame = 0;
    const before = viewer.currentScale;
    // pdf.js rounds its scale to 1%: the tiny steps of a slow pinch would each be lost, so they add up here until they count.
    if (Math.round(before * pendingZoom * 100) === Math.round(before * 100)) return;
    autoFit = null;
    followedZoom = 1;
    suppressScroll++;
    viewer.updateScale({ scaleFactor: pendingZoom, origin: zoomOrigin, drawingDelay: 150 });
    const reached = viewer.currentScale;
    pendingZoom = reached <= 0.1 || reached >= 25 ? 1 : before * pendingZoom / reached;
    // The other pane zooms by as much, not to the same scale: a side-by-side translation's pages are twice as wide, so
    // at the same width (and fit to it) its scale is half this one's.
    const view = viewer.getPageView(viewer.currentPageNumber - 1);
    const fraction = view?.div ? (container.scrollTop - view.div.offsetTop) / Math.max(1, view.div.clientHeight) : null;
    const xFraction = view?.div ? (container.scrollLeft - view.div.offsetLeft) / Math.max(1, view.div.clientWidth) : null;
    if (before > 0 && reached !== before) post({ type: "zoomed", factor: reached / before, page: viewer.currentPageNumber, fraction, xFraction });
    setTimeout(() => suppressScroll--, 80);
    clearTimeout(zoomSaved);
    zoomSaved = setTimeout(() => post({ type: "position", ...currentPosition() }), 200);
  });
}

// A touchpad pinch arrives as Ctrl + a fine-grained wheel, where a scale of s is a delta of 100·ln(s); a mouse wheel moves in big notches.
container.addEventListener("wheel", (e) => {
  if (!e.ctrlKey) return;
  e.preventDefault();
  const delta = e.deltaY * (e.deltaMode === WheelEvent.DOM_DELTA_LINE ? 40 : 1);
  zoomBy(Math.exp(-delta / (Math.abs(delta) >= 50 ? 800 : 100)), e.clientX, e.clientY);
}, { passive: false });
// Outside the pages (the sidebar) a pinch must not scale the whole interface.
document.addEventListener("wheel", (e) => { if (e.ctrlKey) e.preventDefault(); }, { passive: false });

// Two fingers on a touch screen.
let touchGap = 0;
const fingers = (e) => {
  const [a, b] = e.touches;
  return { gap: Math.hypot(a.clientX - b.clientX, a.clientY - b.clientY), x: (a.clientX + b.clientX) / 2, y: (a.clientY + b.clientY) / 2 };
};
container.addEventListener("touchstart", (e) => {
  if (e.touches.length !== 2) return;
  e.preventDefault();
  touchGap = fingers(e).gap;
}, { passive: false });
container.addEventListener("touchmove", (e) => {
  if (e.touches.length !== 2 || !touchGap) return;
  e.preventDefault();
  const { gap, x, y } = fingers(e);
  if (gap > 0) zoomBy(gap / touchGap, x, y);
  touchGap = gap;
}, { passive: false });
container.addEventListener("touchend", (e) => { if (e.touches.length < 2) touchGap = 0; });

// MARK: Keyboard (keys pressed inside the web view would never reach the app's accelerators)

document.addEventListener("keydown", (e) => {
  const typing = e.target.closest?.("input, textarea");
  // Esc in 编辑 PDF 文字 with no paragraph open leaves it.
  if (e.key === "Escape" && editMode && !para && !overlayOpen) {
    e.preventDefault();
    post({ type: "leaveEditing" });
    return;
  }
  if (e.key === "Escape" && overlayOpen && !e.isComposing) {
    e.preventDefault();
    post({ type: "escape" });
    return;
  }
  if (e.key === "Escape") {
    if (selected) select(null);
    else if (tool !== "select") post({ type: "toolReset" });
    else if (lastQuery && !typing) { /* the search stays until it is cleared in its box */ }
    e.preventDefault();
    return;
  }
  // H, U and K mark the selected text without leaving the select tool (as on the Mac).
  if (!typing && tool === "select" && !editMode && !e.repeat && !e.ctrlKey && !e.altKey && !e.metaKey && !e.shiftKey && !e.isComposing) {
    const subtype = { KeyH: "Highlight", KeyU: "Underline", KeyK: "StrikeOut" }[e.code];
    const found = subtype && selectionInfo();
    if (found?.text?.trim()) {
      e.preventDefault();
      addMarkup(subtype, found);
      clearSelection();
      post({ type: "selection", text: "" });
      return;
    }
  }
  // [ and ] make the eraser smaller and larger, as in drawing apps.
  if (!typing && tool === "eraser" && (e.key === "[" || e.key === "]") && !e.ctrlKey && !e.altKey) {
    post({ type: "eraserStep", step: e.key === "[" ? -1 : 1 });
    e.preventDefault();
    return;
  }
  if (!typing && (e.key === "Delete" || e.key === "Backspace") && selected) {
    const entry = findEntry(selected.page, selected.id);
    if (entry && !isPending(entry.id)) {
      const page = selected.page;
      select(null);
      removeEntries([entry.id]);
      post({ type: "annotationDelete", page, id: entry.id });
    }
    e.preventDefault();
    return;
  }
  if (!typing && !e.ctrlKey && !e.altKey && !e.metaKey) {
    const step = { ArrowDown: 60, ArrowUp: -60, " ": container.clientHeight * 0.9, PageDown: container.clientHeight * 0.9, PageUp: -container.clientHeight * 0.9 }[e.key];
    if (step && !e.shiftKey) { container.scrollTop += step; e.preventDefault(); return; }
    if (e.key === "Home") { viewer.currentPageNumber = 1; e.preventDefault(); return; }
    if (e.key === "End" && pdf) { viewer.currentPageNumber = pdf.numPages; e.preventDefault(); return; }
    if (e.key === "ArrowLeft" && viewer.currentScaleValue?.startsWith?.("page")) { viewer.previousPage(); e.preventDefault(); return; }
    if (e.key === "ArrowRight" && viewer.currentScaleValue?.startsWith?.("page")) { viewer.nextPage(); e.preventDefault(); return; }
  }
  if (e.key === "F3" || e.key === "F11" || e.ctrlKey || e.altKey) {
    if (["Control", "Alt", "Shift", "Meta"].includes(e.key)) return;
    // Windows' own: closing the window, its system menu.
    if (e.altKey && !e.ctrlKey && (e.key === "F4" || e.key === " ")) return;
    // Clipboard and text editing keep working where the browser handles them.
    if (e.ctrlKey && !e.altKey && !e.shiftKey && ["c", "x", "v", "a"].includes(e.key.toLowerCase())) {
      if (e.key.toLowerCase() === "a" && !typing) { e.preventDefault(); selectAllOnPage(); }
      return;
    }
    e.preventDefault();
    post({ type: "key", key: e.key, code: e.code, ctrl: e.ctrlKey, alt: e.altKey, shift: e.shiftKey });
  }
});

function selectAllOnPage() {
  const layer = viewer.getPageView(viewer.currentPageNumber - 1)?.div?.querySelector(".textLayer");
  if (!layer) return;
  const range = document.createRange();
  range.selectNodeContents(layer);
  const selection = document.getSelection();
  selection.removeAllRanges();
  selection.addRange(range);
}

// MARK: Sidebar

async function buildThumbnails() {
  const pane = document.getElementById("thumbnails");
  pane.textContent = "";
  const doc = pdf;
  const first = await doc.getPage(1);
  if (doc !== pdf) return;
  const firstViewport = first.getViewport({ scale: 1 });
  // As wide as the sidebar allows: 150 in the reader's usual 220, more in a wider one (快速预览).
  const sidebarWidth = parseFloat(getComputedStyle(document.documentElement).getPropertyValue("--sidebar-width")) || 220;
  const width = Math.round(Math.max(120, Math.min(200, sidebarWidth - 70))), placeholderHeight = Math.round(width * firstViewport.height / firstViewport.width);
  const observer = new IntersectionObserver(async (entries) => {
    for (const entry of entries) {
      if (!entry.isIntersecting || entry.target.dataset.done) continue;
      entry.target.dataset.done = "1";
      const page = await pageOf(doc, +entry.target.dataset.page).catch(() => null);
      if (doc !== pdf) { observer.disconnect(); return; }
      if (!page) continue;
      observer.unobserve(entry.target);
      const scale = width / page.getViewport({ scale: 1 }).width;
      const viewport = page.getViewport({ scale });
      const canvas = entry.target;
      canvas.width = viewport.width * devicePixelRatio; canvas.height = viewport.height * devicePixelRatio;
      canvas.style.width = `${viewport.width}px`; canvas.style.height = `${viewport.height}px`;
      const drawn = page.getViewport({ scale: scale * devicePixelRatio });
      try {
        await page.render({ canvas, canvasContext: canvas.getContext("2d"), viewport: drawn, annotationMode: pdfjsLib.AnnotationMode.ENABLE_STORAGE }).promise;
        if (doc === pdf) paintMarks(canvas.getContext("2d"), drawn, page.pageNumber);
      } catch { /* replaced meanwhile */ }
    }
  }, { root: pane, rootMargin: "400px" });
  for (let i = 1; i <= doc.numPages; i++) {
    const canvas = document.createElement("canvas");
    canvas.className = "thumb" + (i === viewer.currentPageNumber ? " current" : "");
    canvas.dataset.page = i;
    canvas.style.width = `${width}px`; canvas.style.height = `${placeholderHeight}px`;
    canvas.onclick = () => { remember(); viewer.currentPageNumber = i; };
    const number = document.createElement("div");
    number.className = "thumb-label";
    number.textContent = i;
    pane.append(canvas, number);
    observer.observe(canvas);
  }
}

async function buildOutline() {
  const pane = document.getElementById("outline");
  pane.textContent = "";
  const doc = pdf;
  const outline = await doc.getOutline();
  if (doc !== pdf) return;
  const wasEmpty = outlineEmpty;
  outlineEmpty = !outline?.length;
  if (preferredPane === "outline" && outlineEmpty !== wasEmpty && !document.getElementById("hits").classList.contains("active")) showPreferredPane();
  if (!outline?.length) { placeholder(pane, label("noOutline"), label("noOutlineDetail")); return; }
  const render = async (items, parent) => {
    for (const item of items) {
      if (doc !== pdf) return;
      const row = document.createElement("div");
      row.className = "outline-item";
      const chevron = document.createElement("span");
      chevron.className = "chevron";
      const title = document.createElement("span");
      title.className = "title";
      title.textContent = item.title;
      const page = document.createElement("span");
      page.className = "page";
      row.append(chevron, title, page);
      row.onclick = () => {
        if (item.dest) { remember(); linkService.goToDestination(item.dest); }
        else if (item.url) post({ type: "link", url: item.url });
      };
      parent.appendChild(row);
      try {
        const dest = typeof item.dest === "string" ? await doc.getDestination(item.dest) : item.dest;
        if (dest) page.textContent = (typeof dest[0] === "object" ? await doc.getPageIndex(dest[0]) : dest[0]) + 1;
      } catch { /* no page number */ }
      if (doc !== pdf) return;
      if (item.items?.length) {
        const children = document.createElement("div");
        children.className = "outline-children";
        parent.appendChild(children);
        chevron.textContent = "›";
        row.classList.add("open");
        chevron.onclick = (e) => {
          e.stopPropagation();
          children.hidden = !children.hidden;
          row.classList.toggle("open", !children.hidden);
        };
        await render(item.items, children);
      }
    }
  };
  await render(outline, pane);
}

function placeholder(pane, title, detail) {
  pane.textContent = "";
  const box = document.createElement("div");
  box.className = "placeholder";
  const heading = document.createElement("div");
  heading.textContent = title ?? "";
  box.appendChild(heading);
  if (detail) {
    const small = document.createElement("small");
    small.textContent = detail;
    box.appendChild(small);
  }
  pane.appendChild(box);
}

const rgb = (c) => (c ? `rgb(${c[0]},${c[1]},${c[2]})` : "#ffd60a");

/** The nearest of the six colours, for the menu's current mark. */
function nearestColorKey(c) {
  if (!c) return null;
  let best = null, bestDistance = 1e9;
  for (const [key, value] of Object.entries(colors)) {
    const [r, g, b] = value.match(/\d+/g).map(Number);
    const d = (r - c[0]) ** 2 + (g - c[1]) ** 2 + (b - c[2]) ** 2;
    if (d < bestDistance) { best = key; bestDistance = d; }
  }
  return bestDistance < 2500 ? best : hexOfRgb(c);
}

function quotedText(content, annotation) {
  const quads = annotation.quadPoints;
  if (!quads || !content) return "";
  // One rectangle per line of the markup; pdf.js gives them as flat x,y lists.
  const rects = [];
  const flat = Array.from(quads);
  for (let i = 0; i + 7 < flat.length; i += 8) {
    const xs = [flat[i], flat[i + 2], flat[i + 4], flat[i + 6]], ys = [flat[i + 1], flat[i + 3], flat[i + 5], flat[i + 7]];
    rects.push([Math.min(...xs), Math.min(...ys), Math.max(...xs), Math.max(...ys)]);
  }
  let text = "";
  for (const [l, b, r, t] of rects) {
    for (const piece of content.items) {
      if (!piece.str) continue;
      const x = piece.transform[4], y = piece.transform[5];
      const midY = y + (piece.height || 0) / 2;
      if (midY < b || midY > t || x + (piece.width || 0) < l || x > r) continue;
      // Whole runs are kept simple: characters are cut in proportion to the overlap.
      const start = piece.width ? Math.max(0, Math.round((l - x) / piece.width * piece.str.length)) : 0;
      const end = piece.width ? Math.min(piece.str.length, Math.round((r - x) / piece.width * piece.str.length)) : piece.str.length;
      text += piece.str.slice(start, end);
    }
    text += "\n";
  }
  // As the Mac's AnnotationEditor.clean: a word broken at the end of a line is joined again.
  return text.replace(/-\n/g, "").replace(/\s+/g, " ").trim();
}

/** Reads the file's annotations, a few pages at a time so the page stays responsive. */
async function refreshAnnotations() {
  const doc = pdf;
  if (!doc) return;
  for (let i = 1; i <= doc.numPages; i++) {
    if (i % 6 === 0) await new Promise((r) => setTimeout(r));
    if (doc !== pdf) return;
    const page = await pageOf(doc, i);
    if (doc !== pdf) return;
    const annotations = (await page.getAnnotations()).filter((a) => editableTypes.has(a.subtype));
    if (doc !== pdf) return;
    const content = annotations.some((a) => a.quadPoints) ? await page.getTextContent() : null;
    if (doc !== pdf) return;
    const list = annotations.map((a) => {
      const entry = {
        id: a.id, page: i, subtype: a.subtype, rect: Array.from(a.rect), quads: a.quadPoints ? Array.from(a.quadPoints) : null,
        strokes: a.inkLists ? a.inkLists.map((l) => Array.from(l)) : null, width: a.borderStyle?.width || 1,
        colorRgb: a.color ? Array.from(a.color) : rgbOfKey("yellow"), colorKey: nearestColorKey(a.color),
        contents: a.contentsObj?.str ?? a.contents ?? "", quoted: quotedText(content, a), author: a.titleObj?.str ?? "", modified: pdfDate(a.modificationDate ?? a.creationDate),
        live: false, parentId: a.inReplyTo ? String(a.inReplyTo) : null,
      };
      if (a.subtype === "FreeText") {
        // A text box's colour is its text's; a fill (boxes made before 1.4) stays as it was.
        const da = a.defaultAppearanceData;
        entry.textRgb = da?.fontColor ? Array.from(da.fontColor) : [0, 0, 0];
        entry.fontSize = da?.fontSize || 12;
        entry.fillRgb = a.color ? Array.from(a.color) : null;
        entry.colorRgb = entry.textRgb;
        entry.colorKey = nearestColorKey(entry.textRgb);
        if (!entry.contents && a.textContent) entry.contents = a.textContent.join("\n");
      }
      originals.set(entry.id, entry);
      return entry;
    });
    // Anything added meanwhile stays.
    pageAnnotations.set(i, [...list, ...(pageAnnotations.get(i) ?? []).filter((x) => x.live)]);
    if (list.some((x) => ownDrawn.has(x.subtype))) { syncCanvas(i); drawMarks(i); }
  }
  renderAnnotationList();
  if (selected) drawSelection(selected.page);
  for (let i = 1; i <= doc.numPages; i++) hideSections(viewer.getPageView(i - 1));
}

/** The colour of an annotation as uppercase "#RRGGBB", whether it came from a preset name or a PDF colour. */
function entryHex(a) {
  if (a.colorRgb) return hexOfRgb(a.colorRgb);
  if (typeof a.colorKey === "string" && /^#[0-9a-f]{6}$/i.test(a.colorKey)) return a.colorKey.toUpperCase();
  return colors[a.colorKey] ? hexOfRgb(rgbOfKey(a.colorKey)) : "#FFD933";
}

function colorRuleOf(hex) {
  const rule = colorRules.find((c) => String(c.hex).toUpperCase() === hex);
  return rule ?? { hex, name: hex, meaning: "", enabled: true };
}

/** A card's date and time, as "2026-11-09 20:51". */
function annotationWhen(value) {
  if (value == null || value === "") return "";
  const date = value instanceof Date ? value : new Date(value);
  if (isNaN(date.getTime())) return "";
  const pad = (n) => String(n).padStart(2, "0");
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

const TRANSLATE_ICON = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m5 8 6 6M4 14l6-6 2-3M2 5h12M7 2h1M22 22l-5-10-5 10M14 18h6"/></svg>';

function cardNode(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text != null) node.textContent = text;
  return node;
}

function replyTag(translation) {
  if (translation) {
    const tag = cardNode("span", "annotation-tag translation");
    tag.innerHTML = TRANSLATE_ICON;
    tag.appendChild(cardNode("span", null, label("translation", "自动翻译")));
    return tag;
  }
  return cardNode("span", "annotation-tag", label("reply", "批注"));
}

function renderAnnotationList() {
  const pane = document.getElementById("annotations");
  const filters = document.getElementById("annotationFilters");
  const cards = document.getElementById("annotationCards");
  const chips = document.getElementById("annotationColorFilters");
  const countLabel = document.getElementById("annotationCount");
  const clear = document.getElementById("annotationClear");
  const input = document.getElementById("annotationQuery");
  if (!pane || !filters || !cards || !chips || !countLabel || !clear || !input) return;
  const query = annotationQuery.trim().toLowerCase();
  const top = cards.scrollTop;
  const fragment = document.createDocumentFragment();

  const matches = (a, page) => {
    const hex = entryHex(a);
    if (annotationColorFilter.size && !annotationColorFilter.has(hex)) return false;
    if (!query) return true;
    const rule = colorRuleOf(hex);
    return [a.quoted, a.contents, a.author, String(page), rule.name, rule.meaning]
      .filter(Boolean).join("\n").toLowerCase().includes(query);
  };

  let total = 0, shown = 0;
  const present = new Set();
  const ordered = [...pageAnnotations.keys()].sort((a, b) => a - b);
  // A reply under a parent annotation is part of it, not an annotation of its own; only replies whose parent is gone stand alone.
  const parents = new Set();
  for (const page of ordered) for (const a of pageAnnotations.get(page) ?? []) if (!a.parentId) parents.add(a.id);
  const counted = (a) => !a.parentId || !parents.has(a.parentId);
  for (const page of ordered) {
    for (const a of pageAnnotations.get(page) ?? []) {
      if (counted(a)) total++;
      present.add(entryHex(a));
    }
  }
  const focusAnnotation = (a, page, openEditor) => {
    remember();
    viewer.scrollPageIntoView({ pageNumber: page, destArray: [null, { name: "XYZ" }, a.rect[0], a.rect[3] + 40, null] });
    select(a, page);
    if (!openEditor) return;
    const view = viewer.getPageView(page - 1);
    if (view?.div && view.viewport) post({ type: "annotationEdit", ...annotationMessage(a, { number: page, div: view.div, view }) });
  };

  for (const page of ordered) {
    const list = (pageAnnotations.get(page) ?? []).filter((a) => !a.parentId);
    for (const a of list) {
      const replies = (pageAnnotations.get(page) ?? []).filter((r) => r.parentId === a.id);
      const parentHit = matches(a, page);
      const matchingReplies = replies.filter((r) => matches(r, page));
      const visibleReplies = parentHit ? replies : matchingReplies;
      if (!parentHit && !visibleReplies.length) continue;
      shown += 1;

      const hex = entryHex(a);
      const card = cardNode("article", "annotation-card");
      card.style.setProperty("--c", hex);
      const head = cardNode("header", "annotation-head");
      head.appendChild(cardNode("span", "annotation-page", label("pageShort", "%d").replace("%d", page)));
      head.appendChild(cardNode("span", "annotation-kind", label(a.subtype, a.subtype)));
      card.appendChild(head);
      if (a.quoted) card.appendChild(cardNode("blockquote", "annotation-quote", a.quoted));
      if (a.contents) card.appendChild(cardNode("div", "annotation-body", a.contents));
      const when = [a.author, annotationWhen(a.modified)].filter(Boolean).join(" · ");
      if (when) card.appendChild(cardNode("div", "annotation-meta", when));
      if (visibleReplies.length) {
        const thread = cardNode("div", "annotation-replies");
        for (const r of visibleReplies) {
          const translation = isTranslation(r);
          const reply = cardNode("div", `annotation-reply${translation ? " annotation-translation" : ""}`);
          reply.style.setProperty("--c", entryHex(r) || hex);
          const replyHead = cardNode("div", "annotation-reply-head");
          replyHead.appendChild(replyTag(translation));
          const meta = cardNode("span", "annotation-reply-meta", translation ? annotationWhen(r.modified) : [r.author, annotationWhen(r.modified)].filter(Boolean).join(" · "));
          if (!translation && r.author) meta.title = r.author;
          replyHead.appendChild(meta);
          reply.appendChild(replyHead);
          reply.appendChild(cardNode("div", "annotation-reply-body", r.contents || label("reply", "批注")));
          reply.onclick = (e) => {
            e.stopPropagation();
            focusAnnotation(a, page, true);
          };
          thread.appendChild(reply);
        }
        card.appendChild(thread);
      }
      card.onclick = () => focusAnnotation(a, page, false);
      fragment.appendChild(card);
    }
  }

  // A reply whose parent is gone still has a place of its own in the list, rather than disappearing.
  for (const page of ordered) {
    for (const a of pageAnnotations.get(page) ?? []) {
      if (!a.parentId) continue;
      const hasParent = ordered.some((p) => (pageAnnotations.get(p) ?? []).some((x) => x.id === a.parentId));
      if (hasParent || !matches(a, page)) continue;
      shown++;
      const translation = isTranslation(a);
      const card = cardNode("article", "annotation-card");
      card.style.setProperty("--c", entryHex(a));
      const head = cardNode("header", "annotation-head");
      head.appendChild(cardNode("span", "annotation-page", label("pageShort", "%d").replace("%d", page)));
      head.appendChild(cardNode("span", "annotation-kind", translation ? label("translation", "自动翻译") : label("reply", "批注")));
      card.appendChild(head);
      if (a.contents) card.appendChild(cardNode("div", "annotation-body", a.contents));
      const when = translation ? annotationWhen(a.modified) : [a.author, annotationWhen(a.modified)].filter(Boolean).join(" · ");
      if (when) card.appendChild(cardNode("div", "annotation-meta", when));
      card.onclick = () => focusAnnotation(a, page, false);
      fragment.appendChild(card);
    }
  }

  cards.textContent = "";
  if (total) cards.appendChild(fragment);
  else placeholder(cards, label("noAnnotations"), label("noAnnotationsDetail"));
  cards.scrollTop = top;

  filters.hidden = total === 0;
  const active = !!query || annotationColorFilter.size > 0;
  clear.hidden = !active;
  clear.textContent = label("clearFilters", "清除筛选");
  input.value = annotationQuery;
  input.placeholder = label("searchAnnotationsHint", "按文字、颜色含义搜索批注");
  countLabel.textContent = active
    ? label("filteredCount", "显示 %1 / %2 条批注").replace("%1", shown).replace("%2", total)
    : label("count", "%d 条批注").replace("%d", total);
  if (total && !shown) {
    placeholder(cards, label("noMatchedAnnotations", "没有匹配的批注"), "");
  }

  const options = colorRules.filter((c) => present.has(String(c.hex).toUpperCase()) || (c.meaning ?? "").trim());
  for (const hex of present) {
    if (!options.some((c) => String(c.hex).toUpperCase() === hex)) {
      options.push({ hex, name: colorRuleOf(hex).name ?? hex, meaning: "", enabled: true });
    }
  }
  chips.textContent = "";
  for (const c of options) {
    const hex = String(c.hex).toUpperCase();
    const chip = document.createElement("button");
    chip.type = "button";
    chip.className = `annotation-chip${annotationColorFilter.has(hex) ? " on" : ""}`;
    chip.setAttribute("aria-pressed", annotationColorFilter.has(hex) ? "true" : "false");
    chip.title = `${c.name ?? hex}${c.meaning ? ` · ${c.meaning}` : ""} ${hex}`;
    const dot = document.createElement("i");
    dot.style.background = hex;
    const word = document.createElement("span");
    word.textContent = (c.meaning ?? "").trim() || c.name || hex;
    chip.append(dot, word);
    chip.onclick = () => {
      if (annotationColorFilter.has(hex)) annotationColorFilter.delete(hex); else annotationColorFilter.add(hex);
      renderAnnotationList();
    };
    chips.appendChild(chip);
  }

  // For Annotations ▸ Export Highlights… in the window around the reader.
  const highlights = [];
  for (const i of ordered) {
    for (const a of pageAnnotations.get(i)) if (a.subtype === "Highlight" && !a.parentId && a.quoted) highlights.push({ page: i, text: a.quoted });
  }
  post({ type: "highlights", items: highlights });
}

document.getElementById("annotationQuery")?.addEventListener("input", (e) => {
  annotationQuery = e.target.value;
  renderAnnotationList();
});
document.getElementById("annotationClear")?.addEventListener("click", () => {
  annotationQuery = "";
  annotationColorFilter.clear();
  const input = document.getElementById("annotationQuery");
  if (input) input.value = "";
  renderAnnotationList();
});

function scrollTops() {
  return ["thumbnails", "outline", "annotations", "hits"].map((id) => [id, document.getElementById(id).scrollTop]);
}
function restoreScrollTops(values) {
  for (const [id, top] of values) document.getElementById(id).scrollTop = top;
}

// The sidebar's page: the one last chosen in any paper (search results are not remembered: they belong to a search).
// A paper without an outline shows its thumbnails instead, without changing what is remembered.
let preferredPane = "thumbnails";
let outlineEmpty = false;

function showSidebarTab(pane, chosen = false) {
  document.querySelectorAll("#sidebarTabs button, .pane").forEach((el) => el.classList.remove("active"));
  document.querySelector(`#sidebarTabs button[data-pane="${pane}"]`)?.classList.add("active");
  document.getElementById(pane)?.classList.add("active");
  if (chosen && pane !== "hits" && pane !== preferredPane) {
    preferredPane = pane;
    post({ type: "sidebarTab", pane });
  }
}

function showPreferredPane() {
  showSidebarTab(preferredPane === "outline" && outlineEmpty ? "thumbnails" : preferredPane);
}

document.querySelectorAll("#sidebarTabs button").forEach((button) => {
  button.onclick = () => showSidebarTab(button.dataset.pane, true);
});

// The sidebar's width follows its divider.
const divider = document.getElementById("sidebarDivider");
divider.addEventListener("pointerdown", (e) => {
  divider.setPointerCapture(e.pointerId);
  const move = (m) => {
    const width = Math.max(150, Math.min(420, m.clientX));
    document.documentElement.style.setProperty("--sidebar-width", `${width}px`);
    post({ type: "sidebarWidth", width });
  };
  const up = () => { divider.removeEventListener("pointermove", move); divider.removeEventListener("pointerup", up); };
  divider.addEventListener("pointermove", move);
  divider.addEventListener("pointerup", up);
});

// MARK: Search

let lastQuery = "";
let hitIndex = -1;
let hits = [];

function find(query, previous = false, restore = false) {
  const changed = query !== lastQuery || restore;
  lastQuery = query;
  if (!query) {
    hits = [];
    eventBus.dispatch("findbarclose", { source: null });
    renderHits();
    post({ type: "findCount", current: 0, total: 0, query: "" });
    return;
  }
  eventBus.dispatch("find", {
    source: null, type: changed ? "" : "again", query, phraseSearch: true,
    caseSensitive: false, entireWord: false, highlightAll: true, findPrevious: previous, matchDiacritics: false,
  });
}

function collectHits() {
  hits = [];
  const matches = findController.pageMatches ?? [];
  // pdf.js's offsets count the page's original text while its stored text is normalized, so the snippets are found
  // afresh in the normalized text, in the same order.
  const pattern = new RegExp(lastQuery.trim().split(/\s+/).map((w) => w.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")).join("\\s*"), "giu");
  matches.forEach((offsets, pageIndex) => {
    if (!offsets?.length) return;
    const content = findController._pageContents?.[pageIndex] ?? "";
    const found = [...content.matchAll(pattern)];
    offsets.forEach((_, matchIndex) => {
      const m = found[matchIndex];
      const offset = m?.index ?? 0;
      const length = m?.[0].length ?? 0;
      const start = Math.max(0, offset - 28);
      hits.push({
        pageIndex, matchIndex,
        before: m ? (start > 0 ? "…" : "") + content.slice(start, offset) : lastQuery,
        match: content.slice(offset, offset + length),
        after: content.slice(offset + length, offset + length + 48),
      });
    });
  });
}

function renderHits() {
  const pane = document.getElementById("hits");
  pane.textContent = "";
  if (!hits.length) {
    if (lastQuery) placeholder(pane, label("noMatches"));
    else placeholder(pane, label("searchHint"));
    return;
  }
  const fragment = document.createDocumentFragment();
  hits.slice(0, 2000).forEach((hit) => {
    const row = document.createElement("div");
    row.className = "hit";
    const text = document.createElement("div");
    text.append(hit.before);
    const mark = document.createElement("mark");
    mark.textContent = hit.match;
    text.append(mark, hit.after);
    const page = document.createElement("span");
    page.className = "page";
    page.textContent = hit.pageIndex + 1;
    row.append(text, page);
    row.onclick = () => showHit(hit);
    hit.row = row;
    fragment.appendChild(row);
  });
  pane.appendChild(fragment);
  markCurrentHit();
}

function markCurrentHit() {
  const current = findController.selected;
  document.querySelectorAll(".hit.current").forEach((r) => r.classList.remove("current"));
  const hit = hits.find((h) => h.pageIndex === current?.pageIdx && h.matchIndex === current?.matchIdx);
  if (hit?.row) { hit.row.classList.add("current"); hit.row.scrollIntoView({ block: "nearest" }); }
}

function showHit(hit) {
  remember();
  findController._selected.pageIdx = hit.pageIndex;
  findController._selected.matchIdx = hit.matchIndex;
  findController._offset.pageIdx = hit.pageIndex;
  findController._offset.matchIdx = hit.matchIndex;
  findController._offset.wrapped = false;
  findController._scrollMatches = true;
  viewer.currentPageNumber = hit.pageIndex + 1;
  eventBus.dispatch("updatetextlayermatches", { source: findController, pageIndex: -1 });
  markCurrentHit();
  post({ type: "findCount", current: hits.indexOf(hit) + 1, total: hits.length, query: lastQuery });
}

let hitsTimer = 0;
eventBus.on("updatefindmatchescount", ({ matchesCount }) => {
  post({ type: "findCount", current: matchesCount.current, total: matchesCount.total, query: lastQuery });
  clearTimeout(hitsTimer);
  hitsTimer = setTimeout(() => { collectHits(); renderHits(); }, 120);
});
eventBus.on("updatefindcontrolstate", ({ state, matchesCount }) => {
  post({ type: "findCount", current: matchesCount.current, total: matchesCount.total, query: lastQuery, state });
  markCurrentHit();
  clearTimeout(hitsTimer);
  hitsTimer = setTimeout(() => { collectHits(); renderHits(); }, 120);
});

// MARK: History (links, outline, thumbnails, annotations: 后退 / 前进)

const back = [], forward = [];
function remember() {
  if (!pdf) return;
  back.push(currentPosition());
  if (back.length > 100) back.shift();
  forward.length = 0;
}
function goTo(position) {
  viewer.scrollPageIntoView({ pageNumber: position.page, destArray: position.top != null ? [null, { name: "XYZ" }, position.left ?? 0, position.top, null] : undefined });
}
container.addEventListener("click", (e) => { if (e.target.closest?.(".linkAnnotation a")) remember(); }, true);

// MARK: Printing: every page as an image, handed to the browser's print dialog

async function print() {
  if (!pdf) return;
  const box = document.getElementById("printContainer");
  box.textContent = "";
  document.body.classList.add("preparing-print");
  try {
    for (let i = 1; i <= pdf.numPages; i++) {
      const page = await pageOf(pdf, i);
      const viewport = page.getViewport({ scale: 150 / 72 });
      const canvas = document.createElement("canvas");
      canvas.width = viewport.width; canvas.height = viewport.height;
      await page.render({ canvas, canvasContext: canvas.getContext("2d"), viewport, intent: "print", annotationMode: pdfjsLib.AnnotationMode.ENABLE_STORAGE }).promise;
      paintMarks(canvas.getContext("2d"), viewport, i);
      const image = new Image();
      image.src = canvas.toDataURL("image/jpeg", 0.92);
      await image.decode();
      box.appendChild(image);
    }
    window.print();
  } finally {
    document.body.classList.remove("preparing-print");
    box.textContent = "";
  }
}

// MARK: 编辑 PDF 文字 (EDIT-01)
//
// The page's own text, edited where it stands (as on the Mac: PDFTextEditMode.swift). While on, the paragraph under the
// pointer is outlined faintly; a click puts the caret there and typing changes the text in place: the app (Folio.Core's
// PdfParagraph) sets again only the lines the change reaches, with the page's own glyphs, fonts and spacing, and answers
// with them as a one-page PDF that is drawn here over the page. Nothing to open or confirm: a click elsewhere, Esc or
// Enter keeps the change — the app writes it into the file as an update of that page alone, and only that page is drawn
// again. Ctrl+Z undoes the typing while the paragraph is open, and the whole edit afterwards. The input method's text
// is set inline, underlined.

let editMode = false;
const textBlocks = new Map(); // page → blocks
const asked = new Set();
/** The paragraph being edited: { page, block, id, state, sel: [start, end], anchor, marked, goalX, queue, … }. */
let para = null;
/** Paragraphs written and still drawn over their page until it is drawn again, by page. */
const settling = new Map();
/** Pages drawn again from the file after an edit (the rest of the document stays as it was loaded). */
const swappedPages = new Map();
const swappedDocs = [];
const requests = new Map();
let requestId = 0;

function pageOf(doc, number) {
  return doc === pdf && swappedPages.has(number) ? Promise.resolve(swappedPages.get(number)) : doc.getPage(number);
}

/** Asks the app (through the reader tab) and waits for its answer. */
function request(op, args) {
  const req = ++requestId;
  return new Promise((resolve, reject) => {
    requests.set(req, { resolve, reject });
    post({ type: "paragraph", op, args, req });
  });
}

function answered(m) {
  const pending = requests.get(m.req);
  requests.delete(m.req);
  if (!pending) return;
  if (m.error) pending.reject(new Error(m.error)); else pending.resolve(m.result);
}

function setEditMode(on) {
  editMode = on;
  document.body.classList.toggle("edit-mode", on);
  if (!on) {
    finishParagraph();
    document.querySelectorAll(".folio-edit-layer").forEach((l) => l.remove());
    return;
  }
  select(null);
  clearSelection();
  textBlocks.clear(); asked.clear();
  askForVisibleBlocks();
}

function askForVisibleBlocks() {
  if (!editMode || !pdf) return;
  const first = Math.max(1, viewer.currentPageNumber - 1), last = Math.min(pdf.numPages, viewer.currentPageNumber + 2);
  for (let page = first; page <= last; page++) {
    if (textBlocks.has(page)) drawEditLayer(page);
    else if (!asked.has(page)) { asked.add(page); post({ type: "needBlocks", page }); }
  }
}

/** Page space → the page view (CSS pixels from its top left). */
function toView(view, x, y) { return view.viewport.convertToViewportPoint(x, y); }

function rectInView(view, r) {
  const [x1, y1] = toView(view, r[0], r[1]);
  const [x2, y2] = toView(view, r[2], r[3]);
  return { left: Math.min(x1, x2), top: Math.min(y1, y2), width: Math.abs(x2 - x1), height: Math.abs(y2 - y1) };
}

/** How many presses in a row (a double press selects a word, a triple one the paragraph): pointer events do not always
 * say. */
let lastPress = { t: 0, x: 0, y: 0, n: 0 };
function pressCount(e) {
  const now = performance.now();
  const near = Math.abs(e.clientX - lastPress.x) < 5 && Math.abs(e.clientY - lastPress.y) < 5;
  const n = now - lastPress.t < 500 && near ? lastPress.n + 1 : 1;
  lastPress = { t: now, x: e.clientX, y: e.clientY, n };
  return Math.max(n, e.detail || 0);
}

function pagePoint(view, e) {
  const box = view.div.getBoundingClientRect();
  return view.viewport.convertToPdfPoint(e.clientX - box.left, e.clientY - box.top);
}

function drawEditLayer(page) {
  const view = viewer.getPageView(page - 1);
  if (!view?.div || !view.viewport) return;
  let layer = view.div.querySelector(".folio-edit-layer");
  if (!editMode && !settling.has(page)) { layer?.remove(); return; }
  if (!layer) {
    layer = document.createElement("div");
    layer.className = "folio-edit-layer";
    view.div.appendChild(layer);
  }
  layer.textContent = "";
  if (editMode) {
    const pad = Math.max(2, 2.5 * view.viewport.scale);
    for (const block of textBlocks.get(page) ?? []) {
      if (para && para.page === page && para.block === block.index) continue;
      const r = rectInView(view, block.rect);
      const box = document.createElement("div");
      box.className = `edit-block${block.editable ? "" : " locked"}`;
      box.style.cssText = `left:${r.left - pad}px;top:${r.top - pad * 0.6}px;width:${r.width + pad * 2}px;height:${r.height + pad * 1.2}px`;
      box.addEventListener("pointerdown", (e) => {
        if (e.button !== 0) return;
        e.preventDefault(); e.stopPropagation();
        if (!block.editable) { finishParagraph(); post({ type: "editRefused", reason: block.reason ?? "" }); return; }
        openParagraph(page, block, e);
      });
      layer.appendChild(box);
    }
  }
  const written = settling.get(page);
  if (written) drawPreview(written, layer, view);
  if (para?.page === page && para.id) drawParagraph(layer, view);
}

// Opening, editing, keeping

async function openParagraph(page, block, e) {
  const view = viewer.getPageView(page - 1);
  const clicks = pressCount(e);
  // A second press while it is being opened: where the caret goes once it is open.
  if (para && !para.id && para.page === page && para.block === block.index) {
    para.clicks = clicks;
    para.point = pagePoint(view, e);
    return;
  }
  if (para) await finishParagraph();
  const opening = { page, block: block.index, clicks, point: pagePoint(view, e) };
  para = opening;
  let state;
  try { state = await request("paragraphOpen", { page, block: block.index }); }
  catch (error) { if (para === opening) para = null; post({ type: "editRefused", reason: error.message }); return; }
  if (para !== opening) { if (state?.id) request("paragraphClose", { id: state.id }).catch(() => {}); return; }
  if (!state || state.refused) { para = null; post({ type: "editRefused", reason: state?.refused ?? "" }); return; }
  para = { page, block: block.index, id: state.id, state, sel: [0, 0], anchor: 0, marked: null, goalX: null, queue: Promise.resolve(), pending: 0 };
  const caret = indexAt(para, opening.point) ?? state.count;
  if (opening.clicks === 2) selectRange(wordAround(para, caret));
  else if (opening.clicks >= 3) selectRange([0, state.count]);
  else place(caret);
  focusInput();
  drawEditLayer(page);
}

/** The paragraph kept as it is now: written into the file when it changed, and drawn over the page until the page,
 * read again, shows it. */
async function finishParagraph() {
  const p = para;
  if (!p) return;
  para = null;
  if (document.activeElement === input) input.blur();
  input.value = "";
  if (!p.id) return;
  await p.queue.catch(() => {});
  if (!p.state?.modified) {
    request("paragraphClose", { id: p.id }).catch(() => {});
    drawEditLayer(p.page);
    return;
  }
  settling.set(p.page, p);
  drawEditLayer(p.page);
  post({ type: "paragraphCommit", id: p.id, page: p.page });
}

/** Replaces start..end with text (the caret after it); kind groups typing (and deleting) into one undo step. */
function edit(start, end, text, kind, record = true) {
  const p = para;
  if (!p?.id) return;
  const typed = [...text].filter((c) => c !== "\n" && c !== "\r");
  // At once here (the caret, the words to step over), and in the app, in order.
  p.state.texts.splice(start, end - start, ...typed);
  p.state.count = p.state.texts.length;
  const caret = start + typed.length;
  p.sel = [caret, caret];
  p.anchor = caret;
  p.goalX = null;
  p.pending++;
  p.queue = p.queue
    .then(() => request("paragraphEdit", { id: p.id, start, end, text: typed.join(""), kind, record }))
    .then((state) => { if (state) answer(p, state); })
    .catch((error) => post({ type: "error", message: String(error?.message ?? error) }))
    .finally(() => { p.pending--; });
  drawEditLayer(p.page);
}

function answer(p, state) {
  // Typing ahead of the app keeps what is typed here; the lines come with the answer to the last change.
  if (p.pending > 1) { p.state = { ...state, texts: p.state.texts, count: p.state.count }; return; }
  p.state = state;
  renderPreview(p);
  if (para === p || settling.get(p.page) === p) drawEditLayer(p.page);
}

async function undoTyping(redo) {
  const p = para;
  if (!p?.id) return;
  await p.queue.catch(() => {});
  if (!redo && !p.state.canUndo) {
    // Nothing typed to take back: the paragraph is left, and the app's undo takes back the edits written before.
    await finishParagraph();
    post({ type: "key", key: "z", code: "KeyZ", ctrl: true, alt: false, shift: false });
    return;
  }
  const state = await request("paragraphUndo", { id: p.id, redo });
  if (!state || para !== p) return;
  p.state = state;
  place(Math.min(p.sel[0], state.count));
  renderPreview(p);
  drawEditLayer(p.page);
}

// The preview: the lines set again, drawn by pdf.js from the app's one-page PDF.

async function renderPreview(p) {
  if (p.rendering) { p.rerender = true; return; }
  p.rendering = true;
  try {
    do {
      p.rerender = false;
      const state = p.state;
      const view = viewer.getPageView(p.page - 1);
      if (!state.preview || !view?.viewport) { p.picture = null; continue; }
      const data = Uint8Array.from(atob(state.preview), (c) => c.charCodeAt(0));
      const task = pdfjsLib.getDocument({ data, cMapUrl: "../pdfjs/cmaps/", cMapPacked: true, standardFontDataUrl: "../pdfjs/standard_fonts/", wasmUrl: "../pdfjs/wasm/", isEvalSupported: false });
      try {
        const doc = await task.promise;
        const page = await doc.getPage(1);
        const viewport = page.getViewport({ scale: view.viewport.scale, rotation: view.viewport.rotation });
        const ratio = window.devicePixelRatio || 1;
        const canvas = document.createElement("canvas");
        canvas.width = Math.ceil(viewport.width * ratio);
        canvas.height = Math.ceil(viewport.height * ratio);
        await page.render({ canvas, canvasContext: canvas.getContext("2d"), viewport, transform: ratio === 1 ? undefined : [ratio, 0, 0, ratio, 0, 0] }).promise;
        if (p.state === state || !p.rerender) p.picture = { canvas, paint: state.paint, scale: view.viewport.scale, rotation: view.viewport.rotation };
      } finally { task.destroy(); }
    } while (p.rerender);
  } catch (error) {
    post({ type: "error", message: String(error?.message ?? error) });
  } finally {
    p.rendering = false;
  }
  if (para === p || settling.get(p.page) === p) drawEditLayer(p.page);
}

/** The lines as they are now over the page: the preview, where it paints (white where lines went). */
function drawPreview(p, layer, view) {
  const picture = p.picture;
  if (!picture || !p.state.paint) return;
  if (picture.scale !== view.viewport.scale || picture.rotation !== view.viewport.rotation) renderPreview(p);
  const width = view.viewport.width, height = view.viewport.height;
  const canvas = document.createElement("canvas");
  const ratio = picture.canvas.width / (width * (picture.scale / view.viewport.scale));
  canvas.width = picture.canvas.width;
  canvas.height = picture.canvas.height;
  canvas.className = "edit-preview";
  canvas.style.cssText = `width:${width}px;height:${height}px`;
  const ctx = canvas.getContext("2d");
  ctx.save();
  ctx.beginPath();
  for (const r of picture.paint) {
    const v = rectInView(view, r);
    ctx.rect(v.left * ratio, v.top * ratio, v.width * ratio, v.height * ratio);
  }
  ctx.clip();
  ctx.drawImage(picture.canvas, 0, 0, canvas.width, canvas.height);
  ctx.restore();
  layer.appendChild(canvas);
}

/** The paragraph being edited: its text (the preview), a quiet frame, the selection, the marked text and the caret. */
function drawParagraph(layer, view) {
  const p = para;
  const state = p.state;
  drawPreview(p, layer, view);
  const scale = view.viewport.scale;
  const pad = Math.max(2, 2.5 * scale);
  const bounds = rectInView(view, state.bounds);
  const frame = document.createElement("div");
  frame.className = `edit-paragraph${state.overflows ? " overflows" : ""}`;
  frame.style.cssText = `left:${bounds.left - pad}px;top:${bounds.top - pad * 0.6}px;width:${bounds.width + pad * 2}px;height:${bounds.height + pad * 1.2}px`;
  frame.addEventListener("pointerdown", (e) => pressInParagraph(e, view));
  layer.appendChild(frame);
  const spans = (range, cls) => {
    for (const line of state.lines) {
      const first = line.s[0]?.[0], last = line.s.at(-1)?.[0];
      if (first == null) continue;
      const lower = Math.max(range[0], first), upper = Math.min(range[1], last);
      if (lower >= upper) continue;
      const x0 = (line.s.find((s) => s[0] >= lower) ?? line.s[0])[1];
      const x1 = (line.s.find((s) => s[0] >= upper) ?? line.s.at(-1))[1];
      const r = rectInView(view, [x0, line.d, x1, line.t]);
      const box = document.createElement("div");
      box.className = cls;
      box.style.cssText = `left:${r.left}px;top:${r.top}px;width:${Math.max(r.width, 1)}px;height:${r.height}px`;
      layer.appendChild(box);
    }
  };
  if (p.sel[0] !== p.sel[1]) spans(p.sel, "edit-selection");
  if (p.marked) spans(p.marked, "edit-marked");
  const place = caretPlace(p, head(p));
  if (place) {
    const line = state.lines[place.line];
    const r = rectInView(view, [place.x, line.d, place.x, line.t]);
    if (p.sel[0] === p.sel[1]) {
      const caret = document.createElement("div");
      caret.className = "edit-caret";
      caret.style.cssText = `left:${r.left - 0.75}px;top:${r.top}px;height:${r.height}px`;
      layer.appendChild(caret);
    }
    // The input method's window opens at the caret.
    const box = view.div.getBoundingClientRect();
    input.style.left = `${box.left + r.left}px`;
    input.style.top = `${box.top + r.top}px`;
    input.style.height = `${r.height}px`;
    input.style.fontSize = `${Math.max(8, r.height * 0.8)}px`;
  }
}

// Caret and selection (atom indices; the lines come from the app in page space)

function isStop(p, index) { return !p.state.noStops.includes(index); }
function head(p) { return p.sel[0] === p.anchor ? p.sel[1] : p.sel[0]; }

function indexAt(p, point) {
  const [x, y] = point;
  let best = null, bestDistance = Infinity;
  for (const line of p.state.lines) {
    const d = y > line.t ? y - line.t : y < line.d ? line.d - y : 0;
    if (d < bestDistance) { bestDistance = d; best = line; }
  }
  return best ? nearestStop(p, best, x) : null;
}

function nearestStop(p, line, x) {
  let best = null, bestDistance = Infinity;
  for (const [index, sx] of line.s) {
    if (!isStop(p, index)) continue;
    const d = Math.abs(sx - x);
    if (d < bestDistance) { bestDistance = d; best = index; }
  }
  return best;
}

/** The line showing caret position index and its x there (a position at a line break goes with the next line). */
function caretPlace(p, index) {
  const lines = p.state.lines;
  let found = null;
  for (let li = 0; li < lines.length; li++) {
    const stop = lines[li].s.find((s) => s[0] === index);
    if (!stop) continue;
    found = { line: li, x: stop[1] };
    if (lines[li].s.at(-1)[0] !== index || li === lines.length - 1) return found;
  }
  if (found) return found;
  for (let li = 0; li < lines.length; li++) {
    const stop = lines[li].s.find((s) => s[0] >= index);
    if (stop) return { line: li, x: stop[1] };
  }
  const last = lines.at(-1);
  return last?.s.length ? { line: lines.length - 1, x: last.s.at(-1)[1] } : null;
}

function place(index, keepGoal = false) {
  const p = para;
  index = Math.min(Math.max(index, 0), p.state.count);
  p.sel = [index, index];
  p.anchor = index;
  if (!keepGoal) p.goalX = null;
  drawEditLayer(p.page);
}

function selectRange([start, end]) {
  const p = para;
  p.sel = [Math.max(0, start), Math.min(end, p.state.count)];
  p.anchor = p.sel[0];
  p.goalX = null;
  drawEditLayer(p.page);
}

function extendTo(index, keepGoal = false) {
  const p = para;
  index = Math.min(Math.max(index, 0), p.state.count);
  p.sel = [Math.min(index, p.anchor), Math.max(index, p.anchor)];
  if (!keepGoal) p.goalX = null;
  drawEditLayer(p.page);
}

const isWordChar = (p, i) => {
  const t = p.state.texts[i];
  return t != null && t.length > 0 && (/[\p{L}\p{N}]/u.test(t) || [...t].length > 1);
};

function wordAround(p, index) {
  let lower = index;
  if (!isWordChar(p, index) && index > 0 && isWordChar(p, index - 1)) lower = index - 1;
  if (!isWordChar(p, lower)) return [index, Math.min(index + 1, p.state.count)];
  let upper = lower;
  while (lower > 0 && isWordChar(p, lower - 1)) lower--;
  while (upper < p.state.count && isWordChar(p, upper)) upper++;
  return [lower, upper];
}

function wordStep(p, index, forward) {
  let i = index;
  if (forward) {
    while (i < p.state.count && !isWordChar(p, i)) i++;
    while (i < p.state.count && isWordChar(p, i)) i++;
  } else {
    while (i > 0 && !isWordChar(p, i - 1)) i--;
    while (i > 0 && isWordChar(p, i - 1)) i--;
  }
  return i;
}

function charStep(p, index, forward) {
  let i = index;
  do { i += forward ? 1 : -1; } while (i > 0 && i < p.state.count && !isStop(p, i));
  return Math.min(Math.max(i, 0), p.state.count);
}

function lineStep(p, index, step) {
  const lines = p.state.lines;
  const at = caretPlace(p, index);
  if (!at) return index;
  const goal = p.goalX ?? at.x;
  p.goalX = goal;
  const target = at.line + step;
  if (target < 0) return 0;
  if (target >= lines.length) return p.state.count;
  return nearestStop(p, lines[target], goal) ?? index;
}

function lineEdge(p, index, end) {
  const lines = p.state.lines;
  const at = caretPlace(p, index);
  if (!at) return index;
  const stops = lines[at.line].s.filter((s) => isStop(p, s[0]));
  const stop = end ? stops.at(-1) : stops[0];
  if (!stop) return index;
  // The end of a line that goes on: before the space it breaks at.
  if (end && at.line < lines.length - 1 && stops.length > 1 && /^\s*$/.test(p.state.texts[stop[0] - 1] ?? "")) return stops.at(-2)[0];
  return stop[0];
}

function pressInParagraph(e, view) {
  if (e.button !== 0 || !para) return;
  e.preventDefault(); e.stopPropagation();
  const p = para;
  const index = indexAt(p, pagePoint(view, e));
  if (index == null) return;
  const clicks = pressCount(e);
  if (clicks === 2) selectRange(wordAround(p, index));
  else if (clicks >= 3) selectRange([0, p.state.count]);
  else if (e.shiftKey) extendTo(index);
  else place(index);
  focusInput();
  const target = e.currentTarget;
  target.setPointerCapture?.(e.pointerId);
  const move = (m) => {
    if (para !== p) return;
    const i = indexAt(p, pagePoint(view, m));
    if (i != null && i !== head(p)) extendTo(i);
  };
  const up = () => { target.removeEventListener("pointermove", move); target.removeEventListener("pointerup", up); };
  if (clicks === 1) { target.addEventListener("pointermove", move); target.addEventListener("pointerup", up); }
}

// Typing: a hidden text field takes the keys and the input method (its window opens at the caret).

const input = document.createElement("textarea");
input.className = "edit-input";
input.setAttribute("autocomplete", "off");
input.spellcheck = false;
input.setAttribute("aria-label", "PDF text");
document.body.appendChild(input);

function focusInput() {
  input.value = "";
  input.focus({ preventScroll: true });
}

input.addEventListener("input", (e) => {
  if (!para || e.isComposing || e.inputType === "insertCompositionText") return;
  const text = input.value;
  input.value = "";
  if (text) edit(para.marked?.[0] ?? para.sel[0], para.marked?.[1] ?? para.sel[1], text, 0);
  para && (para.marked = null);
});
input.addEventListener("compositionstart", () => { if (para) para.marked = null; });
input.addEventListener("compositionupdate", (e) => compose(e.data ?? "", false));
input.addEventListener("compositionend", (e) => { compose(e.data ?? "", true); input.value = ""; });

function compose(text, done) {
  const p = para;
  if (!p?.id) return;
  const [start, end] = p.marked ?? p.sel;
  const first = !p.marked;
  edit(start, end, text, 0, first);
  const n = [...text].length;
  p.marked = done || n === 0 ? null : [start, start + n];
  drawEditLayer(p.page);
}

input.addEventListener("copy", (e) => {
  if (!para || para.sel[0] === para.sel[1]) return;
  e.clipboardData.setData("text/plain", para.state.texts.slice(para.sel[0], para.sel[1]).join(""));
  e.preventDefault();
});
input.addEventListener("cut", (e) => {
  if (!para || para.sel[0] === para.sel[1]) return;
  e.clipboardData.setData("text/plain", para.state.texts.slice(para.sel[0], para.sel[1]).join(""));
  e.preventDefault();
  edit(para.sel[0], para.sel[1], "", 4);
});
input.addEventListener("paste", (e) => {
  if (!para) return;
  e.preventDefault();
  // One paragraph: line breaks become spaces.
  const text = (e.clipboardData.getData("text/plain") ?? "").replace(/\s*[\r\n]+\s*/g, " ");
  if (text) edit(para.sel[0], para.sel[1], text, 5);
});

input.addEventListener("keydown", (e) => {
  const p = para;
  if (!p || e.isComposing || e.keyCode === 229) return;
  const key = e.key, shift = e.shiftKey, ctrl = e.ctrlKey;
  const h = head(p);
  const collapsed = p.sel[0] === p.sel[1];
  const move = (index, keepGoal = false) => (shift ? extendTo(index, keepGoal) : place(index, keepGoal));
  let handled = true;
  if (key === "Escape" || (key === "Enter" && !shift)) finishParagraph();
  else if (key === "ArrowLeft") move(!shift && !collapsed ? p.sel[0] : ctrl ? wordStep(p, h, false) : charStep(p, h, false));
  else if (key === "ArrowRight") move(!shift && !collapsed ? p.sel[1] : ctrl ? wordStep(p, h, true) : charStep(p, h, true));
  else if (key === "ArrowUp") move(lineStep(p, h, -1), true);
  else if (key === "ArrowDown") move(lineStep(p, h, 1), true);
  else if (key === "Home") move(ctrl ? 0 : lineEdge(p, h, false));
  else if (key === "End") move(ctrl ? p.state.count : lineEdge(p, h, true));
  else if (key === "Backspace") {
    if (!collapsed) edit(p.sel[0], p.sel[1], "", 1);
    else if (h > 0) edit(ctrl ? wordStep(p, h, false) : charStep(p, h, false), h, "", 1);
  } else if (key === "Delete") {
    if (!collapsed) edit(p.sel[0], p.sel[1], "", 2);
    else if (h < p.state.count) edit(h, ctrl ? wordStep(p, h, true) : charStep(p, h, true), "", 2);
  } else if (ctrl && !e.altKey && key.toLowerCase() === "a") selectRange([0, p.state.count]);
  else if (ctrl && !e.altKey && key.toLowerCase() === "z") undoTyping(shift);
  else if (ctrl && !e.altKey && key.toLowerCase() === "y") undoTyping(true);
  else if (ctrl && !e.altKey && ["c", "x", "v"].includes(key.toLowerCase())) { e.stopPropagation(); return; } // the copy, cut and paste events
  else if (key === "Tab") edit(p.sel[0], p.sel[1], " ", 0);
  else handled = false;
  if (handled) { e.preventDefault(); e.stopPropagation(); }
  else if (!ctrl && !e.altKey) e.stopPropagation(); // letters go to the input event
});

// After the edit is written: only its page is read again from the file and drawn again, the picture on screen kept up
// until the new one is there.
async function swapPage(number, url) {
  const view = viewer.getPageView(number - 1);
  let doc;
  try {
    doc = await pdfjsLib.getDocument({ url, cMapUrl: "../pdfjs/cmaps/", cMapPacked: true, standardFontDataUrl: "../pdfjs/standard_fonts/", wasmUrl: "../pdfjs/wasm/", enableXfa: false, isEvalSupported: false }).promise;
  } catch { settled(number); return reload(url); }
  if (!view || doc.numPages !== pdf?.numPages) { settled(number); return reload(url); }
  const page = await doc.getPage(number);
  swappedDocs.push(doc);
  swappedPages.set(number, page);
  // The page as it shows now (with the edit drawn over it), until the new drawing is there.
  let frozen = null;
  const source = view.div.querySelector(".canvasWrapper canvas");
  if (source?.width) {
    frozen = document.createElement("canvas");
    frozen.width = source.width; frozen.height = source.height;
    frozen.className = "edit-frozen";
    const ctx = frozen.getContext("2d");
    ctx.drawImage(source, 0, 0);
    const preview = view.div.querySelector(".folio-edit-layer .edit-preview");
    if (preview) ctx.drawImage(preview, 0, 0, frozen.width, frozen.height);
  }
  const done = new Promise((resolve) => {
    const finish = ({ pageNumber }) => { if (pageNumber === number) { eventBus.off("pagerendered", finish); resolve(); } };
    eventBus.on("pagerendered", finish);
    setTimeout(resolve, 2500);
  });
  view.setPdfPage(page);
  if (frozen) view.div.appendChild(frozen);
  viewer.update();
  await done;
  // A moment for the drawing to be on screen.
  requestAnimationFrame(() => frozen?.remove());
  settled(number);
  repaintThumbnail(number);
  refreshAnnotations?.();
}

/** The written paragraph is no longer drawn over its page; the page's paragraphs are read again. */
function settled(number) {
  settling.delete(number);
  textBlocks.delete(number);
  asked.delete(number);
  if (editMode) askForVisibleBlocks();
  drawEditLayer(number);
}

// A press on the page outside the paragraph being edited keeps it.
container.addEventListener("pointerdown", (e) => {
  if (para && !e.target.closest?.(".edit-paragraph") && !e.target.closest?.(".edit-block")) finishParagraph();
}, true);
eventBus.on("pagerendered", ({ pageNumber }) => { if ((editMode && textBlocks.has(pageNumber)) || settling.has(pageNumber)) drawEditLayer(pageNumber); });
eventBus.on("pagechanging", () => askForVisibleBlocks());
container.addEventListener("scroll", () => {
  if (editMode) askForVisibleBlocks();
  if (para?.id) drawEditLayer(para.page);
}, { passive: true });

// MARK: Commands from the app

host.addEventListener("message", async (e) => {
  const m = e.data;
  switch (m.cmd) {
    case "open": labels = m.labels ?? labels; if (m.colorRules) colorRules = m.colorRules; applyLabels(); await open(m); break;
    case "reload": await reload(m.url); break;
    case "resolved":
      // The file now holds these: they get their real names.
      for (const { temp, id } of m.map) {
        for (const changes of [...undoStack, ...redoStack]) {
          for (const c of changes) for (const entry of [c.before, c.after]) if (entry?.id === temp) entry.id = id;
        }
        for (const list of pageAnnotations.values()) for (const entry of list) if (entry.id === temp) entry.id = id;
        if (selected?.id === temp) { selected.id = id; drawSelection(selected.page); }
      }
      break;
    case "undone": {
      const changes = undoStack.pop();
      if (changes) { applyChanges([...changes].reverse(), "before"); redoStack.push(changes); }
      break;
    }
    case "redone": {
      const changes = redoStack.pop();
      if (changes) { applyChanges(changes, "after"); undoStack.push(changes); }
      break;
    }
    // `silent`: shown, not recorded for 撤销 (a new note while its card is open: it is recorded once, when the card closes).
    case "addEntry": {
      const parent = m.parentId ? findEntry(m.page, m.parentId) : null;
      const entryColor = m.color ?? parent?.colorKey ?? color;
      const entryRect = m.rect ?? parent?.rect ?? [0, 0, 20, 20];
      (m.silent ? (c) => applyChanges(c, "after") : commit)([{ page: m.page, before: null, after: {
        id: m.temp, page: m.page, subtype: m.subtype, rect: entryRect, quads: null, strokes: null, colorKey: entryColor, colorRgb: rgbOfKey(entryColor),
        contents: m.contents ?? "", quoted: "", author: m.author ?? annotationAuthor, modified: Date.now(), live: true, parentId: m.parentId ?? null,
        ...(m.subtype === "FreeText" ? { textRgb: rgbOfKey(entryColor), fontSize: m.fontSize || textSize, fillRgb: null } : {}),
      } }]);
      if (m.parentId) postReplies(m.page, m.parentId);
      break;
    }
    case "modifyEntry": {
      const entry = findEntry(m.page, m.id);
      if (!entry) break;
      const change = {};
      if (m.color) {
        change.colorKey = m.color; change.colorRgb = rgbOfKey(m.color);
        if (entry.subtype === "FreeText") change.textRgb = rgbOfKey(m.color);
      }
      if (m.contents != null) change.contents = m.contents;
      if (m.subtype) change.subtype = m.subtype;
      if (m.rect) change.rect = m.rect;
      if (m.fontSize) change.fontSize = m.fontSize;
      const copy = changedCopy(entry, change);
      (m.silent ? (c) => applyChanges(c, "after") : commit)([{ page: m.page, before: entry, after: copy }]);
      if (selected?.id === m.id) select(copy, m.page);
      if (entry.parentId) postReplies(m.page, entry.parentId);
      break;
    }
    case "track": tracked = m.page ? { page: m.page, rect: m.rect, key: m.key } : null; break;
    case "colorRules":
      colorRules = Array.isArray(m.colors) ? m.colors : [];
      renderAnnotationList();
      break;
    case "tooltips": tooltips = !!m.on; break;
    case "editingBox":
      editingBox = m.id ?? null;
      if (m.page) drawMarks(m.page);
      break;
    case "removeEntry": {
      if (!findEntry(m.page, m.id)) break;
      // Removing a parent takes its replies with it, in one undo step.
      removeEntries([m.id], m.silent);
      break;
    }
    case "translateSelection": {
      // 划词翻译 by shortcut or menu: the selection as it is now, with where it is.
      const found = selectionInfo() ?? lastSelection;
      if (found?.text) post({ type: "translateSelection", text: found.text, page: found.pages?.[0]?.page ?? 1, ...selectionGeometry() });
      break;
    }
    case "markSelection": {
      const found = m.found ?? selectionInfo() ?? lastSelection;
      if (!found?.text) break;
      const created = addMarkup(m.subtype, found, m.color ?? null);
      clearSelection();
      lastSelection = null;
      post({ type: "selection", text: "" });
      if (m.comment && created?.length) {
        const { page, entry } = created[0];
        const view = viewer.getPageView(page - 1);
        if (view?.div && view.viewport) post({ type: "annotationComment", ...annotationMessage(entry, { number: page, div: view.div, view }) });
      }
      break;
    }
    case "textboxAtSelection": {
      const found = m.found ?? selectionInfo() ?? lastSelection;
      const first = found?.pages?.[0], quad = first?.quads?.[0];
      const view = first && viewer.getPageView(first.page - 1);
      if (!quad || !view?.div || !view.viewport) break;
      const x = Math.min(quad[0], quad[4]);
      const y = (Math.max(quad[1], quad[3]) + Math.min(quad[5], quad[7])) / 2;
      const origin = view.div.getBoundingClientRect();
      const [cx, cy] = view.viewport.convertToViewportPoint(x, y);
      post({ type: "textbox", page: first.page, x, y, clientX: origin.left + cx, clientY: origin.top + cy,
        color: m.color ?? color, textSize: m.textSize ?? textSize, scale: view.viewport.scale });
      clearSelection();
      lastSelection = null;
      post({ type: "selection", text: "" });
      break;
    }
    case "insets":
      document.documentElement.style.setProperty("--top-inset", `${m.top}px`);
      document.documentElement.style.setProperty("--sidebar-top", `${m.sidebarTop}px`);
      if (m.sidebarWidth) document.documentElement.style.setProperty("--sidebar-width", `${m.sidebarWidth}px`);
      break;
    case "surface":
      document.documentElement.style.setProperty("--surface-alpha", m.alpha);
      break;
    case "password":
      if (!pendingPassword || m.request !== pendingPassword.request) break;
      if (m.value != null) pendingPassword.update(m.value);
      else if (pendingPassword && opens.owns(pendingPassword.load)) {
        pendingPassword.load.controller.abort();
        opens.discard(pendingPassword.load);
        if (!pdf) showMessage(label("encrypted"));
      }
      pendingPassword = null;
      break;
    case "tool": {
      const changed = m.tool !== tool;
      tool = m.tool; color = m.color ?? color;
      if (m.inkWidth) inkWidth = m.inkWidth;
      if (m.textSize) textSize = m.textSize;
      if (m.rectangleWidth) rectangleWidth = m.rectangleWidth;
      if (m.colors) toolColors = m.colors;
      updatePlacingCursors();
      if (m.eraserSize) eraserSize = m.eraserSize;
      if (tool === "eraser") updateEraserCursor();
      document.body.className = document.body.className.replace(/\btool-\S+/g, "").trim() + ` tool-${tool}`;
      if (tool !== "select") select(null);
      // Choosing a markup tool with text already selected marks that text right away, as in the macOS reader.
      const markup = { highlight: "Highlight", underline: "Underline", strike: "StrikeOut" }[tool];
      if (changed && markup) {
        const found = selectionInfo();
        if (found) { addMarkup(markup, found); clearSelection(); post({ type: "selection", text: "" }); }
      }
      break;
    }
    case "zoom":
      followedZoom = 1;
      suppressScroll++;
      if (m.value === "in") { autoFit = null; viewer.increaseScale(); }
      else if (m.value === "out") { autoFit = null; viewer.decreaseScale(); }
      else {
        autoFit = m.value === "page-width" ? "page-width" : null;
        viewer.currentScaleValue = m.value;
      }
      setTimeout(() => suppressScroll--, 80);
      post({ type: "position", ...currentPosition() });
      break;
    case "syncZoom": {
      // The other pane zoomed by `factor` with a pinch or Ctrl + wheel: this one follows, by as much, to the same place.
      // pdf.js rounds its scale to 1%, which at half the other pane's scale (a side-by-side translation) swallows each
      // small step of a slow pinch: the steps add up here until they count, as zoomBy's do.
      const factor = Number(m.factor);
      if (!pdf || !viewer.currentScale || !(factor > 0)) break;
      autoFit = null;
      suppressScroll++;
      followedZoom *= factor;
      const current = viewer.currentScale;
      if (Math.round(current * followedZoom * 100) !== Math.round(current * 100)) {
        const box = container.getBoundingClientRect();
        viewer.updateScale({ scaleFactor: followedZoom, origin: [box.left + box.width / 2, box.top + box.height / 2], drawingDelay: 150 });
        const reached = viewer.currentScale;
        followedZoom = reached <= 0.1 || reached >= 25 ? 1 : current * followedZoom / reached;
      }
      if (m.page != null && m.fraction != null) {
        const view = viewer.getPageView(m.page - 1);
        if (view?.div) {
          container.scrollTop = view.div.offsetTop + m.fraction * view.div.clientHeight;
          if (m.xFraction != null) container.scrollLeft = view.div.offsetLeft + m.xFraction * view.div.clientWidth;
        }
      }
      setTimeout(() => suppressScroll--, 80);
      clearTimeout(zoomSaved);
      zoomSaved = setTimeout(() => post({ type: "position", ...currentPosition() }), 200);
      break;
    }
    case "layout": viewer.spreadMode = m.value === "twoUp" ? 1 : 0; if (autoFit) viewer.currentScaleValue = autoFit; break;
    case "find": showSidebarIfNeeded(m.query); find(m.query ?? "", !!m.previous); break;
    case "chatShow":
      selectQuote(m.page, m.quote)
        .then((found) => {
          post({ type: "chatDone", req: m.req, found: !!found });
          // Shown, not kept: cleared after a moment unless the reader selected something else.
          if (found) {
            const shown = document.getSelection().toString();
            const token = ++citationFlash;
            setTimeout(() => { if (token === citationFlash && document.getSelection().toString() === shown) clearSelection(); }, 2500);
          }
        })
        .catch((e) => post({ type: "chatDone", req: m.req, error: String(e?.message ?? e) }));
      break;
    case "chatHighlight":
      selectQuote(m.page, m.quote).then((found) => {
        if (!found) { post({ type: "chatDone", req: m.req, error: `These words were not found on page ${m.page}; copy them exactly from the text.` }); return; }
        const key = m.color ? (/^#[0-9a-f]{6}$/i.test(m.color) ? m.color : m.color.toLowerCase()) : null;
        addMarkup("Highlight", found, key, m.comment ?? "");
        clearSelection();
        post({ type: "chatDone", req: m.req, text: found.text });
      }).catch((e) => post({ type: "chatDone", req: m.req, error: String(e?.message ?? e) }));
      break;
    case "goto":
      remember();
      if (m.top != null) viewer.scrollPageIntoView({ pageNumber: m.page, destArray: [null, { name: "XYZ" }, m.left ?? 0, m.top, null] });
      else viewer.currentPageNumber = m.page;
      break;
    case "step":
      if (m.value === "next") viewer.nextPage();
      else if (m.value === "previous") viewer.previousPage();
      else if (m.value === "first") viewer.currentPageNumber = 1;
      else if (m.value === "last" && pdf) viewer.currentPageNumber = pdf.numPages;
      break;
    case "history": {
      const from = m.value === "back" ? back : forward, to = m.value === "back" ? forward : back;
      const position = from.pop();
      if (position) { to.push(currentPosition()); goTo(position); }
      break;
    }
    case "theme": document.documentElement.dataset.theme = m.dark ? "dark" : "light"; break;
    case "shadows": document.body.classList.toggle("no-shadows", !m.on); break;
    case "sidebar":
      if (m.animate) holdFit();
      document.body.classList.toggle("no-sidebar", !m.visible);
      break;
    case "hold": holdFit(); break;
    case "sidebarTab": showSidebarTab(m.value, true); break;
    case "sidebarPane": preferredPane = m.value || "thumbnails"; showPreferredPane(); break;
    case "scrollTo": {
      const view = viewer.getPageView((m.page ?? 1) - 1);
      if (!view?.div) break;
      suppressScroll++;
      container.scrollTop = view.div.offsetTop + m.fraction * view.div.clientHeight;
      setTimeout(() => suppressScroll--, 60);
      break;
    }
    case "selectAnnotation": {
      // A rectangle just drawn is selected, with its handles; without an id, nothing is.
      const entry = m.id ? findEntry(m.page, m.id) : null;
      select(entry ?? null, m.page);
      break;
    }
    case "flushPosition": if (pdf) post({ type: "position", ...currentPosition() }); break;
    case "clearSelection": clearSelection(); break;
    case "overlay": overlayOpen = !!m.open; break;
    case "editMode": setEditMode(!!m.on); break;
    case "textBlocks": textBlocks.set(m.page, m.blocks ?? []); drawEditLayer(m.page); break;
    case "paragraphResult": answered(m); break;
    case "pageChanged": await swapPage(m.page, m.url); break;
    case "paragraphSettled": settled(m.page); break;
    case "print": await print(); break;
  }
});

function showSidebarIfNeeded(query) {
  if (query) showSidebarTab("hits");
}

function applyLabels() {
  for (const [pane, key] of [["thumbnails", "thumbnails"], ["outline", "outline"], ["annotations", "annotations"], ["hits", "hits"]]) {
    const button = document.querySelector(`#sidebarTabs button[data-pane="${pane}"]`);
    if (button && labels[key]) button.title = labels[key];
  }
  renderHits();
}

renderHits();
post({ type: "ready" });
