// A figure tour on a canvas of its own (CHAT-20): the figure large, the camera gliding from part to part, the rest of
// the figure dimmed, and the part's explanation in a card beside it with a line to it. ← → go from part to part,
// the wheel zooms, a drag moves the figure, 0 shows it whole, Esc closes.
import { makeRenderer, escapeHTML } from "./markdown";
import { circled, figureOverlay, partRect, type FigureData } from "./figure";
import type { Labels, Outgoing, Paper } from "./types";

export interface FigureCanvas { show(index: number): void; destroy(): void }

export function mountFigureCanvas(root: HTMLElement, data: FigureData, labels: Labels, papers: Paper[], post: (message: Outgoing) => void,
                                  start = 0): FigureCanvas {
  const md = makeRenderer(() => papers, () => labels.page);
  const width = data.result?.width ?? 1000, height = data.result?.height ?? 600;
  root.classList.add("folio-chat", "folio-figure-canvas");
  root.innerHTML =
    `<div class="fc-stage"><div class="fc-world"><img src="${escapeHTML(data.result?.src ?? "")}" alt="" draggable="false">` +
    `<div class="fc-overlay"></div></div></div>` +
    `<svg class="fc-dim" aria-hidden="true"><defs><mask id="fc-hole"><rect width="100%" height="100%" fill="white"/><rect class="fc-hole" rx="10" fill="black"/></mask></defs>` +
    `<rect width="100%" height="100%" mask="url(#fc-hole)"/><path class="fc-leader"/></svg>` +
    `<div class="fc-card"></div>` +
    `<div class="fc-bar"><span class="fc-title">${escapeHTML([data.spec.figure, labels.page.replace("%@", String(data.spec.page))].filter(Boolean).join(" · "))}</span>` +
    `<span class="fc-chips">${data.spec.parts.map((p, i) => `<button type="button" data-part="${i}" title="${escapeHTML(p.name)}">${circled(i + 1)} <span>${escapeHTML(p.name)}</span></button>`).join("")}</span>` +
    `<button type="button" class="fc-whole" title="0">${escapeHTML(labels.figureWhole)}</button></div>`;
  const stage = root.querySelector<HTMLElement>(".fc-stage")!;
  const world = root.querySelector<HTMLElement>(".fc-world")!;
  const overlay = root.querySelector<HTMLElement>(".fc-overlay")!;
  const card = root.querySelector<HTMLElement>(".fc-card")!;
  const hole = root.querySelector<SVGRectElement>(".fc-hole")!;
  const dim = root.querySelector<SVGSVGElement>(".fc-dim")!;
  const leader = root.querySelector<SVGPathElement>(".fc-leader")!;
  world.style.width = `${width}px`;
  world.style.height = `${height}px`;

  let selected = -1;
  let camera = { scale: 1, x: 0, y: 0 };
  const cardWidth = () => Math.min(380, root.clientWidth * 0.36);

  function apply(animated: boolean) {
    world.style.transition = animated ? "transform 0.55s cubic-bezier(0.22, 1, 0.36, 1)" : "none";
    world.style.transform = `translate(${camera.x}px, ${camera.y}px) scale(${camera.scale})`;
    place(animated);
  }

  /** The whole figure in view. */
  function whole(animated = true) {
    const w = root.clientWidth, h = root.clientHeight - 56;
    const scale = Math.min(w * 0.92 / width, h * 0.92 / height);
    camera = { scale, x: (w - width * scale) / 2, y: (h - height * scale) / 2 };
    selected = -1;
    draw();
    apply(animated);
  }

  /** Part `index` framed beside room for its card. */
  function show(index: number) {
    if (index < 0 || index >= data.spec.parts.length) return;
    selected = index;
    const r = partRect(data, index);
    const w = root.clientWidth, h = root.clientHeight - 56, room = w - cardWidth() - 72;
    if (r) {
      const bw = r.w * width, bh = r.h * height;
      // The part large enough to read, with its surroundings: never smaller than the whole figure fits.
      const fit = Math.min(w * 0.92 / width, h * 0.92 / height);
      const scale = Math.max(fit, Math.min(room * 0.55 / bw, h * 0.6 / bh, 3.2));
      const cx = (r.x + r.w / 2) * width * scale, cy = (r.y + r.h / 2) * height * scale;
      camera = { scale, x: room * 0.5 + 24 - cx, y: h / 2 - cy };
    }
    draw();
    apply(true);
  }

  function draw() {
    overlay.innerHTML = figureOverlay(data, selected);
    root.querySelectorAll<HTMLElement>(".fc-chips button").forEach((b, i) => b.classList.toggle("on", i === selected));
    const part = data.spec.parts[selected];
    if (!part) { card.hidden = true; return; }
    card.hidden = false;
    const explanation = data.explanations[selected];
    card.innerHTML = `<div class="fc-card-head"><span class="n">${circled(selected + 1)}</span><b>${escapeHTML(part.name)}</b></div>` +
      (explanation ? `<div class="fc-card-body markdown">${md.render(explanation)}</div>` : "") +
      `<div class="fc-card-foot"><button type="button" data-step="-1" ${selected === 0 ? "disabled" : ""}>‹</button>` +
      `<span>${selected + 1} / ${data.spec.parts.length}</span><button type="button" data-step="1" ${selected >= data.spec.parts.length - 1 ? "disabled" : ""}>›</button></div>`;
    card.style.width = `${cardWidth()}px`;
  }

  /** The card beside the part, the dimmed rest, and the line between them, where the camera puts the part. */
  function place(animated: boolean) {
    const r = selected >= 0 ? partRect(data, selected) : null;
    dim.classList.toggle("on", !!r);
    if (!r) { leader.setAttribute("d", ""); return; }
    const box = {
      x: camera.x + r.x * width * camera.scale, y: camera.y + r.y * height * camera.scale,
      w: r.w * width * camera.scale, h: r.h * height * camera.scale,
    };
    for (const [name, value] of [["x", box.x - 6], ["y", box.y - 6], ["width", box.w + 12], ["height", box.h + 12]] as const) hole.setAttribute(name, String(value));
    hole.style.transition = dim.style.transition = animated ? "all 0.55s cubic-bezier(0.22, 1, 0.36, 1)" : "none";
    const w = root.clientWidth, h = root.clientHeight - 56;
    const cw = cardWidth(), ch = Math.min(card.offsetHeight || 240, h - 32);
    let left = box.x + box.w + 40;
    if (left + cw > w - 16) left = Math.max(16, box.x - cw - 40);
    const top = Math.min(Math.max(16, box.y + box.h / 2 - ch / 2), h - ch - 16);
    card.style.transition = animated ? "left 0.55s cubic-bezier(0.22, 1, 0.36, 1), top 0.55s cubic-bezier(0.22, 1, 0.36, 1)" : "none";
    card.style.left = `${left}px`;
    card.style.top = `${top}px`;
    // From the side of the box that faces the card to the card's edge, a gentle curve.
    const fromRight = left > box.x;
    const x1 = fromRight ? box.x + box.w + 6 : box.x - 6, y1 = box.y + box.h / 2;
    const x2 = fromRight ? left : left + cw, y2 = top + Math.min(ch, 120) / 2;
    const mid = (x1 + x2) / 2;
    leader.setAttribute("d", `M${x1},${y1} C${mid},${y1} ${mid},${y2} ${x2},${y2}`);
  }

  // The figure under the pointer: the wheel zooms about it, a drag moves it.
  stage.addEventListener("wheel", (event) => {
    event.preventDefault();
    const factor = Math.exp(-event.deltaY * (event.ctrlKey ? 0.01 : 0.002));
    const scale = Math.min(Math.max(camera.scale * factor, 0.1), 8);
    const rect = root.getBoundingClientRect();
    const px = event.clientX - rect.left, py = event.clientY - rect.top;
    camera = { scale, x: px - (px - camera.x) * (scale / camera.scale), y: py - (py - camera.y) * (scale / camera.scale) };
    apply(false);
  }, { passive: false });
  let drag: { x: number; y: number; cx: number; cy: number } | null = null;
  stage.addEventListener("pointerdown", (event) => {
    const part = (event.target as Element).closest?.("g.part, [data-figure-part]") as HTMLElement | null;
    if (part) { show(part.dataset.figurePart !== undefined ? Number(part.dataset.figurePart) : Number(part.dataset.n) - 1); return; }
    drag = { x: event.clientX, y: event.clientY, cx: camera.x, cy: camera.y };
    stage.setPointerCapture(event.pointerId);
  });
  stage.addEventListener("pointermove", (event) => {
    if (!drag) return;
    camera = { ...camera, x: drag.cx + event.clientX - drag.x, y: drag.cy + event.clientY - drag.y };
    apply(false);
  });
  stage.addEventListener("pointerup", () => { drag = null; });
  root.addEventListener("click", (event) => {
    const target = event.target as HTMLElement;
    const chip = target.closest<HTMLElement>("[data-part], [data-figure-part]");
    if (chip) { show(Number(chip.dataset.part ?? chip.dataset.figurePart)); return; }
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
    if (event.key === "ArrowRight" || event.key === "ArrowDown") { show(Math.min(selected + 1, data.spec.parts.length - 1)); event.preventDefault(); }
    else if (event.key === "ArrowLeft" || event.key === "ArrowUp") { show(Math.max(selected - 1, 0)); event.preventDefault(); }
    else if (event.key === "0") whole();
    else if (event.key === "Escape") post({ type: "figureClose" });
  };
  window.addEventListener("keydown", onKey);
  const resize = new ResizeObserver(() => (selected >= 0 ? show(selected) : whole(false)));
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
