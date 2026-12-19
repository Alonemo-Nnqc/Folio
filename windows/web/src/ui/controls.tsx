import { useEffect, useLayoutEffect, useRef, useState, type ReactNode } from "react";
import { Search, X } from "lucide-react";

export function Segmented<T extends string | number>({ options, value, onChange, accent, className }: { options: { value: T; label: ReactNode; title?: string }[]; value: T; onChange: (v: T) => void; accent?: boolean; className?: string }) {
  return (
    <div className={`segmented${accent ? " accent" : ""} ${className ?? ""}`}>
      {options.map((o) => (
        <button key={String(o.value)} title={o.title} aria-label={o.title} className={o.value === value ? "on" : ""} onClick={() => onChange(o.value)}>{o.label}</button>
      ))}
    </div>
  );
}

/** Tabs that show their words while there is room for them, and symbols (their word on hover) in a narrow panel. */
export function FitTabs<T extends string>({ options, value, onChange }: { options: { value: T; label: string; icon: ReactNode }[]; value: T; onChange: (v: T) => void }) {
  const box = useRef<HTMLDivElement>(null), words = useRef(0);
  const [compact, setCompact] = useState(false);
  useLayoutEffect(() => {
    const el = box.current;
    if (!el) return;
    // The words' width is known while they are shown; around them some air, as on the Mac.
    const fit = () => {
      const tabs = el.firstElementChild as HTMLElement | null;
      if (tabs && !tabs.classList.contains("icons")) words.current = tabs.offsetWidth;
      if (el.clientWidth) setCompact(el.clientWidth < words.current + 125);
    };
    fit();
    const observer = new ResizeObserver(fit);
    observer.observe(el);
    return () => observer.disconnect();
  }, [options.map((o) => o.label).join("|")]);
  return (
    <div className="fit-tabs" ref={box}>
      <Segmented className={compact ? "icons" : ""} value={value} onChange={onChange}
        options={options.map((o) => ({ value: o.value, label: compact ? o.icon : o.label, title: compact ? o.label : undefined }))} />
    </div>
  );
}

export function Switch({ on, onChange, disabled, title }: { on: boolean; onChange: (v: boolean) => void; disabled?: boolean; title?: string }) {
  return <button role="switch" aria-checked={on} title={title} disabled={disabled} className={`switch${on ? " on" : ""}`} onClick={() => onChange(!on)} />;
}

export function Select<T extends string | number>({ value, options, onChange, title }: { value: T; options: { value: T; label: string; disabled?: boolean }[]; onChange: (v: T) => void; title?: string }) {
  return (
    <select className="select" title={title} value={String(value)} onChange={(e) => {
      const hit = options.find((o) => String(o.value) === e.target.value);
      if (hit) onChange(hit.value);
    }}>
      {options.map((o) => <option key={String(o.value)} value={String(o.value)} disabled={o.disabled}>{o.label}</option>)}
    </select>
  );
}

/** A text field that commits when it loses focus or on Enter. */
export function Field({ value, onCommit, placeholder, secret, className, autoFocus }: { value: string; onCommit: (v: string) => void; placeholder?: string; secret?: boolean; className?: string; autoFocus?: boolean }) {
  const [text, setText] = useState(value);
  useEffect(() => setText(value), [value]);
  const commit = () => { if (text !== value) onCommit(text); };
  return <input className={`field ${className ?? ""}`} type={secret ? "password" : "text"} value={text} placeholder={placeholder} autoFocus={autoFocus} spellCheck={false}
    onChange={(e) => setText(e.target.value)} onBlur={commit} onKeyDown={(e) => { if (e.key === "Enter") commit(); e.stopPropagation(); }} />;
}

/** Looks like a label until focused: the macOS inspector's fields. */
export function PlainEdit({ value, onCommit, className, placeholder, multiline, title }: { value: string; onCommit: (v: string) => void; className?: string; placeholder?: string; multiline?: boolean; title?: string }) {
  const [text, setText] = useState(value);
  const ref = useRef<HTMLTextAreaElement>(null);
  const initial = useRef(value);
  useEffect(() => {
    if (document.activeElement !== ref.current) { setText(value); initial.current = value; }
  }, [value]);
  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return;
    el.style.height = "0";
    el.style.height = `${el.scrollHeight}px`;
  });
  const commit = () => {
    const clean = text.replace(/\r\n/g, "\n").trim();
    if (clean !== initial.current.trim()) { initial.current = clean; onCommit(clean); }
  };
  return (
    <textarea ref={ref} rows={1} title={title} className={`plain-edit ${className ?? ""}`} value={text} placeholder={placeholder} spellCheck={false}
      onChange={(e) => setText(multiline ? e.target.value : e.target.value.replace(/\n/g, ""))} onBlur={commit}
      onKeyDown={(e) => {
        e.stopPropagation();
        if (e.key === "Enter" && !multiline) { e.preventDefault(); e.currentTarget.blur(); }
        if (e.key === "Escape") { setText(initial.current); requestAnimationFrame(() => ref.current?.blur()); }
      }} />
  );
}

export function SearchBox({ value, onChange, placeholder, inputRef, onKeyDown, trailing }: { value: string; onChange: (v: string) => void; placeholder: string; inputRef?: React.Ref<HTMLInputElement>; onKeyDown?: (e: React.KeyboardEvent<HTMLInputElement>) => void; trailing?: ReactNode }) {
  return (
    <label className="search-field">
      <Search size={15} />
      <input ref={inputRef} value={value} placeholder={placeholder} spellCheck={false} onChange={(e) => onChange(e.target.value)} onKeyDown={(e) => {
        onKeyDown?.(e);
        if (e.key === "Escape" && value) { onChange(""); e.preventDefault(); e.stopPropagation(); }
      }} />
      {trailing}
      {value && <button className="clear-button" tabIndex={-1} onClick={(e) => { e.preventDefault(); onChange(""); }}><X size={10} strokeWidth={3} /></button>}
    </label>
  );
}

function tint(hex: string, dark: boolean) {
  return { color: dark ? `color-mix(in srgb, ${hex} 75%, white)` : `color-mix(in srgb, ${hex} 78%, black)`, background: `color-mix(in srgb, ${hex} ${dark ? 24 : 13}%, transparent)`, ["--dot" as any]: hex };
}

export function Chip({ label, color, dark, onRemove, title, plain }: { label: string; color: string; dark: boolean; onRemove?: () => void; title?: string; plain?: boolean }) {
  return (
    <span className={plain ? "chip plain" : "chip"} style={tint(color, dark)} title={title ?? label}>
      <span className="ellipsis">{label}</span>
      {onRemove && <button className="x" title="" onClick={(e) => { e.stopPropagation(); onRemove(); }}><X size={9} strokeWidth={3} /></button>}
    </span>
  );
}

/** A range slider that saves when released and shows the value while dragged. */
export function Slider({ value, onChange, onCommit, min = 0, max = 1, step = 0.01, label }: { value: number; onChange?: (v: number) => void; onCommit: (v: number) => void; min?: number; max?: number; step?: number; label?: string }) {
  const fraction = (value - min) / (max - min);
  return (
    <input type="range" className="slider" aria-label={label} min={min} max={max} step={step} value={value}
      style={{ ["--fill" as any]: `${fraction * 100}%` }}
      onChange={(e) => onChange?.(Number(e.target.value))}
      onPointerUp={(e) => onCommit(Number((e.target as HTMLInputElement).value))}
      onKeyUp={(e) => onCommit(Number((e.target as HTMLInputElement).value))} />
  );
}
