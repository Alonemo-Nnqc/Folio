import { useEffect, useRef, useState, type ReactNode } from "react";
import { emitLocal, handleRequest, on } from "../rpc";
import { t } from "../i18n";
import { setScrims } from "./caption";

/** Opens a sheet; its component gets `close(result)`. */
export function openSheet<T = void>(render: (close: (result?: T) => void) => ReactNode): Promise<T | undefined> {
  return new Promise((resolve) => emitLocal("sheet.open", { render, resolve }));
}

export function SheetHost() {
  const [stack, setStack] = useState<{ id: number; render: (close: (r?: any) => void) => ReactNode; resolve: (r: any) => void }[]>([]);
  const counter = useRef(0);
  useEffect(() => on("sheet.open", (s) => setStack((v) => [...v, { ...s, id: ++counter.current }])), []);
  useEffect(() => setScrims(stack.length), [stack.length]);
  return (
    <>
      {stack.map((s) => (
        <div key={s.id} className="scrim" onMouseDown={(e) => e.stopPropagation()}>
          {s.render((result) => { setStack((v) => v.filter((x) => x.id !== s.id)); s.resolve(result); })}
        </div>
      ))}
    </>
  );
}

/** What a press belongs to rather than to the sheet's ground. */
const HELD = "button, input, textarea, select, a, label, summary, [role=button], [contenteditable], [draggable=true], .message, .body, .field, .cm-editor, .mono";

/** Dragged by its title or its ground, a sheet goes where it is out of the way. Its title stays in the window. */
function dragSheet(e: React.PointerEvent<HTMLDivElement>) {
  const sheet = e.currentTarget;
  if (e.button !== 0 || (e.target as HTMLElement).closest(HELD)) return;
  const [x, y] = (sheet.style.translate || "0px 0px").split(" ").map((v) => parseFloat(v) || 0);
  const box = sheet.getBoundingClientRect(), left = box.left - x, top = box.top - y;
  const clamp = (v: number, low: number, high: number) => Math.min(Math.max(v, low), Math.max(low, high));
  const move = (m: PointerEvent) => {
    const nx = clamp(x + m.clientX - e.clientX, 120 - box.width - left, innerWidth - 120 - left);
    const ny = clamp(y + m.clientY - e.clientY, -top, innerHeight - 48 - top);
    sheet.style.translate = `${Math.round(nx)}px ${Math.round(ny)}px`;
  };
  const end = () => { sheet.removeEventListener("pointermove", move); sheet.removeEventListener("pointerup", end); sheet.removeEventListener("pointercancel", end); };
  sheet.setPointerCapture(e.pointerId);
  sheet.addEventListener("pointermove", move);
  sheet.addEventListener("pointerup", end);
  sheet.addEventListener("pointercancel", end);
}

/** After the window was made smaller a sheet that was dragged aside comes back to the middle. */
function centerSheets() { for (const s of document.querySelectorAll<HTMLElement>(".scrim > .sheet")) s.style.translate = ""; }
window.addEventListener("resize", centerSheets);

export function Sheet({ title, width, children, actions, onEscape, className }: { title?: ReactNode; width?: number; children?: ReactNode; actions?: ReactNode; onEscape?: () => void; className?: string }) {
  useEffect(() => {
    const key = (e: KeyboardEvent) => { if (e.key === "Escape" && onEscape) { e.preventDefault(); e.stopPropagation(); onEscape(); } };
    window.addEventListener("keydown", key);
    return () => window.removeEventListener("keydown", key);
  }, [onEscape]);
  return (
    <div className={className ? `sheet ${className}` : "sheet"} style={width ? { width } : undefined} role="dialog" onPointerDown={dragSheet}>
      {title && <h2>{title}</h2>}
      {children}
      {actions && <div className="actions">{actions}</div>}
    </div>
  );
}

export type DialogAnswer = "primary" | "secondary" | "cancel";

export function dialog(o: { title: string; message?: string; primary?: string; secondary?: string; cancel?: string; destructive?: boolean }): Promise<DialogAnswer> {
  return openSheet<DialogAnswer>((close) => {
    const cancel = () => close("cancel");
    return (
      <Sheet title={o.title} width={440} onEscape={cancel} actions={
        <>
          {o.cancel && <button className="btn" onClick={cancel}>{o.cancel}</button>}
          {o.secondary && <button className="btn" onClick={() => close("secondary")}>{o.secondary}</button>}
          <button className={`btn ${o.destructive ? "danger" : "primary"}`} autoFocus onClick={() => close("primary")}>{o.primary ?? t("好")}</button>
        </>
      }>
        {o.message && <div className="message">{o.message}</div>}
      </Sheet>
    );
  }).then((r) => r ?? "cancel");
}

export async function confirm(title: string, message: string, primary: string, destructive = false): Promise<boolean> {
  return (await dialog({ title, message, primary, cancel: t("取消"), destructive })) === "primary";
}

function AskBody({ title, placeholder, initial, primary, close }: { title: string; placeholder: string; initial: string; primary: string; close: (v?: string) => void }) {
  const [text, setText] = useState(initial);
  const ref = useRef<HTMLInputElement>(null);
  useEffect(() => { ref.current?.focus(); ref.current?.select(); }, []);
  return (
    <Sheet title={title} width={400} onEscape={() => close()} actions={
      <>
        <button className="btn" onClick={() => close()}>{t("取消")}</button>
        <button className="btn primary" disabled={!text.trim()} onClick={() => close(text)}>{primary}</button>
      </>
    }>
      <input ref={ref} className="field" style={{ marginTop: 6 }} spellCheck={false} value={text} placeholder={placeholder} onChange={(e) => setText(e.target.value)} onKeyDown={(e) => { e.stopPropagation(); if (e.key === "Enter" && text.trim()) close(text); }} />
    </Sheet>
  );
}

export function askText(title: string, placeholder: string, initial = "", primary = t("好")): Promise<string | undefined> {
  return openSheet<string>((close) => <AskBody title={title} placeholder={placeholder} initial={initial} primary={primary} close={close} />);
}

// The app's own questions (updates, imports, failures).
handleRequest("dialog", async (p) => dialog({ title: p.title, message: p.message, primary: p.primary, secondary: p.secondary, cancel: p.cancel || undefined, destructive: p.destructive }));
