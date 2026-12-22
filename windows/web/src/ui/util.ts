import { isEnglish } from "../i18n";
import { useEffect, useRef } from "react";

/** In a field: what is typed there and the keys it uses itself stay there, the window's shortcuts go on to it. */
export function keepTyping(e: { ctrlKey: boolean; altKey: boolean; key: string; defaultPrevented: boolean; stopPropagation(): void }) {
  if (e.defaultPrevented || (!e.ctrlKey && !e.altKey && !/^F\d+$/.test(e.key))) e.stopPropagation();
}

/** Drags a divider: reports how far the pointer moved since it was pressed. */
export function dragPointer(e: React.PointerEvent, move: (dx: number, dy: number) => void, done?: () => void) {
  e.preventDefault();
  e.stopPropagation();
  const startX = e.clientX, startY = e.clientY;
  const onMove = (m: PointerEvent) => move(m.clientX - startX, m.clientY - startY);
  const onUp = () => {
    window.removeEventListener("pointermove", onMove);
    window.removeEventListener("pointerup", onUp);
    document.body.classList.remove("resizing");
    document.querySelectorAll("iframe").forEach((f) => (f.style.pointerEvents = ""));
    done?.();
  };
  // Iframes would swallow the pointer on its way across them.
  document.querySelectorAll("iframe").forEach((f) => (f.style.pointerEvents = "none"));
  // Whatever it passes over meanwhile does not change it.
  document.body.classList.add("resizing");
  window.addEventListener("pointermove", onMove);
  window.addEventListener("pointerup", onUp);
}

export function useLatest<T>(value: T) {
  const ref = useRef(value);
  ref.current = value;
  return ref;
}

export function useEvent(target: EventTarget, type: string, handler: (e: any) => void, options?: AddEventListenerOptions) {
  const latest = useLatest(handler);
  useEffect(() => {
    const listener = (e: Event) => latest.current(e);
    target.addEventListener(type, listener, options);
    return () => target.removeEventListener(type, listener, options);
  }, [target, type]);
}

export function formatDate(ms: number) {
  const d = new Date(ms);
  return `${d.getFullYear()}/${String(d.getMonth() + 1).padStart(2, "0")}/${String(d.getDate()).padStart(2, "0")}`;
}

/** Dates as Finder lists them, short enough for a narrow column: "11月25日" this year, "2025/11/25" before it. */
export function formatListDate(ms: number) {
  const d = new Date(ms);
  if (d.getFullYear() !== new Date().getFullYear()) return formatDate(ms);
  return new Intl.DateTimeFormat(isEnglish ? "en" : "zh-CN", { month: "short", day: "numeric" }).format(d);
}

/** The short form of a list date, for a narrow column: "11/25" this year, "25/11/25" before it. */
export function formatListDateShort(ms: number) {
  const d = new Date(ms);
  const md = `${d.getMonth() + 1}/${d.getDate()}`;
  return d.getFullYear() === new Date().getFullYear() ? md : `${String(d.getFullYear()).slice(2)}/${md}`;
}

export function formatDateTime(ms: number) {
  const d = new Date(ms);
  return `${formatDate(ms)} ${String(d.getHours()).padStart(2, "0")}:${String(d.getMinutes()).padStart(2, "0")}`;
}
