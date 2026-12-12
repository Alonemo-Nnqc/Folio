// A figure tour on a canvas of its own (CHAT-20): the figure on a stage, the explanation in a panel beside it — never
// over it. The camera glides from part to part inside the stage, the rest of the figure dims, and a line joins the
// part to its explanation, whose head stays level with it. The panel takes about a third of the width (below the
// figure when the window is narrow). ← → go from part to part (↑ ↓ scroll its explanation), the wheel zooms, a drag
// moves the figure, 0 shows it whole, Esc closes.
import { makeRenderer, escapeHTML } from "./markdown";
import { circled, figureOverlay, flowHTML, partRect, type FigureData } from "./figure";
import type { Labels, Outgoing, Paper } from "./types";

export interface FigureCanvas { show(index: number): void; destroy(): void }

const BAR = 56;
const EASE = "cubic-bezier(0.22, 1, 0.36, 1)";

export function mountFigureCanvas(root: HTMLElement, data: FigureData, labels: Labels, papers: Paper[], post: (message: Outgoing) => void,
                                  start = 0): FigureCanvas {
  const md = makeRenderer(() => papers, () => labels.page);
  const width = data.result?.width ?? 1000, height = data.result?.height ?? 600;
  root.classList.add("folio-chat", "folio-figure-canvas");
  root.innerHTML =
    `<div class="fc-stage"><div class="fc-world"><img src="${escapeHTML(data.result?.src ?? "")}" alt="" draggable="false">` +
    `<div class="fc-overlay"></div></div>` +
    `<svg class="fc-dim" aria-hidden="true"><defs><mask id="fc-hole"><rect width="100%" height="100%" fill="white"/><rect class="fc-hole" rx="8" fill="black"/></mask></defs>` +
    `<rect width="100%" height="100%" mask="url(#fc-hole)"/></svg></div>` +
    `<aside class="fc-panel"></aside>` +
    `<svg class="fc-links" aria-hidden="true"><path class="fc-leader"/><circle class="fc-dot" r="2.5"/></svg>` +
    `<div class="fc-bar"><span class="fc-title">${escapeHTML([data.spec.figure, labels.page.replace("%@", String(data.spec.page))].filter(Boolean).join(" · "))}</span>` +
    `<span class="fc-chips">${data.spec.parts.map((p, i) => `<button type="button" data-part="${i}" title="${escapeHTML(p.name)}">${circled(i + 1)} <span>${escapeHTML(p.name)}</span></button>`).join("")}</span>` +
    `<button type="button" class="fc-whole" title="0">${escapeHTML(labels.figureWhole)}</button></div>`;
  const stage = root.querySelector<HTMLElement>(".fc-stage")!;
  const world = root.querySelector<HTMLElement>(".fc-world")!;
  const overlay = root.querySelector<HTMLElement>(".fc-overlay")!;
  const panel = root.querySelector<HTMLElement>(".fc-panel")!;
  const hole = root.querySelector<SVGRectElement>(".fc-hole")!;
  const dim = root.querySelector<SVGSVGElement>(".fc-dim")!;
  const links = root.querySelector<SVGSVGElement>(".fc-links")!;
  const leader = root.querySelector<SVGPathElement>(".fc-leader")!;
  const dot = root.querySelector<SVGCircleElement>(".fc-dot")!;
  world.style.width = `${width}px`;
  world.style.height = `${height}px`;

  let selected = -1;
  let camera = { scale: 1, x: 0, y: 0 };

  /** The stage and the panel: side by side, or the panel under the figure in a narrow window. */
  function layout() {
    const w = root.clientWidth, h = root.clientHeight - BAR;
    const stacked = w < 820;
    const gap = 16;
    if (stacked) {
      const ph = Math.round(Math.min(Math.max(h * 0.42, 220), h - 200));
      return { stacked, stage: { x: 0, y: 0, w, h: h - ph - gap / 2 }, panel: { x: gap, y: h - ph, w: w - gap * 2, h: ph - gap / 2 } };
    }
    // About a third of the width: wide enough for a formula, the figure keeps the rest.
    const pw = Math.round(Math.min(Math.max(w * 0.34, 320), 500));
    return { stacked, stage: { x: 0, y: 0, w: w - pw - gap * 2, h }, panel: { x: w - pw - gap, y: gap, w: pw, h: h - gap * 2 } };
  }

  function arrange() {
    const { stacked, stage: s, panel: p } = layout();
    root.classList.toggle("stacked", stacked);
    Object.assign(stage.style, { left: `${s.x}px`, top: `${s.y}px`, width: `${s.w}px`, height: `${s.h}px` });
    Object.assign(panel.style, { left: `${p.x}px`, width: `${p.w}px`, maxHeight: `${p.h}px` });
    if (stacked) Object.assign(panel.style, { top: `${p.y}px`, height: `${p.h}px` });
    else panel.style.height = "";
    return { s, p, stacked };
  }

  function apply(animated: boolean) {
    world.style.transition = animated ? `transform 0.55s ${EASE}` : "none";
    world.style.transform = `translate(${camera.x}px, ${camera.y}px) scale(${camera.scale})`;
    // Handles keep their size on screen whatever the zoom.
    world.style.setProperty("--inv", String(1 / camera.scale));
    place(animated);
  }

  /** The whole figure in view. */
  function whole(animated = true) {
    const { s } = arrange();
    const scale = Math.min(s.w * 0.92 / width, s.h * 0.92 / height);
    camera = { scale, x: (s.w - width * scale) / 2, y: (s.h - height * scale) / 2 };
    selected = -1;
    draw();
    apply(animated);
  }

  /** Part `index` large enough to read, in the middle of the stage, with what is around it. */
  function show(index: number, animated = true) {
    if (index < 0 || index >= data.spec.parts.length) return;
    selected = index;
    const { s } = arrange();
    const r = partRect(data, index);
    if (r) {
      const bw = r.w * width, bh = r.h * height;
      const fit = Math.min(s.w * 0.92 / width, s.h * 0.92 / height);
      const scale = Math.max(fit, Math.min(s.w * 0.62 / bw, s.h * 0.62 / bh, 3.2));
      const cx = (r.x + r.w / 2) * width * scale, cy = (r.y + r.h / 2) * height * scale;
      camera = { scale, x: s.w / 2 - cx, y: s.h / 2 - cy };
    }
    draw();
    apply(animated);
  }

  /** The boxes, and on the chosen one a frame to move it and corners to resize it. */
  function drawOverlay() {
    overlay.innerHTML = figureOverlay(data, selected);
    const r = selected >= 0 ? partRect(data, selected) : null;
    if (!r) return;
    overlay.insertAdjacentHTML("beforeend", `<div class="fc-edit" title="${escapeHTML(labels.figureAdjust ?? "")}" ` +
      `style="left:${r.x * 100}%;top:${r.y * 100}%;width:${r.w * 100}%;height:${r.h * 100}%">` +
      ["nw", "ne", "sw", "se"].map((c) => `<span class="fc-handle ${c}" data-handle="${c}"></span>`).join("") + `</div>`);
  }

  function draw() {
    drawOverlay();
    root.querySelectorAll<HTMLElement>(".fc-chips button").forEach((b, i) => b.classList.toggle("on", i === selected));
    const part = data.spec.parts[selected];
    if (!part) {
      // The whole figure: what the parts are, to choose from.
      panel.innerHTML = `<div class="fc-panel-head"><b>${escapeHTML(data.spec.figure ?? labels.figureWhole)}</b></div>` +
        `<ol class="fc-list">${data.spec.parts.map((p, i) => `<li><button type="button" data-part="${i}"><span class="n">${circled(i + 1)}</span>` +
          `<span><b>${escapeHTML(p.name)}</b>${p.note ? `<small>${escapeHTML(p.note)}</small>` : ""}</span></button></li>`).join("")}</ol>`;
      return;
    }
    const explanation = data.explanations[selected];
    panel.innerHTML = `<div class="fc-panel-head"><span class="n">${circled(selected + 1)}</span><b>${escapeHTML(part.name)}</b>` +
      (data.manual?.[selected] ? `<button type="button" class="fc-reset" data-reset title="${escapeHTML(labels.figureReset ?? "")}">↺</button>` : "") +
      `<span class="fc-count">${selected + 1} / ${data.spec.parts.length}</span></div>` +
      (labels.figureAdjust ? `<div class="fc-hint">${escapeHTML(labels.figureAdjust)}</div>` : "") +
      `<div class="fc-panel-body">${flowHTML(part.flow)}${explanation ? `<div class="markdown">${md.render(explanation)}</div>` : ""}</div>` +
      `<div class="fc-panel-foot"><button type="button" data-step="-1" ${selected === 0 ? "disabled" : ""}>‹ ${escapeHTML(data.spec.parts[selected - 1]?.name ?? "")}</button>` +
      `<button type="button" data-step="1" ${selected >= data.spec.parts.length - 1 ? "disabled" : ""}>${escapeHTML(data.spec.parts[selected + 1]?.name ?? "")} ›</button></div>`;
    panel.querySelector(".fc-panel-body")?.scrollTo({ top: 0 });
  }

  /** The dimmed rest, the panel level with the part, and the line between them, where the camera puts the part. */
  function place(animated: boolean) {
    const { s, p, stacked } = arrange();
    const r = selected >= 0 ? partRect(data, selected) : null;
    dim.classList.toggle("on", !!r);
    const transition = animated ? `all 0.55s ${EASE}` : "none";
    if (!r) {
      leader.setAttribute("d", "");
      dot.style.opacity = "0";
      if (!stacked) { panel.style.transition = animated ? `top 0.55s ${EASE}` : "none"; panel.style.top = `${p.y}px`; }
      return;
    }
    const box = {
      x: camera.x + r.x * width * camera.scale, y: camera.y + r.y * height * camera.scale,
      w: r.w * width * camera.scale, h: r.h * height * camera.scale,
    };
    for (const [name, value] of [["x", box.x - 6], ["y", box.y - 6], ["width", box.w + 12], ["height", box.h + 12]] as const) hole.setAttribute(name, String(value));
    hole.style.transition = transition;
    // The panel's head level with the part (beside the figure), as far as the panel fits.
    let top = p.y;
    if (!stacked) {
      const ph = Math.min(panel.offsetHeight || 320, p.h);
      top = Math.min(Math.max(p.y, box.y + s.y - 8), p.y + p.h - ph);
      panel.style.transition = animated ? `top 0.55s ${EASE}` : "none";
      panel.style.top = `${top}px`;
    }
    // From the side of the box that faces the panel to the panel's edge.
    const from = stacked ? { x: s.x + box.x + box.w / 2, y: s.y + box.y + box.h + 6 } : { x: s.x + box.x + box.w + 6, y: s.y + box.y + Math.min(box.h / 2, 24) };
    const to = stacked ? { x: p.x + 28, y: p.y } : { x: p.x, y: top + 22 };
    const d = stacked
      ? `M${from.x},${from.y} C${from.x},${(from.y + to.y) / 2} ${to.x},${(from.y + to.y) / 2} ${to.x},${to.y}`
      : `M${from.x},${from.y} C${(from.x + to.x) / 2},${from.y} ${(from.x + to.x) / 2},${to.y} ${to.x},${to.y}`;
    leader.style.transition = dot.style.transition = animated ? `opacity 0.3s` : "none";
    leader.setAttribute("d", d);
    dot.setAttribute("cx", String(from.x));
    dot.setAttribute("cy", String(from.y));
    // Only while the part is on the stage.
    const visible = from.x > s.x - 2 && from.x < s.x + s.w + 2 && from.y > s.y - 2 && from.y < s.y + s.h + 2;
    leader.style.opacity = dot.style.opacity = visible ? "1" : "0";
    links.style.transition = transition;
  }

  // The figure under the pointer: the wheel zooms about it, a drag moves it.
  stage.addEventListener("wheel", (event) => {
    event.preventDefault();
    const factor = Math.exp(-event.deltaY * (event.ctrlKey ? 0.01 : 0.002));
    const scale = Math.min(Math.max(camera.scale * factor, 0.1), 8);
    const rect = stage.getBoundingClientRect();
    const px = event.clientX - rect.left, py = event.clientY - rect.top;
    camera = { scale, x: px - (px - camera.x) * (scale / camera.scale), y: py - (py - camera.y) * (scale / camera.scale) };
    apply(false);
  }, { passive: false });
  let drag: { x: number; y: number; cx: number; cy: number } | null = null;
  // The chosen box moved or resized by hand (fractions of the picture).
  let edit: { x: number; y: number; handle: string; start: { x: number; y: number; w: number; h: number } } | null = null;
  stage.addEventListener("pointerdown", (event) => {
    const frame = (event.target as Element).closest?.(".fc-edit");
    if (frame && selected >= 0) {
      const r = partRect(data, selected);
      if (!r) return;
      edit = { x: event.clientX, y: event.clientY, handle: (event.target as HTMLElement).dataset.handle ?? "move", start: { ...r } };
      stage.setPointerCapture(event.pointerId);
      event.preventDefault();
      return;
    }
    const part = (event.target as Element).closest?.("g.part, [data-figure-part]") as HTMLElement | null;
    if (part) { show(part.dataset.figurePart !== undefined ? Number(part.dataset.figurePart) : Number(part.dataset.n) - 1); return; }
    drag = { x: event.clientX, y: event.clientY, cx: camera.x, cy: camera.y };
    stage.setPointerCapture(event.pointerId);
  });
  stage.addEventListener("pointermove", (event) => {
    if (edit) {
      const dx = (event.clientX - edit.x) / (width * camera.scale), dy = (event.clientY - edit.y) / (height * camera.scale);
      let { x, y, w, h } = edit.start;
      const min = 0.01;
      if (edit.handle === "move") { x += dx; y += dy; }
      if (edit.handle.includes("w")) { x += dx; w -= dx; }
      if (edit.handle.includes("e")) w += dx;
      if (edit.handle.includes("n")) { y += dy; h -= dy; }
      if (edit.handle.includes("s")) h += dy;
      w = Math.max(w, min); h = Math.max(h, min);
      x = Math.min(Math.max(x, 0), 1 - w); y = Math.min(Math.max(y, 0), 1 - h);
      const manual = data.manual ? [...data.manual] : data.spec.parts.map(() => null);
      manual[selected] = { x, y, w: Math.min(w, 1), h: Math.min(h, 1) };
      data.manual = manual;
      drawOverlay();
      place(false);
      return;
    }
    if (!drag) return;
    camera = { ...camera, x: drag.cx + event.clientX - drag.x, y: drag.cy + event.clientY - drag.y };
    apply(false);
  });
  stage.addEventListener("pointerup", () => {
    drag = null;
    if (!edit) return;
    edit = null;
    // Kept by the app, with the chat; the transcript's figure follows.
    if (data.manual) post({ type: "figureBoxes", id: data.spec.id, manual: data.manual });
    draw();
  });
  root.addEventListener("click", (event) => {
    const target = event.target as HTMLElement;
    const chip = target.closest<HTMLElement>("[data-part], [data-figure-part]");
    if (chip) { show(Number(chip.dataset.part ?? chip.dataset.figurePart)); return; }
    if (target.closest("[data-reset]") && data.manual) {
      const manual = [...data.manual];
      manual[selected] = null;
      data.manual = manual;
      post({ type: "figureBoxes", id: data.spec.id, manual });
      draw();
      place(true);
      return;
    }
    const step = target.closest<HTMLElement>("[data-step]");
    if (step) { show(selected + Number(step.dataset.step)); return; }
    if (target.closest(".fc-whole")) { whole(); return; }
    const cite = target.closest<HTMLElement>("a.cite");
    if (cite) {
      event.preventDefault();
      post({ type: "cite", itemId: cite.dataset.item || data.itemId, label: cite.dataset.label || null, page: Number(cite.dataset.page), quote: cite.dataset.quote || null });
    }
  });
  const onKey = (event: KeyboardEvent) => {
    // ← → go from part to part (from the whole figure: the first, or the last); ↑ ↓ scroll the explanation.
    const last = data.spec.parts.length - 1;
    if (event.key === "ArrowRight") { show(selected < 0 ? 0 : Math.min(selected + 1, last)); event.preventDefault(); }
    else if (event.key === "ArrowLeft") { show(selected < 0 ? last : Math.max(selected - 1, 0)); event.preventDefault(); }
    else if (event.key === "0") whole();
    else if (event.key === "Escape") post({ type: "figureClose" });
  };
  window.addEventListener("keydown", onKey);
  const resize = new ResizeObserver(() => (selected >= 0 ? show(selected, false) : whole(false)));
  resize.observe(root);

  whole(false);
  if (start >= 0) requestAnimationFrame(() => show(start));
  return {
    show,
    destroy() {
      window.removeEventListener("keydown", onKey);
      resize.disconnect();
      root.innerHTML = "";
    },
  };
}
