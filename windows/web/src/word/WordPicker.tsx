import { useEffect, useRef, useState } from "react";
import { Check, Plus, Search, X } from "lucide-react";
import { call, on } from "../rpc";
import { t } from "../i18n";
import { useStore } from "../store";
import { setCaption } from "../ui/caption";

/** How one item of the citation appears in the cluster, as the Word add-in's protocol names it. */
type Mode = "normal" | "authorOnly" | "suppressAuthor";

interface PickerItem {
  id: string; locator?: string; label?: string; prefix?: string; suffix?: string; mode?: string | number;
  title: string; authors: string; year?: number; venue: string; missing: boolean;
}
interface PickerState {
  requestId: string; sessionId: string; documentName: string; style: string; styleName: string;
  editing: boolean; clusterId: string; items: PickerItem[];
}
interface SearchItem { id: string; title: string; authors: string; year?: number; venue: string; citeKey: string }
/** An item chosen for the citation, with the fields the user can edit (key: unique in the list). */
interface Chosen extends Required<Pick<PickerItem, "id" | "title" | "authors" | "venue" | "missing">> {
  key: string; year?: number; locator: string; label: string; prefix: string; suffix: string; mode: Mode;
}

const MODES: [Mode, string][] = [["normal", "普通"], ["authorOnly", "仅作者"], ["suppressAuthor", "隐藏作者"]];
/** CSL locator labels (raw values citeproc understands) and their names. */
const LABELS: [string, string][] = [
  ["page", "页码"], ["chapter", "章节"], ["section", "节"], ["paragraph", "段落"], ["figure", "图"], ["table", "表"],
  ["note", "注释"], ["volume", "卷"], ["issue", "期"], ["book", "书"], ["part", "部分"], ["line", "行"],
];

const clean = (value: string) => value.trim() || null;
function normMode(value: unknown): Mode {
  if (value === 1 || value === "authorOnly" || value === "author-only") return "authorOnly";
  if (value === 2 || value === "suppressAuthor" || value === "suppress-author") return "suppressAuthor";
  return "normal";
}
function toChosen(item: PickerItem, key: string): Chosen {
  return {
    key, id: item.id, title: item.title, authors: item.authors, year: item.year, venue: item.venue, missing: item.missing,
    locator: item.locator ?? "", label: item.label || "page", prefix: item.prefix ?? "", suffix: item.suffix ?? "", mode: normMode(item.mode),
  };
}

/** The citation picker opened by Word's Insert/Edit Citation button: search the library, arrange the cluster, edit locators and prefixes, then insert. */
export function WordPicker() {
  const [state, setState] = useState<PickerState | null>(null);
  const [selected, setSelected] = useState<Chosen[]>([]);
  const [query, setQuery] = useState("");
  const [results, setResults] = useState<SearchItem[]>([]);
  const [highlight, setHighlight] = useState(0);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const requestId = useRef<string | null>(null);
  const nextKey = useRef(1);
  const inputRef = useRef<HTMLInputElement>(null);
  const dark = useStore((s) => s.dark);

  useEffect(() => { setCaption(dark ? "#1d1d1f" : "#fcfcfd", dark ? "#ffffff" : "#000000"); }, [dark]);

  // The picker window is reused for later citations: each request loads its state and resets the form.
  useEffect(() => {
    let alive = true;
    const load = async () => {
      let next: PickerState | null = null;
      try { next = await call<PickerState | null>("word.picker.state"); } catch { return; }
      if (!alive || !next || next.requestId === requestId.current) return;
      requestId.current = next.requestId;
      setState(next);
      setSelected(next.items.map((item, index) => toChosen(item, `e${index}`)));
      setQuery("");
      setHighlight(0);
      setError("");
      setBusy(false);
      call("window.title", { title: `${next.editing ? t("编辑引用") : t("插入引用")} — Folio` }).catch(() => {});
      try {
        const found = await call<SearchItem[]>("word.picker.search", { query: "" });
        if (alive && requestId.current === next.requestId) setResults(found ?? []);
      } catch { if (alive) setResults([]); }
      inputRef.current?.focus();
    };
    load();
    const off = on("word.picker.changed", () => { load(); });
    return () => { alive = false; off(); };
  }, []);

  useEffect(() => {
    if (!requestId.current) return;
    const handle = setTimeout(() => {
      const id = requestId.current;
      call<SearchItem[]>("word.picker.search", { query }).then((found) => {
        if (requestId.current === id) { setResults(found ?? []); setHighlight(0); }
      }).catch(() => {});
    }, 120);
    return () => clearTimeout(handle);
  }, [query]);

  function addItem(item: SearchItem) {
    if (busy) return;
    setSelected((list) => list.some((x) => x.id === item.id) ? list : [...list, {
      key: `s${nextKey.current++}`, id: item.id, title: item.title, authors: item.authors, year: item.year, venue: item.venue, missing: false,
      locator: "", label: "page", prefix: "", suffix: "", mode: "normal",
    }]);
    inputRef.current?.focus();
  }
  function removeItem(key: string) { setSelected((list) => list.filter((x) => x.key !== key)); }
  function updateItem(key: string, patch: Partial<Chosen>) {
    setSelected((list) => list.map((x) => x.key === key ? { ...x, ...patch } : x));
  }

  async function cancel() {
    if (requestId.current) {
      try { await call("word.picker.cancel", { requestId: requestId.current }); return; } catch { /* fall through to closing the window */ }
    }
    call("window.close").catch(() => {});
  }

  async function submit() {
    if (!state || busy) return;
    setBusy(true);
    setError("");
    try {
      const result = await call<{ ok: boolean; error?: string }>("word.picker.submit", {
        requestId: state.requestId,
        items: selected.map((item) => ({
          id: item.id, locator: clean(item.locator), label: clean(item.label), prefix: clean(item.prefix), suffix: clean(item.suffix), mode: item.mode,
        })),
      });
      if (result && !result.ok) { setError(result.error || t("无法插入引用")); setBusy(false); }
    } catch (e: any) {
      setError(e?.message || t("无法插入引用"));
      setBusy(false);
    }
  }

  // The window's keys: Esc cancels (also from a field), Ctrl+Enter inserts.
  const actions = useRef({ submit, cancel });
  actions.current = { submit, cancel };
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") { e.preventDefault(); e.stopPropagation(); actions.current.cancel(); }
      else if (e.key === "Enter" && (e.ctrlKey || e.metaKey)) { e.preventDefault(); actions.current.submit(); }
    };
    window.addEventListener("keydown", onKey, true);
    return () => window.removeEventListener("keydown", onKey, true);
  }, []);

  const onSearchKey = (e: React.KeyboardEvent<HTMLInputElement>) => {
    if (e.key === "ArrowDown") { e.preventDefault(); setHighlight((i) => Math.min(results.length - 1, i + 1)); }
    else if (e.key === "ArrowUp") { e.preventDefault(); setHighlight((i) => Math.max(0, i - 1)); }
    else if (e.key === "Enter" && !e.ctrlKey && !e.metaKey) {
      e.preventDefault();
      if (results[highlight]) addItem(results[highlight]);
    } else if (e.key === "Backspace" && query === "" && selected.length > 0) {
      e.preventDefault();
      setSelected((list) => list.slice(0, -1));
    }
  };

  if (!state) {
    return <div className="word-picker"><div className="wp-loading"><span className="spinner" /></div></div>;
  }
  const editing = state.editing;
  const primaryLabel = selected.length === 0 && editing ? t("删除引用") : editing ? t("更新引用") : t("插入引用");

  return (
    <div className="word-picker">
      <div className="wp-head drag">
        <div className="wp-heading">{editing ? t("编辑引用") : t("插入引用")}</div>
        <div className="wp-sub secondary ellipsis" title={state.documentName}>{state.documentName || t("未命名文档")}{state.styleName ? ` · ${state.styleName}` : ""}</div>
      </div>
      <div className="wp-search-row">
        <label className="search-field wp-search no-drag">
          <Search size={15} />
          <input ref={inputRef} value={query} autoFocus spellCheck={false} placeholder={t("搜索标题、作者、年份或 DOI")} aria-label={t("搜索文献库")}
            onChange={(e) => { setQuery(e.target.value); setHighlight(0); }} onKeyDown={onSearchKey} />
          {query && <button className="clear-button" tabIndex={-1} aria-label={t("清除")} onClick={() => { setQuery(""); inputRef.current?.focus(); }}><X size={10} strokeWidth={3} /></button>}
        </label>
      </div>
      <div className="wp-body">
        {selected.length > 0 && (
          <div className="wp-selected">
            <div className="wp-section-label">{t("已选文献")}<span className="secondary">{selected.length}</span></div>
            <div className="wp-selected-list">
              {selected.map((item, index) => (
                <div key={item.key} className="wp-item">
                  <div className="wp-item-head">
                    <span className="wp-item-index secondary">{index + 1}</span>
                    <div className="wp-item-main">
                      <div className="ellipsis wp-item-title" title={item.title}>
                        {item.title}
                        {item.missing && <span className="wp-missing" title={t("该条目已从文献库删除，将使用文档中保存的引用数据")}>{t("已删除")}</span>}
                      </div>
                      <div className="secondary ellipsis wp-item-sub">{[item.authors, item.year, item.venue].filter(Boolean).join(" · ")}</div>
                    </div>
                    <button className="wp-remove" title={t("移除")} aria-label={t("移除")} onClick={() => removeItem(item.key)}><X size={13} /></button>
                  </div>
                  <div className="wp-fields">
                    <select className="select wp-label" title={t("位置类型")} aria-label={t("位置类型")} value={item.label} onChange={(e) => updateItem(item.key, { label: e.target.value })}>
                      {LABELS.map(([value, name]) => <option key={value} value={value}>{t(name)}</option>)}
                    </select>
                    <input className="field wp-locator" placeholder={t("页码或位置")} title={t("页码或位置")} aria-label={t("页码或位置")} spellCheck={false} value={item.locator} onChange={(e) => updateItem(item.key, { locator: e.target.value })} />
                    <input className="field" placeholder={t("前缀")} title={t("前缀")} aria-label={t("前缀")} spellCheck={false} value={item.prefix} onChange={(e) => updateItem(item.key, { prefix: e.target.value })} />
                    <input className="field" placeholder={t("后缀")} title={t("后缀")} aria-label={t("后缀")} spellCheck={false} value={item.suffix} onChange={(e) => updateItem(item.key, { suffix: e.target.value })} />
                    <select className="select wp-mode" title={t("引文形式")} aria-label={t("引文形式")} value={item.mode} onChange={(e) => updateItem(item.key, { mode: e.target.value as Mode })}>
                      {MODES.map(([value, name]) => <option key={value} value={value}>{t(name)}</option>)}
                    </select>
                  </div>
                </div>
              ))}
            </div>
          </div>
        )}
        <div className="wp-results-label wp-section-label">{t("文献库")}{query.trim() && <span className="secondary"> · {t("“%@”", query.trim())}</span>}</div>
        <div className="wp-results" role="listbox">
          {results.map((item, index) => {
            const added = selected.some((x) => x.id === item.id);
            return (
              <div key={item.id} role="option" aria-selected={index === highlight}
                className={`wp-result${index === highlight ? " on" : ""}${added ? " added" : ""}`}
                title={added ? t("已添加到引用") : t("添加到引用")}
                onMouseEnter={() => setHighlight(index)}
                onMouseDown={(e) => e.preventDefault()}
                onClick={() => { if (!added) addItem(item); }}>
                <div className="wp-result-main">
                  <div className="ellipsis wp-result-title">{item.title}</div>
                  <div className="secondary ellipsis wp-result-sub">{[item.authors, item.year, item.venue].filter(Boolean).join(" · ")}</div>
                </div>
                {added ? <Check size={14} className="wp-result-icon added" /> : <Plus size={14} className="wp-result-icon" />}
              </div>
            );
          })}
          {results.length === 0 && <div className="wp-empty secondary">{query.trim() ? t("没有找到匹配的文献") : t("文献库中还没有可引用的文献")}</div>}
        </div>
      </div>
      <div className="wp-foot">
        <div className="wp-error ellipsis" title={error}>{error}</div>
        <button className="btn" onClick={cancel}>{t("取消")}</button>
        <button className={`btn ${selected.length === 0 && editing ? "danger" : "primary"}`} disabled={busy} onClick={submit}>
          {busy && <span className="spinner" />}
          {primaryLabel}
        </button>
      </div>
    </div>
  );
}
