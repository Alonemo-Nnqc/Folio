import { useEffect, useLayoutEffect, useRef, useState, type ReactNode } from "react";
import { Settings } from "lucide-react";
import { call } from "../rpc";
import { t } from "../i18n";
import { setSetting, useStore } from "../store";
import { usePanelPhase } from "../ui/slide";
import { LANDING, nearPlace, springOffset, springTime, TURNING, type MarkupPlace, type Spring } from "./markupPlace";

const MARGIN = 8;
/** How soon the bar goes after it was brought back by the edge and not used (自动隐藏). */
const GLANCE = 2000;
/** The largest a button gets; the bar is 10 px thicker. */
const sideOf = (size: unknown) => (size === "small" ? 28 : size === "large" ? 40 : 34);
export const barThickness = (size: unknown) => sideOf(size) + 10;
const still = () => matchMedia("(prefers-reduced-motion: reduce)").matches;

/** Whether something was opened from the bar (its menus): it does not go while that is there. */
const menuIsOpen = () => !!document.querySelector(".menu");

/** Lets `el` go from (x, y) off its place, moving at (vx, vy) pixels a second: pulled into it, a little past it and back. */
function spring(el: HTMLElement, kind: Spring, x: number, y: number, vx = 0, vy = 0, composite: CompositeOperation = "replace") {
  const time = Math.max(springTime(kind, x, vx), springTime(kind, y, vy));
  if (!time) return;
  const steps = Math.ceil(time * 60);
  const frames = Array.from({ length: steps + 1 }, (_, i) => {
    const at = (i / steps) * time;
    return { translate: i === steps ? "0 0" : `${springOffset(kind, x, vx, at).toFixed(2)}px ${springOffset(kind, y, vy, at).toFixed(2)}px` };
  });
  el.animate(frames, { duration: time * 1000, easing: "linear", composite });
}

/**
 * Puts 标记工具栏 in its place over the pages (along the top, or down the left side), lets it be dragged to the other one,
 * and tucks it away while it is not used (设置 ▸ 阅读 ▸ 工具条). The same as MarkupBarDock on macOS.
 */
export function MarkupDock({ shown, tools, count, dividers, uses, tint }: {
  shown: boolean;
  /** The buttons, and how many (and dividers between them) there are. */
  tools: ReactNode; count: number; dividers: number;
  /** Changes whenever a tool was chosen, however. */
  uses: unknown;
  /** The chosen tool's colour, if it has one. */
  tint: { color: string; light: boolean } | null;
}) {
  const place = useStore((s): MarkupPlace => (s.settings.markupBarPlacement === "left" ? "left" : "top"));
  const autoHide = useStore((s) => s.settings.markupBarAutoHide === true);
  const idle = Math.max(1, useStore((s) => s.settings.markupBarHideDelay) ?? 8) * 1000;
  const size = useStore((s) => s.settings.markupBarSize);
  const highlight = useStore((s) => s.settings.markupBarHighlight);
  const transparency = Math.min(1, Math.max(0, useStore((s) => s.settings.markupBarTransparency) ?? 0.4));
  const thickness = barThickness(size);
  const phase = usePanelPhase(shown, 440);
  const dock = useRef<HTMLDivElement>(null), bar = useRef<HTMLDivElement>(null);
  const [room, setRoom] = useState({ w: 0, h: 0 });
  const [drag, setDrag] = useState<{ x: number; y: number; target: MarkupPlace | null } | null>(null);
  const [tucked, setTucked] = useState(false);
  const grab = useRef({ along: 0, across: 0, left: 0, x: 0, y: 0, moved: false });
  /** Where it was let go, and how fast it went. */
  const landing = useRef<{ from: DOMRect; vx: number; vy: number } | null>(null);
  const trail = useRef<{ time: number; x: number; y: number }[]>([]);
  /** The slot it was over, fading once it is let go. */
  const [leaving, setLeaving] = useState<MarkupPlace | null>(null);

  const lies = drag ? drag.target ?? place : place;
  const vertical = lies === "left";
  // What floats over the pages at the right may lie over a part of the bar: it does not make it move or shrink.
  const most = sideOf(size);
  const side = Math.min(most, Math.max(24, Math.floor(((vertical ? room.h : room.w) - MARGIN * 2 - 14 - 12 - dividers * 9 - (count + dividers) * 3) / count))) || most;

  useLayoutEffect(() => {
    const el = dock.current;
    if (!el) return;
    const measure = () => setRoom({ w: el.clientWidth, h: el.clientHeight });
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(el);
    return () => observer.disconnect();
  }, [phase === "closed"]);

  // MARK: tucked away while it is not used

  const timer = useRef(0), inside = useRef(false), usedSince = useRef(true);
  const state = useRef({ autoHide, shown, dragging: false });
  state.current = { autoHide, shown, dragging: !!drag };
  const wait = (ms: number) => {
    clearTimeout(timer.current);
    if (!state.current.autoHide || !state.current.shown || inside.current) return;
    timer.current = window.setTimeout(() => {
      if (!state.current.autoHide || inside.current || state.current.dragging) return;
      // Its menu is open, or the keyboard is on it.
      if (menuIsOpen() || bar.current?.querySelector(":focus-visible")) wait(GLANCE);
      else setTucked(true);
    }, ms);
  };
  // Used, or its look changed in the settings: it shows.
  const used = () => { usedSince.current = true; setTucked(false); wait(idle); };
  useEffect(() => { used(); return () => clearTimeout(timer.current); }, [uses, autoHide, shown, place, idle, size, transparency, highlight, count]);

  // MARK: dragged to the other side

  const onDown = (e: React.PointerEvent) => {
    if (e.button !== 0 || (e.target as Element).closest("button")) return;
    e.preventDefault();
    const r = bar.current!.getBoundingClientRect();
    grab.current = vertical ? { along: e.clientY - r.top, across: e.clientX - r.left, left: e.clientX - r.left, x: e.clientX, y: e.clientY, moved: false }
      : { along: e.clientX - r.left, across: e.clientY - r.top, left: e.clientX - r.left, x: e.clientX, y: e.clientY, moved: false };
    trail.current = [];
    setLeaving(null);
    bar.current!.setPointerCapture(e.pointerId);
  };
  const onMove = (e: React.PointerEvent) => {
    const g = grab.current;
    if (!bar.current?.hasPointerCapture(e.pointerId)) return;
    if (!g.moved && Math.hypot(e.clientX - g.x, e.clientY - g.y) < 4) return;
    g.moved = true;
    const area = dock.current!.getBoundingClientRect();
    const x = e.clientX - area.left, y = e.clientY - area.top;
    trail.current = [...trail.current.filter((p) => e.timeStamp - p.time < 80), { time: e.timeStamp, x, y }];
    setDrag((now) => ({ x, y, target: nearPlace(x, y, x - g.left, area.width, area.height, now ? now.target : place) }));
  };
  const onUp = (e: React.PointerEvent) => {
    if (!bar.current?.hasPointerCapture(e.pointerId)) return;
    bar.current.releasePointerCapture(e.pointerId);
    if (!grab.current.moved || !drag) return;
    // It goes on the way it was thrown.
    const first = trail.current[0], last = trail.current[trail.current.length - 1], time = last && first ? (last.time - first.time) / 1000 : 0;
    const speed = (a: number, b: number) => (time > 0.012 && e.timeStamp - last.time < 100 ? Math.min(1600, Math.max(-1600, (b - a) / time)) : 0);
    landing.current = { from: bar.current.getBoundingClientRect(), vx: speed(first?.x, last?.x), vy: speed(first?.y, last?.y) };
    setLeaving(drag.target ?? place);
    const target = e.type === "pointercancel" ? null : drag.target;
    setDrag(null);
    if (target && target !== place) setSetting("markupBarPlacement", target);
    used();
  };

  useEffect(() => {
    if (!leaving) return;
    const timer = setTimeout(() => setLeaving(null), 260);
    return () => clearTimeout(timer);
  }, [leaving]);

  // Let go, it springs from where it was into its place; chosen in the settings, it comes in at its side.
  const before = useRef(place);
  useLayoutEffect(() => {
    const el = bar.current, dropped = landing.current;
    if (drag || !el) return;
    const changed = before.current !== place;
    before.current = place;
    landing.current = null;
    if (still()) return;
    if (dropped) {
      const to = el.getBoundingClientRect();
      spring(el, LANDING, dropped.from.left - to.left, dropped.from.top - to.top, dropped.vx, dropped.vy);
    } else if (changed) {
      spring(el, LANDING, place === "left" ? -32 : 0, place === "left" ? 0 : -32);
      el.animate([{ opacity: 0 }, { opacity: 1 }], { duration: 240, easing: "ease-out" });
    }
  }, [drag, place]);
  // Turning while it is dragged: it swings round to the pointer rather than being there at once.
  const turned = useRef({ vertical, x: 0, y: 0 });
  useLayoutEffect(() => {
    const el = bar.current;
    if (!el) return;
    const was = turned.current, x = el.offsetLeft + el.offsetWidth / 2, y = el.offsetTop + el.offsetHeight / 2;
    turned.current = { vertical, x, y };
    if (was.vertical === vertical || !drag) return;
    el.animate([{ opacity: 0.2 }, { opacity: 1 }], { duration: 240, easing: "ease-out" });
    if (!still()) spring(el, TURNING, (was.x - x) * 0.35, (was.y - y) * 0.35);
  });

  // The chosen tool's circle glides from one tool to the next; where the bar itself changes, it is there at once.
  const puck = useRef<HTMLSpanElement>(null);
  const layout = `${vertical} ${side} ${count} ${dividers} ${phase === "closed"}`;
  const laid = useRef("");
  useLayoutEffect(() => {
    const el = puck.current, on = bar.current?.querySelector<HTMLElement>("button.on");
    if (!el || !on) return;
    el.style.transition = laid.current === layout && !still() ? "" : "none";
    laid.current = layout;
    el.style.translate = `${on.offsetLeft}px ${on.offsetTop}px`;
  }, [uses, layout]);

  // Back by the pointer at its edge: one that stays a moment, not on its way to the toolbar.
  const dwell = useRef(0);
  useEffect(() => () => clearTimeout(dwell.current), []);

  if (phase === "closed") return null;
  const length = bar.current ? (bar.current.classList.contains("vertical") ? bar.current.offsetHeight : bar.current.offsetWidth) : 0;
  const along = Math.min(grab.current.along, Math.max(0, length - 8));
  const away = tucked || phase === "start" || phase === "closing";
  const spot = (at: MarkupPlace): React.CSSProperties => (at === "left"
    ? { left: MARGIN, top: (room.h - length) / 2, width: thickness, height: length } : { left: (room.w - length) / 2, top: MARGIN, width: length, height: thickness });
  const slot = drag ? lies : leaving;
  const fill = highlight === "accent" ? "accent" : highlight === "tool" && tint ? (tint.light ? "tool light" : "tool") : "ink";
  // The frost thins for the first half, then melts away into clear glass.
  const clear = Math.max(0, (transparency - 0.5) / 0.5);
  const look = { "--side": `${side}px`, "--thickness": `${thickness}px`, "--clear": clear, "--veil": transparency <= 0.5 ? 0.92 - 0.64 * transparency : 0.6 - 0.52 * clear,
    "--blur": `${(22 * Math.pow(1 - clear, 3)).toFixed(1)}px`, "--tint": tint?.color ?? "#2b2d30" };
  return (
    <div className="markup-dock" ref={dock}>
      {slot && <div className={`markup-place ${slot}${drag ? slot === place ? " home" : "" : " leaving"}`} key={slot} style={spot(slot)} />}
      {tucked && !drag && (
        <div className={`markup-edge ${place}`}
          onPointerEnter={() => { dwell.current = window.setTimeout(() => { usedSince.current = false; setTucked(false); wait(GLANCE); }, 110); }}
          onPointerLeave={() => clearTimeout(dwell.current)} />
      )}
      <div ref={bar} role="toolbar" aria-label={t("标记工具栏")} aria-orientation={vertical ? "vertical" : "horizontal"}
        className={`glass-group markup-bar${vertical ? " vertical" : ""}${drag ? " dragging" : ""}${away ? ` away ${place}` : ""}${clear > 0 ? " clear" : ""}`}
        style={{ ...look, ...(drag
          ? vertical ? { left: drag.x - grab.current.across, top: drag.y - along } : { left: drag.x - along, top: drag.y - grab.current.across }
          : vertical ? { left: MARGIN, top: "50%", transform: "translateY(-50%)" } : { left: "50%", top: MARGIN, transform: "translateX(-50%)" }) } as object}
        onPointerDown={onDown} onPointerMove={onMove} onPointerUp={onUp} onPointerCancel={onUp}
        onClick={() => { usedSince.current = true; }}
        onPointerEnter={() => { inside.current = true; clearTimeout(timer.current); }}
        onPointerLeave={() => { inside.current = false; wait(usedSince.current ? idle : GLANCE); }}>
        <span className={`markup-puck ${fill}`} ref={puck} aria-hidden />
        <span className="markup-grip" title={t("拖动以移动工具条")} aria-hidden>{Array.from({ length: 6 }, (_, i) => <i key={i} />)}</span>
        {tools}
        <span className="sep" />
        <button className="markup-gear" title={t("工具条设置…")} aria-label={t("工具条设置…")} onClick={() => call("window.settings", { page: "toolbar" })}>
          <Settings size={17} strokeWidth={1.6} />
        </button>
      </div>
    </div>
  );
}
