import { forceCollide, forceLink, forceManyBody, forceSimulation, forceX, forceY, type Simulation, type SimulationLinkDatum, type SimulationNodeDatum } from "d3-force";
import "./graph.css";
import { circles, neighbours, rings, selectView, shortLabel, sideOf, subgroups, type GraphData, type GraphEdge, type GraphNode, type GraphScope, type LinkSide, type ViewOptions } from "./view.ts";

export type { GraphData, GraphEdge, GraphGroup, GraphNode, GraphScope, ViewOptions } from "./view.ts";

export interface GraphLabels {
  open: string; center: string; reveal: string; close: string; noFile: string; find: string;
  empty: string; emptyDetail: string; emptyPaper: string; emptyPaperDetail: string;
  references: string; citedBy: string; related: string;
  /** What the circles around a paper are, from the inmost: linked to it, one paper between, two between. */
  circles: string[];
  /** The key: what the paper in the middle cites and what cites it, the same of a paper chosen, and which way arrows point. */
  thisCites: string; citesThis: string; chosenCites: string; citesChosen: string; arrows: string;
  /** With %d for the number. */
  count: string;
}
export const defaultLabels: GraphLabels = {
  open: "Open", center: "Center on It", reveal: "Show in Library", close: "Close", noFile: "No PDF", find: "Find References and Related Papers…",
  empty: "No Linked Papers Yet", emptyDetail: "Papers that cite each other or are linked appear here.",
  emptyPaper: "Not Linked to Any Paper Yet", emptyPaperDetail: "Add its references or related papers to see them around it.",
  references: "References", citedBy: "Cited by", related: "Related", circles: ["Direct", "2nd Degree", "3rd Degree"],
  thisCites: "Cited by This Paper", citesThis: "Cites This Paper", chosenCites: "Cited by the Selected Paper", citesChosen: "Cites the Selected Paper",
  arrows: "Arrows point from the citing paper to the cited one", count: "%d papers",
};

/** What the graph asks of the app, or tells it. `menu`: a right click on a paper, at a point of the page. */
export type GraphMessage =
  | { type: "open" | "reveal" | "find"; id: string }
  | { type: "scope"; scope: GraphScope }
  | { type: "menu"; id: string; x: number; y: number }
  | { type: "select"; id: string | null }
  | { type: "shown"; count: number };

/** The graph. Its controls (scope, levels, what is shown, search) are the app's own, in the window's toolbar. */
export interface PaperGraphView {
  setData(data: GraphData): void;
  /** `data`: the papers, if they are new as well. */
  setScope(scope: GraphScope, data?: GraphData): void;
  setOptions(options: Partial<ViewOptions>): void;
  /** Lights the papers that match; empty: all. */
  search(text: string): void;
  /** Goes to the next paper found. */
  next(): void;
  fit(): void;
  zoom(by: number): void;
  /** What is going on ("filling in citations…"); null when nothing is. */
  setStatus(text: string | null, busy?: boolean): void;
  destroy(): void;
}

interface Dot extends SimulationNodeDatum {
  id: string; paper: GraphNode; radius: number; label: string;
  /** Eased from frame to frame: how much of it is there, lit, named, and how far it has grown under the pointer. */
  there: number; lit: number; named: number; grown: number;
  /** Where its name stands (0 below, 1 above, 2 right, 3 left), kept while there is room. */
  side: number;
  home?: { x: number; y: number };
}
interface Line extends SimulationLinkDatum<Dot> { edge: GraphEdge; /** Eased: how much it belongs to the paper looked at. */ near: number; tone: LinkSide }
type Box = { left: number; right: number; top: number; bottom: number };

const MIN_ZOOM = 0.1, MAX_ZOOM = 3.5;

/** A value that follows its goal like something with weight, without overshooting; it can be sent elsewhere at any moment. */
class Spring {
  speed = 0;
  goal: number;
  value: number;
  constructor(value: number) { this.value = this.goal = value; }
  set(value: number) { this.value = this.goal = value; this.speed = 0; }
  step(seconds: number, response = 0.42) {
    const pull = (2 * Math.PI) / response;
    for (let left = seconds; left > 0; left -= 0.008) {
      const dt = Math.min(left, 0.008);
      this.speed += (-pull * pull * (this.value - this.goal) - 2 * pull * this.speed) * dt;
      this.value += this.speed * dt;
    }
  }
  rests(near: number) { return Math.abs(this.value - this.goal) < near && Math.abs(this.speed) < near * 8; }
}

/** Draws the graph into `root`. `wheel`: what turning the wheel does (pinching always zooms). */
export function mountPaperGraph(root: HTMLElement, given: Partial<GraphLabels>, post: (message: GraphMessage) => void, settings: { wheel?: "pan" | "zoom" } = {}): PaperGraphView {
  const labels = { ...defaultLabels, ...given };
  const still = matchMedia("(prefers-reduced-motion: reduce)").matches;
  let data: GraphData = { nodes: [], edges: [], groups: [] };
  let scope: GraphScope = { kind: "library" };
  const options: ViewOptions = { levels: 1, auto: true, related: true, unlinked: false };
  let dots: Dot[] = [], lines: Line[] = [];
  let around: { radius: number; angles: number[]; angle: number; text: string; there: number; named: number }[] = [];
  let byId = new Map<string, Dot>(), near = new Map<string, Set<string>>();
  const placed = new Map<string, { x: number; y: number }>();
  let selected: string | null = null, hovered: string | null = null, pressed: string | null = null, found: Set<string> | null = null;
  let words: string[] = [];
  /** One kind of link of the paper looked at, while its name in the card or the key is pointed at. */
  let only: LinkSide | null = null;
  const camera = { x: new Spring(0), y: new Spring(0), zoom: new Spring(0) };   // (zoom: its logarithm)
  /** Until the user moves the view it keeps to the whole graph. */
  let fitting = true;
  let frame = 0, last = 0, alive = true, drawnOnce = false;

  // MARK: The page

  root.classList.add("pg");
  root.replaceChildren();
  root.tabIndex = 0;
  const element = <K extends keyof HTMLElementTagNameMap>(tag: K, name: string, parent: HTMLElement, text?: string) => {
    const made = document.createElement(tag);
    if (name) made.className = name;
    if (text !== undefined) made.textContent = text;
    if (made instanceof HTMLButtonElement) made.type = "button";
    parent.append(made);
    return made;
  };
  const canvas = element("canvas", "pg-canvas", root);
  canvas.setAttribute("role", "img");
  const context = canvas.getContext("2d")!;
  const empty = element("div", "pg-empty", root);
  const corner = element("div", "pg-corner", root);
  const status = element("div", "pg-status", corner);
  status.setAttribute("role", "status");
  status.hidden = true;
  const key = element("div", "pg-key", corner);
  const tip = element("div", "pg-tip", root);
  const card = element("div", "pg-card", root);
  card.setAttribute("role", "group");
  card.inert = true;

  let palette = { text: "", soft: "", line: "", dot: "", accent: "", reference: "", cited: "", related: "", font: "" };
  let tints = new Map<string, string>();
  function readColors() {
    const style = getComputedStyle(root), color = (name: string) => style.getPropertyValue("--pg-" + name).trim();
    palette = {
      text: color("text"), soft: color("soft"), line: color("line"), dot: color("dot"), accent: color("accent"),
      reference: color("reference"), cited: color("cited"), related: color("related"), font: style.fontFamily,
    };
    run();
  }

  // MARK: What is shown

  function apply(next: GraphScope) {
    scope = next;
    selected = hovered = only = null;
    post({ type: "scope", scope });
    rebuild(true);
  }

  const simulation: Simulation<Dot, Line> = forceSimulation<Dot, Line>().stop().alphaDecay(0.03);

  function forces() {
    if (scope.kind === "paper") {
      // Each paper is drawn to its place on the rings.
      simulation.force("charge", null).force("link", null)
        .force("collide", forceCollide<Dot>((dot) => dot.radius + 6).strength(0.4))
        .force("x", forceX<Dot>((dot) => dot.home?.x ?? 0).strength(0.22)).force("y", forceY<Dot>((dot) => dot.home?.y ?? 0).strength(0.22));
      return;
    }
    // Wider than high, as the window is.
    const wide = Math.min(Math.max(Math.sqrt((root.clientWidth || 3) / (root.clientHeight || 2)), 1), 1.5);
    simulation
      .force("charge", forceManyBody<Dot>().strength((dot) => -300 - dot.radius * 26).distanceMax(300))
      .force("collide", forceCollide<Dot>((dot) => dot.radius + 18).iterations(2))
      .force("link", forceLink<Dot, Line>(lines).distance((line) => 84 + (line.source as Dot).radius + (line.target as Dot).radius)
        .strength((line) => 0.75 / Math.min(near.get(line.edge.from)?.size ?? 1, near.get(line.edge.to)?.size ?? 1)))
      .force("x", forceX<Dot>(0).strength(0.075 / wide)).force("y", forceY<Dot>(0).strength(0.075 * wide));
  }

  function rebuild(refit: boolean) {
    if (scope.kind !== "library") {
      const { id } = scope;
      if (!(scope.kind === "group" ? data.groups : data.nodes).some((one) => one.id === id)) { scope = { kind: "library" }; post({ type: "scope", scope }); }
    }
    const view = selectView(data, scope, options);
    const middle = scope.kind === "paper" ? scope.id : null, homes = middle ? rings(view, middle) : null;
    const drawn = around;
    around = homes ? circles(homes).map((circle, index) => ({ ...circle, angle: circle.angles[0], text: labels.circles[index] ?? "", there: drawn[index]?.there ?? 0, named: 0 })) : [];
    near = neighbours(view.edges);
    const before = byId, beforeLines = new Map(lines.map((line) => [line.edge.from + line.edge.kind + line.edge.to, line]));
    dots = view.nodes.map((node, index) => {
      const old = before.get(node.id), at = placed.get(node.id), links = near.get(node.id)?.size ?? 0, home = homes?.get(node.id);
      // A new one starts beside a paper it is linked to, else on a spiral around the middle.
      const beside = at ? undefined : [...(near.get(node.id) ?? [])].map((id) => placed.get(id)).find(Boolean);
      const angle = index * 2.4, far = 22 * Math.sqrt(index);
      const start = at ?? (beside ? { x: beside.x + Math.cos(angle) * 40, y: beside.y + Math.sin(angle) * 40 } : home ?? { x: Math.cos(angle) * far, y: Math.sin(angle) * far });
      return {
        id: node.id, paper: node, label: shortLabel(node), radius: node.id === middle ? 17 : Math.min(5.5 + Math.sqrt(links) * 1.9, 17), home,
        x: start.x, y: start.y, there: old?.there ?? 0, lit: old?.lit ?? 1, named: old?.named ?? 0, grown: old?.grown ?? 0, side: refit ? 0 : old?.side ?? 0,
      };
    });
    byId = new Map(dots.map((dot) => [dot.id, dot]));
    lines = view.edges.map((edge) => ({ edge, source: byId.get(edge.from)!, target: byId.get(edge.to)!, near: beforeLines.get(edge.from + edge.kind + edge.to)?.near ?? 0, tone: "reference" }));
    tints = new Map(data.groups.filter((group) => group.color).map((group) => [group.id, group.color!]));
    simulation.nodes(dots);
    forces();
    simulation.alpha(1);
    // What was on screen moves to its new place in sight; what is seen for the first time is there already.
    const known = dots.length > 0 && dots.filter((dot) => before.has(dot.id)).length > dots.length / 2;
    const until = performance.now() + (still ? 1500 : 260), stop = still ? 0.002 : known ? 1 : 0.03;
    for (let tick = 0; tick < 300 && performance.now() < until && simulation.alpha() > stop; tick++) simulation.tick();
    if (still) simulation.alpha(0);
    remember();
    if (selected && !byId.has(selected)) selected = null;
    if (hovered && !byId.has(hovered)) hovered = null;
    if (refit) fitting = true;
    if (fitting) { aim(); if (!known || still) arrive(); }
    seek();
    showEmpty(view.edges.length === 0 && (scope.kind === "paper" || dots.length === 0));
    canvas.setAttribute("aria-label", labels.count.replace("%d", String(dots.length)));
    post({ type: "shown", count: dots.length });
    showCard();
    showKey();
    run();
  }

  function remember() { for (const dot of dots) placed.set(dot.id, { x: dot.x ?? 0, y: dot.y ?? 0 }); }

  function showEmpty(shown: boolean) {
    empty.hidden = !shown;
    empty.replaceChildren();
    if (!shown) return;
    const alone = scope.kind === "paper";
    empty.classList.toggle("alone", alone);
    if (!alone) empty.insertAdjacentHTML("beforeend", `<svg width="44" height="44" viewBox="0 0 44 44" fill="none" stroke="currentColor" stroke-width="1.8"><path d="M18.6 15.6 12.4 27M25.4 15.6 31.6 27M15.5 32h13" stroke-linecap="round" stroke-dasharray=".1 4"/><circle cx="22" cy="11" r="5"/><circle cx="10" cy="32" r="5"/><circle cx="34" cy="32" r="5"/></svg>`);
    element("div", "pg-empty-title", empty, alone ? labels.emptyPaper : labels.empty);
    element("div", "", empty, alone ? labels.emptyPaperDetail : labels.emptyDetail);
    if (scope.kind === "paper") {
      const { id } = scope;
      element("button", "pg-button", empty, labels.find).onclick = () => post({ type: "find", id });
    }
  }

  function seek() {
    found = words.length ? new Set(dots.filter(({ paper: p }) => {
      const text = `${p.title} ${p.authors} ${p.year ?? ""} ${p.venue}`.toLowerCase();
      return words.every((word) => text.includes(word));
    }).map((dot) => dot.id)) : null;
  }

  // MARK: The view

  /** Aims at the whole graph. */
  function aim() {
    const width = root.clientWidth, height = root.clientHeight;
    if (!dots.length || !width) return;
    const at = (dot: Dot) => (scope.kind === "paper" && dot.home) || { x: dot.x ?? 0, y: dot.y ?? 0 };
    const xs = dots.map((dot) => at(dot).x), ys = dots.map((dot) => at(dot).y);
    // The circles whole.
    for (const { radius } of around) { xs.push(-radius, radius); ys.push(-radius, radius); }
    const beside = scope.kind === "paper" ? 100 : 64, left = min(xs) - beside, right = max(xs) + beside, top = min(ys) - 40, bottom = max(ys) + 52;
    const zoom = Math.max(Math.min(width / (right - left), height / (bottom - top), 1.45), MIN_ZOOM);
    camera.x.goal = (left + right) / 2;
    camera.y.goal = (top + bottom) / 2;
    camera.zoom.goal = Math.log(zoom);
  }
  function arrive() { for (const spring of [camera.x, camera.y, camera.zoom]) spring.set(spring.goal); }
  function look(x: number, y: number, zoom: number) {
    fitting = false;
    camera.x.goal = x;
    camera.y.goal = y;
    camera.zoom.goal = Math.log(Math.min(Math.max(zoom, MIN_ZOOM), MAX_ZOOM));
    if (still) arrive();
    run();
  }
  const scale = () => Math.exp(camera.zoom.value);

  function run() { if (!frame && alive) frame = requestAnimationFrame(step); }

  function step(now: number) {
    frame = 0;
    const seconds = Math.min(Math.max((now - last) / 1000, 0.001), 0.034);
    last = now;
    const moving = simulation.alpha() > 0.004;
    if (moving) { simulation.tick(); remember(); }
    if (fitting) aim();
    if (still) arrive();
    const travels = !(camera.x.rests(0.05 / scale()) && camera.y.rests(0.05 / scale()) && camera.zoom.rests(0.0005));
    if (travels) for (const spring of [camera.x, camera.y, camera.zoom]) spring.step(seconds);
    else arrive();
    const eases = draw(seconds);
    if (moving || travels || eases) run(); else last = 0;
  }

  const screen = (x: number, y: number) => ({ x: (x - camera.x.value) * scale() + root.clientWidth / 2, y: (y - camera.y.value) * scale() + root.clientHeight / 2 });
  const world = (x: number, y: number) => ({ x: (x - root.clientWidth / 2) / scale() + camera.x.value, y: (y - root.clientHeight / 2) / scale() + camera.y.value });

  /** Draws a frame; whether anything is still changing. */
  function draw(seconds: number): boolean {
    const width = root.clientWidth, height = root.clientHeight, dense = devicePixelRatio || 1;
    if (!width || !height) return false;
    if (canvas.width !== Math.round(width * dense) || canvas.height !== Math.round(height * dense)) {
      canvas.width = Math.round(width * dense);
      canvas.height = Math.round(height * dense);
    }
    context.setTransform(dense, 0, 0, dense, 0, 0);
    context.clearRect(0, 0, width, height);
    let changes = false;
    const ease = (value: number, goal: number, time = 0.07) => {
      if (Math.abs(goal - value) < 0.01 || still) return goal;
      changes = true;
      return value + (goal - value) * (1 - Math.exp(-seconds / time));
    };
    const zoom = scale(), middle = scope.kind === "paper" ? scope.id : null;
    // The paper in the middle is what the picture is about: its links have their colours without one being chosen.
    const chosen = hovered ?? selected, about = chosen ?? (found ? null : middle);
    const kept = only && about ? new Set([about, ...lines.filter(({ edge }) => (edge.from === about || edge.to === about) && sideOf(edge, about) === only).map(({ edge }) => (edge.from === about ? edge.to : edge.from))]) : null;
    const lit = (id: string) => kept ? kept.has(id) : found && !hovered ? found.has(id) : !chosen || id === chosen || (near.get(chosen)?.has(id) ?? false);

    // The circles around the paper in the middle.
    for (const circle of around) {
      const at = screen(0, 0);
      circle.there = ease(circle.there, 1, 0.15);
      context.globalAlpha = circle.there * 0.4;
      context.strokeStyle = palette.line;
      context.lineWidth = 1;
      context.beginPath();
      context.arc(at.x, at.y, circle.radius * zoom, 0, Math.PI * 2);
      context.stroke();
    }

    // The links: hairlines in slight arcs. Those of the paper looked at have the colour of what they say.
    const thin = Math.min(Math.max(zoom, 0.6), 1.25), crowd = Math.min(1, Math.sqrt(300 / lines.length));
    for (const pass of [0, 1]) for (const line of lines) {
      const { edge } = line, a = line.source as Dot, b = line.target as Dot;
      const mine = !!about && (edge.from === about || edge.to === about) && (!only || sideOf(edge, about) === only);
      if (pass === 0) { line.near = ease(line.near, mine ? 1 : 0); if (mine) line.tone = sideOf(edge, about!); }
      if ((line.near > 0.02 ? 1 : 0) !== pass) continue;
      const from = screen(a.x!, a.y!), to = screen(b.x!, b.y!);
      if (Math.max(from.x, to.x) < -40 || Math.min(from.x, to.x) > width + 40 || Math.max(from.y, to.y) < -40 || Math.min(from.y, to.y) > height + 40) continue;
      // Around a paper the others' links lean towards the middle (and a related one that is cited too has a line beside the other); elsewhere each bows a little to its left.
      let bend: { x: number; y: number };
      if (middle) {
        const center = screen(0, 0), spoke = edge.from === middle || edge.to === middle, pull = spoke ? 0 : 0.42, aside = spoke && edge.kind === "related" ? 0.12 : 0;
        bend = { x: (from.x + to.x) / 2 + (center.x - (from.x + to.x) / 2) * pull + (to.y - from.y) * aside, y: (from.y + to.y) / 2 + (center.y - (from.y + to.y) / 2) * pull - (to.x - from.x) * aside };
      } else bend = { x: (from.x + to.x) / 2 + (to.y - from.y) * 0.09, y: (from.y + to.y) / 2 - (to.x - from.x) * 0.09 };
      const length = Math.hypot(to.x - bend.x, to.y - bend.y) || 1, ux = (to.x - bend.x) / length, uy = (to.y - bend.y) / length;
      const stop = b.radius * zoom * (1 + b.grown * 0.12) + 3, end = { x: to.x - ux * stop, y: to.y - uy * stop };
      const there = Math.min(a.there, b.there), quiet = (middle ? 0.34 : (edge.auto ? 0.55 : 0.85) * crowd) * Math.min(a.lit, b.lit);
      const path = () => { context.beginPath(); context.moveTo(from.x, from.y); context.quadraticCurveTo(bend.x, bend.y, end.x, end.y); context.stroke(); };
      /** The arrow, at the paper cited. */
      const head = (size: number) => {
        if (Math.hypot(to.x - from.x, to.y - from.y) <= stop + 14) return;
        context.beginPath();
        context.moveTo(end.x + ux * 1.5, end.y + uy * 1.5);
        context.lineTo(end.x - ux * size - uy * size * 0.52, end.y - uy * size + ux * size * 0.52);
        context.lineTo(end.x - ux * size + uy * size * 0.52, end.y - uy * size - ux * size * 0.52);
        context.fill();
      };
      context.setLineDash(edge.kind === "related" ? [0.1, 4.5] : []);
      context.lineCap = "round";
      if (line.near < 1) {
        context.globalAlpha = quiet * there * (1 - line.near);
        context.strokeStyle = palette.line;
        context.lineWidth = (edge.kind === "related" ? 1.7 : 1) * thin;
        path();
        // In a library that is not crowded each says which way it goes.
        if (!middle && edge.kind === "reference" && lines.length <= 300 && zoom > 0.6) { context.fillStyle = palette.line; head(4.5 * thin); }
      }
      if (line.near > 0) {
        context.globalAlpha = line.near * there * (chosen || only ? 0.95 : 0.62);
        context.strokeStyle = context.fillStyle = palette[line.tone];
        context.lineWidth = (edge.kind === "related" ? 2.1 : 1.4) * thin;
        path();
        if (edge.kind === "reference" && zoom > 0.4) head(5.5 * thin);
      }
    }
    context.setLineDash([]);

    // The papers.
    const boxes = new Map<string, Box[]>();
    const cells = (box: Box, visit: (cell: string) => boolean | void) => {
      for (let x = Math.floor(box.left / 80); x <= Math.floor(box.right / 80); x++) for (let y = Math.floor(box.top / 80); y <= Math.floor(box.bottom / 80); y++) if (visit(x + "," + y)) return true;
      return false;
    };
    const take = (box: Box) => { cells(box, (cell) => { const list = boxes.get(cell); if (list) list.push(box); else boxes.set(cell, [box]); }); };
    const free = (box: Box) => !cells(box, (cell) => boxes.get(cell)?.some((other) => box.left < other.right && box.right > other.left && box.top < other.bottom && box.bottom > other.top));
    const names: { dot: Dot; x: number; y: number; radius: number; strong: boolean; wanted: number }[] = [];
    for (const dot of dots) {
      dot.there = ease(dot.there, 1, 0.12);
      dot.lit = ease(dot.lit, lit(dot.id) ? 1 : 0.2);
      dot.grown = ease(dot.grown, dot.id === pressed ? -0.4 : dot.id === hovered ? 1 : 0, 0.05);
      const at = screen(dot.x!, dot.y!), radius = Math.max(dot.radius * zoom * (0.6 + 0.4 * dot.there) * (1 + dot.grown * 0.12), 2.5);
      if (at.x < -120 || at.x > width + 120 || at.y < -60 || at.y > height + 60) { dot.named = 0; continue; }
      const circle = (more = 0) => { context.beginPath(); context.arc(at.x, at.y, radius + more, 0, Math.PI * 2); };
      const tint = dot.id === middle ? palette.accent : dot.paper.groups.map((id) => tints.get(id)).find(Boolean) ?? palette.dot;
      // Nothing shows through a paper, faded or without a PDF; the ground stays what is behind the page.
      context.globalCompositeOperation = "destination-out";
      context.globalAlpha = dot.there;
      context.fillStyle = "#000";
      circle(1.5);
      context.fill();
      context.globalCompositeOperation = "source-over";
      context.globalAlpha = dot.lit * dot.there * (dot.paper.hasFile ? 1 : dot.id === middle ? 0.34 : 0.16);
      context.fillStyle = tint;
      circle();
      context.fill();
      if (dot.paper.hasFile) {
        // Lit a little from above.
        const light = context.createLinearGradient(0, at.y - radius, 0, at.y + radius);
        light.addColorStop(0, "rgba(255,255,255,.2)");
        light.addColorStop(1, "rgba(255,255,255,0)");
        context.fillStyle = light;
        context.fill();
      } else {
        context.globalAlpha = dot.lit * dot.there * 0.85;
        context.lineWidth = 1.3;
        context.strokeStyle = tint;
        circle(-0.65);
        context.stroke();
      }
      if (dot.id === selected || dot.id === middle) {
        context.globalAlpha = dot.id === selected ? 1 : 0.3 * dot.lit;
        context.lineWidth = 2;
        context.strokeStyle = palette.accent;
        circle(4);
        context.stroke();
      }
      take({ left: at.x - radius - 1, right: at.x + radius + 1, top: at.y - radius - 1, bottom: at.y + radius + 1 });
      const strong = dot.id === hovered || dot.id === selected || dot.id === middle;
      const wanted = strong || ((found || chosen || kept) && lit(dot.id)) ? 1 : !lit(dot.id) ? 0 : Math.min(Math.max((zoom * (0.7 + dot.radius / 15) - 0.72) / 0.2, 0), 1);
      names.push({ dot, x: at.x, y: at.y, radius, strong, wanted });
    }

    // Their names, each where there is room for it: those that matter first, then the most linked.
    context.textBaseline = "middle";
    context.lineJoin = "round";
    names.sort((a, b) => Number(b.strong) - Number(a.strong) || b.dot.radius - a.dot.radius || (a.dot.id < b.dot.id ? -1 : 1));
    for (const { dot, x, y, radius, strong, wanted } of names) {
      if (wanted <= 0 && dot.named <= 0) continue;
      context.font = `${strong ? 600 : 400} ${strong ? 12.5 : 11.5}px ${palette.font}`;
      const wide = context.measureText(dot.label).width, gap = radius + (dot.id === selected || dot.id === middle ? 9 : 5);
      const spots: Box[] = [
        { left: x - wide / 2, right: x + wide / 2, top: y + gap, bottom: y + gap + 14 },
        { left: x - wide / 2, right: x + wide / 2, top: y - gap - 14, bottom: y - gap },
        { left: x + gap, right: x + gap + wide, top: y - 7, bottom: y + 7 },
        { left: x - gap - wide, right: x - gap, top: y - 7, bottom: y + 7 },
      ];
      // Around a paper: away from the middle, where the lines are.
      const away = !dot.home || dot.id === middle ? dot.side : Math.abs(dot.home.y) > Math.abs(dot.home.x) * 1.6 ? (dot.home.y < 0 ? 1 : 0) : dot.home.x > 0 ? 2 : 3;
      const side = [away, dot.side, 0, 1, 2, 3].find((one) => free(spots[one]));
      const spot = spots[side ?? dot.side], shown = wanted > 0 && (side !== undefined || strong);
      if (side !== undefined) dot.side = side;
      if (shown) take({ left: spot.left - 4, right: spot.right + 4, top: spot.top, bottom: spot.bottom });
      dot.named = ease(dot.named, shown ? wanted : 0);
      if (dot.named <= 0) continue;
      const left = spot.left, top = (spot.top + spot.bottom) / 2;
      context.globalCompositeOperation = "destination-out";
      context.globalAlpha = dot.named * dot.there * 0.92;
      context.strokeStyle = "#000";
      context.lineWidth = 4;
      context.strokeText(dot.label, left, top);
      context.globalCompositeOperation = "source-over";
      context.globalAlpha = dot.named * dot.there * (strong ? 1 : dot.lit);
      context.fillStyle = strong ? palette.text : palette.soft;
      context.fillText(dot.label, left, top);
    }

    // What each circle is, written on it where the papers' names leave room.
    context.font = `500 11px ${palette.font}`;
    for (const circle of around) {
      const half = context.measureText(circle.text).width / 2;
      const boxAt = (angle: number): Box => {
        const at = screen(Math.cos(angle) * circle.radius, Math.sin(angle) * circle.radius);
        return { left: at.x - half - 5, right: at.x + half + 5, top: at.y - 9, bottom: at.y + 9 };
      };
      const angle = [circle.angle, ...circle.angles].find((one) => free(boxAt(one)));
      if (angle !== undefined && angle !== circle.angle) { circle.angle = angle; circle.named = 0; }
      const box = boxAt(circle.angle);
      if (angle !== undefined) take(box);
      // (No room any more: gone at once, it would lie on a name.)
      circle.named = angle === undefined ? 0 : ease(circle.named, 1);
      if (circle.named <= 0) continue;
      context.globalCompositeOperation = "destination-out";
      context.globalAlpha = circle.named;
      context.fillStyle = "#000";
      context.beginPath();
      context.roundRect(box.left, box.top, box.right - box.left, box.bottom - box.top, 9);
      context.fill();
      context.globalCompositeOperation = "source-over";
      context.globalAlpha = circle.named * (chosen || found ? 0.45 : 0.8);
      context.fillStyle = palette.soft;
      context.fillText(circle.text, box.left + 5, (box.top + box.bottom) / 2);
    }
    context.globalAlpha = 1;
    placeTip();
    return changes;
  }

  /** The whole title over the paper pointed at (its name in the picture is only who and when). */
  function placeTip() {
    const dot = hovered && !drag?.moved && hovered !== selected ? byId.get(hovered) : undefined;
    tip.classList.toggle("on", !!dot);
    if (!dot) return;
    if (tip.dataset.id !== dot.id) { 
      tip.dataset.id = dot.id;
      tip.textContent = dot.paper.title;
      // As wide as its longest line, no wider.
      tip.style.width = "";
      const text = document.createRange();
      text.selectNodeContents(tip);
      tip.style.width = Math.ceil(text.getBoundingClientRect().width) + 21 + "px";
    }
    const at = screen(dot.x!, dot.y!), half = tip.offsetWidth / 2 + 10, radius = dot.radius * scale();
    const above = at.y - radius - 14 - tip.offsetHeight > 6;
    tip.style.left = Math.min(Math.max(at.x, half), Math.max(root.clientWidth - half, half)) + "px";
    tip.style.top = (above ? at.y - radius - 12 - tip.offsetHeight - (dot.side === 1 ? 16 : 0) : at.y + radius + (dot.side === 0 ? 28 : 12)) + "px";
  }

  // MARK: The paper chosen

  function select(id: string | null) {
    if (id === selected) return;
    selected = id;
    only = null;
    post({ type: "select", id });
    showCard();
    showKey();
    run();
  }

  /** How many papers it cites, how many cite it, how many are related, each led by its line in the picture. `id` null: of no paper, what the lines mean. */
  function facts(id: string | null, parent: HTMLElement, names: Record<LinkSide, string>) {
    const count = { reference: 0, cited: 0, related: 0 };
    for (const edge of data.edges) if ((edge.from === id || edge.to === id) && (options.auto || !edge.auto) && (options.related || edge.kind !== "related")) count[sideOf(edge, id!)]++;
    for (const side of ["reference", "cited", "related"] as const) {
      if (id ? !count[side] : side === "related" && !options.related) continue;
      const fact = element("span", "pg-fact " + side, parent, names[side]);
      fact.insertAdjacentHTML("afterbegin", side === "related"
        ? `<svg width="26" height="8" viewBox="0 0 26 8" aria-hidden="true"><path d="M2 4h23" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-dasharray=".1 4.5"/></svg>`
        : `<svg width="26" height="8" viewBox="0 0 26 8" aria-hidden="true"><path d="M1 4h18" stroke="currentColor" stroke-width="1.5" stroke-linecap="round"/><path d="M25 4l-7.5-3.6v7.2z" fill="currentColor"/></svg>`);
      if (!id) continue;
      element("b", "", fact, String(count[side]));
      fact.onpointerenter = () => { only = side; run(); };
      fact.onpointerleave = () => { only = null; run(); };
    }
  }

  function showKey() {
    key.replaceChildren();
    key.hidden = !lines.length;
    if (key.hidden) return;
    // Of the paper chosen, else of the one in the middle; with neither, what the lines of a paper pointed at will mean.
    const middle = scope.kind === "paper" ? scope.id : null, about = selected ?? middle, own = !!middle && about === middle;
    facts(about, key, { reference: own ? labels.thisCites : labels.chosenCites, cited: own ? labels.citesThis : labels.citesChosen, related: labels.related });
    element("span", "pg-arrows", key, labels.arrows);
  }

  function showCard() {
    const node = selected ? data.nodes.find((one) => one.id === selected) : undefined;
    // (Going away it keeps what it said.)
    card.classList.toggle("on", !!node);
    card.inert = !node;
    root.classList.toggle("pg-chosen", !!node);
    if (!node) return;
    card.replaceChildren();
    card.setAttribute("aria-label", node.title);
    const close = element("button", "pg-close", card);
    close.innerHTML = `<svg width="9" height="9" viewBox="0 0 9 9"><path d="M1 1l7 7M8 1 1 8" stroke="currentColor" stroke-width="1.5" stroke-linecap="round"/></svg>`;
    close.setAttribute("aria-label", labels.close);
    close.title = labels.close;
    close.onclick = () => { select(null); root.focus(); };
    element("div", "pg-title", card, node.title);
    const detail = [node.authors, node.year, node.venue, !node.hasFile && labels.noFile].filter(Boolean).join(" \u00b7 ");
    if (detail) element("div", "pg-detail", card, detail);
    const links = element("div", "pg-facts", card);
    facts(node.id, links, { reference: labels.references, cited: labels.citedBy, related: labels.related });
    if (!links.childElementCount) links.remove();
    const buttons = element("div", "pg-actions", card);
    const action = (text: string, act: () => void) => { element("button", "pg-button" + (buttons.childElementCount ? "" : " pg-main"), buttons, text).onclick = act; };
    if (node.hasFile) action(labels.open, () => post({ type: "open", id: node.id }));
    if (!(scope.kind === "paper" && scope.id === node.id)) action(labels.center, () => apply({ kind: "paper", id: node.id }));
    action(labels.reveal, () => post({ type: "reveal", id: node.id }));
  }

  // MARK: Pointer

  function hit(x: number, y: number): Dot | null {
    let best: Dot | null = null, nearest = Infinity;
    for (const dot of dots) {
      const at = screen(dot.x!, dot.y!), distance = Math.hypot(at.x - x, at.y - y);
      if (distance < Math.max(dot.radius * scale(), 4) + 7 && distance < nearest) { best = dot; nearest = distance; }
    }
    return best;
  }
  const place = (event: MouseEvent) => { const box = canvas.getBoundingClientRect(); return { x: event.clientX - box.left, y: event.clientY - box.top }; };
  function point(id: string | null) {
    if (id === hovered) return;
    hovered = id;
    canvas.style.cursor = id ? "pointer" : "";
    run();
  }

  let drag: { dot: Dot | null; off: { x: number; y: number }; x: number; y: number; moved: boolean; trail: { x: number; y: number; time: number }[] } | null = null;
  canvas.onpointerdown = (event) => {
    if (event.button !== 0) return;
    const at = place(event), dot = hit(at.x, at.y), under = world(at.x, at.y);
    // The view is caught where it is.
    for (const spring of [camera.x, camera.y, camera.zoom]) if (!fitting) spring.set(spring.value);
    drag = { dot, off: { x: (dot?.x ?? 0) - under.x, y: (dot?.y ?? 0) - under.y }, ...at, moved: false, trail: [{ ...at, time: event.timeStamp }] };
    pressed = dot?.id ?? null;
    canvas.setPointerCapture(event.pointerId);
    run();
  };
  canvas.onpointermove = (event) => {
    const at = place(event);
    if (!drag) return point(hit(at.x, at.y)?.id ?? null);
    if (!drag.moved && Math.hypot(at.x - drag.x, at.y - drag.y) < 4) return;
    drag.moved = true;
    fitting = false;
    drag.trail = [...drag.trail.filter((one) => event.timeStamp - one.time < 90), { ...at, time: event.timeStamp }];
    if (drag.dot) {
      const to = world(at.x, at.y);
      drag.dot.fx = drag.dot.x = to.x + drag.off.x;
      drag.dot.fy = drag.dot.y = to.y + drag.off.y;
      if (!still) simulation.alpha(Math.max(simulation.alpha(), scope.kind === "paper" ? 0.05 : 0.22));
    } else {
      canvas.style.cursor = "grabbing";
      camera.x.set(camera.x.value - (at.x - drag.x) / scale());
      camera.y.set(camera.y.value - (at.y - drag.y) / scale());
      drag.x = at.x;
      drag.y = at.y;
    }
    run();
  };
  canvas.onpointerup = (event) => {
    if (!drag) return;
    const { dot, moved, trail } = drag;
    drag = null;
    pressed = null;
    canvas.style.cursor = "";
    if (!moved) select(dot?.id ?? null);
    else if (dot) {
      // Around a paper it goes back to its place on the ring.
      dot.fx = dot.fy = null;
      if (!still) simulation.alpha(Math.max(simulation.alpha(), scope.kind === "paper" ? 0.6 : 0.1));
    } else if (!still && trail.length > 1 && event.timeStamp - trail[trail.length - 1].time < 60) {
      // Let go in motion, the view glides on and comes to rest.
      const first = trail[0], end = trail[trail.length - 1], time = Math.max(end.time - first.time, 8) / 1000;
      for (const axis of ["x", "y"] as const) {
        const speed = -(end[axis] - first[axis]) / time / scale();
        camera[axis].speed = speed;
        camera[axis].goal = camera[axis].value + speed * 0.16;
      }
    }
    if (moved) remember();
    run();
  };
  canvas.onpointercancel = () => { if (drag?.dot) drag.dot.fx = drag.dot.fy = null; drag = null; pressed = null; canvas.style.cursor = ""; run(); };
  canvas.onpointerleave = () => { if (!drag) point(null); };
  canvas.ondblclick = (event) => {
    const at = place(event), dot = hit(at.x, at.y);
    if (dot) post({ type: dot.paper.hasFile ? "open" : "reveal", id: dot.id });
    else fit();
  };
  canvas.oncontextmenu = (event) => {
    event.preventDefault();
    const at = place(event), dot = hit(at.x, at.y);
    if (!dot) return;
    select(dot.id);
    point(null);
    post({ type: "menu", id: dot.id, x: event.clientX, y: event.clientY });
  };
  canvas.addEventListener("wheel", (event) => {
    event.preventDefault();
    if (event.ctrlKey || settings.wheel !== "pan") {
      const lines = event.deltaMode === 1 ? 16 : 1;
      zoomAt(place(event), Math.exp(-event.deltaY * lines * (event.ctrlKey ? 0.01 : 0.0016)), !event.ctrlKey);
    } else {
      fitting = false;
      camera.x.set(camera.x.value + event.deltaX / scale());
      camera.y.set(camera.y.value + event.deltaY / scale());
    }
    const at = place(event);
    if (!drag) point(hit(at.x, at.y)?.id ?? null);
    run();
  }, { passive: false });
  // WebKit tells of pinches apart from the wheel.
  let pinch = 1;
  canvas.addEventListener("gesturestart", (event) => { event.preventDefault(); pinch = 1; });
  canvas.addEventListener("gesturechange", (event) => {
    event.preventDefault();
    const { scale: grown } = event as unknown as { scale: number };
    zoomAt(place(event as MouseEvent), grown / pinch, false);
    pinch = grown;
  });
  let settle = 0;
  /** Zooms about a point, which stays where it is. A wheel's steps are eased; fingers are followed, with some give past the ends. */
  function zoomAt(at: { x: number; y: number }, by: number, eased: boolean) {
    fitting = false;
    const from = eased && !still ? { x: camera.x.goal, y: camera.y.goal, zoom: camera.zoom.goal } : { x: camera.x.value, y: camera.y.value, zoom: camera.zoom.value };
    const low = Math.log(MIN_ZOOM), high = Math.log(MAX_ZOOM), over = from.zoom > high || from.zoom < low;
    const wanted = from.zoom + Math.log(by) * (over ? 0.25 : 1), zoom = eased ? Math.min(Math.max(wanted, low), high) : Math.min(Math.max(wanted, low - 0.35), high + 0.35);
    const off = { x: at.x - root.clientWidth / 2, y: at.y - root.clientHeight / 2 }, change = Math.exp(-from.zoom) - Math.exp(-zoom);
    const to = { x: from.x + off.x * change, y: from.y + off.y * change, zoom };
    for (const axis of ["x", "y", "zoom"] as const) if (eased && !still) camera[axis].goal = to[axis]; else camera[axis].set(to[axis]);
    clearTimeout(settle);
    if (zoom < low || zoom > high) settle = window.setTimeout(() => { camera.zoom.goal = Math.min(Math.max(camera.zoom.value, low), high); run(); }, 140);
    run();
  }
  function fit() { fitting = true; run(); }

  root.onkeydown = (event) => {
    if (event.target !== root || event.metaKey || event.ctrlKey || event.altKey) return;
    const way = ({ ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] } as Record<string, number[]>)[event.key];
    if (event.key === "Escape" && selected) select(null);
    else if (event.key === "Enter" && selected) post({ type: byId.get(selected)?.paper.hasFile ? "open" : "reveal", id: selected });
    else if (way) {
      // The nearest paper that way.
      const from = byId.get(selected ?? (scope.kind === "paper" ? scope.id : "")) ?? { id: "", x: camera.x.value, y: camera.y.value };
      let best: Dot | null = null, least = Infinity;
      for (const dot of dots) {
        const dx = dot.x! - from.x!, dy = dot.y! - from.y!, along = dx * way[0] + dy * way[1], aside = Math.abs(dx * way[1]) + Math.abs(dy * way[0]);
        if (dot.id === from.id || along <= 1 || aside > along * 2) continue;
        if (along + aside * 1.6 < least) { least = along + aside * 1.6; best = dot; }
      }
      if (best) { select(best.id); bring(best); }
    } else return;
    event.preventDefault();
  };
  /** Brings a paper into sight, if it is not. */
  function bring(dot: Dot, always = false) {
    const at = screen(dot.x!, dot.y!), room = 70;
    if (always || at.x < room || at.y < room || at.x > root.clientWidth - room || at.y > root.clientHeight - room) look(dot.x!, dot.y!, always ? Math.max(scale(), 1.1) : scale());
  }

  const resized = new ResizeObserver(() => {
    if (!root.clientWidth) return;
    if (fitting) { aim(); arrive(); }
    if (!drawnOnce && dots.length) { drawnOnce = true; if (scope.kind !== "paper") { forces(); simulation.alpha(0.3); } }
    // (At once: a canvas of another size is empty until it is drawn.)
    draw(0.016);
    run();
  });
  resized.observe(root);
  const dark = matchMedia("(prefers-color-scheme: dark)");
  dark.addEventListener("change", readColors);
  // The Windows page says which theme it is in.
  const themed = new MutationObserver(readColors);
  themed.observe(root, { attributes: true, attributeFilter: ["data-theme"] });
  readColors();

  return {
    setData(next) { data = next; rebuild(false); },
    setScope(next, papers) { if (papers) data = papers; apply(next); },
    setOptions(next) {
      const levels = options.levels;
      Object.assign(options, next);
      rebuild(options.levels !== levels);
    },
    search(text) { words = text.toLowerCase().split(/\s+/).filter(Boolean); seek(); run(); },
    next() {
      if (!found?.size) return;
      const list = [...found], id = list[(list.indexOf(selected ?? "") + 1) % list.length];
      select(id);
      bring(byId.get(id)!, scale() < 0.75);
    },
    fit,
    zoom(by) { zoomAt({ x: root.clientWidth / 2, y: root.clientHeight / 2 }, by, true); },
    setStatus(text, busy = true) { if (text) status.textContent = text; status.classList.toggle("busy", busy); status.hidden = !text; },
    destroy() {
      alive = false;
      cancelAnimationFrame(frame);
      clearTimeout(settle);
      simulation.stop();
      resized.disconnect();
      themed.disconnect();
      dark.removeEventListener("change", readColors);
      root.onkeydown = null;
      root.replaceChildren();
    },
  };
}

function min(values: number[]) { return values.reduce((a, b) => Math.min(a, b), Infinity); }
function max(values: number[]) { return values.reduce((a, b) => Math.max(a, b), -Infinity); }

export { selectView, subgroups };
