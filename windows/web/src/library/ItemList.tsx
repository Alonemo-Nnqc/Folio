import { choiceAfter, choiceFromEarlier, columnsThatFit, fitColumns, resizeColumn, type ColumnChoice, type FitColumn } from "./columnFit";
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import { AppWindow, BookOpen, BookText, ChevronDown, ChevronRight, ChevronUp, Circle, CircleCheck, FilePen, FileText, Languages, Link2, ListChecks, NotebookText, Plus, Search, Share, Star, X } from "lucide-react";
import { FullTextTranslateIcon } from "../ui/icons";
import { call, on, inHost } from "../rpc";
import { t } from "../i18n";
import { filesOf, getState, LINK_KINDS, linkedPapers, linkShown, scopeGroupId, setSetting, setState, tagsOf, useStore, type Item, type LinkRow, type State } from "../store";
import { addMenu, citeMenu, emptyTrash, fileMenu, itemMenu, linkMenu, openItems, openNote, purgeItems, translate, unlink } from "../commands";
import { openMenu, openMenuAt, sep, type MenuEntry } from "../ui/menu";
import { SearchBox, Segmented } from "../ui/controls";
import { dragPointer, formatListDate, formatListDateShort } from "../ui/util";
import { dragOut, draggedItems, ITEMS_MIME, nativeDrag, setDraggingItems } from "./Sidebar";
import { percent, ReadingRingButton, statusName } from "../ui/ring";
import { toggleQuickLook } from "./QuickLook";

const ROW = 32;

const COLUMNS: { key: string; title: string; sort: string; width: number }[] = [
  { key: "title", title: "标题", sort: "title", width: 300 }, { key: "venue", title: "出版物", sort: "venue", width: 190 }, { key: "source", title: "来源", sort: "source", width: 140 }, { key: "authors", title: "作者", sort: "authors", width: 150 },
  { key: "year", title: "年份", sort: "year", width: 56 }, { key: "tags", title: "标签", sort: "tags", width: 130 }, { key: "dateAdded", title: "添加日期", sort: "dateAdded", width: 96 },
  { key: "type", title: "类型", sort: "type", width: 80 }, { key: "dateModified", title: "修改日期", sort: "dateModified", width: 96 }, { key: "doi", title: "DOI", sort: "doi", width: 140 }, { key: "publisher", title: "出版社", sort: "publisher", width: 140 },
  { key: "volume", title: "卷", sort: "volume", width: 56 }, { key: "issue", title: "期", sort: "issue", width: 56 }, { key: "pages", title: "页码", sort: "pages", width: 80 },
  { key: "readStatus", title: "阅读状态", sort: "readStatus", width: 64 }, { key: "rating", title: "评分", sort: "rating", width: 78 }, { key: "fileCount", title: "文件数", sort: "fileCount", width: 56 },
  { key: "citationKey", title: "引用键", sort: "citationKey", width: 140 },
  { key: "journalRank", title: "分区", sort: "journalRank", width: 72 }, { key: "impactFactor", title: "影响因子", sort: "impactFactor", width: 68 },
];

/** How narrow a column gets (the others: 60). */
const MINIMUM: Record<string, number> = { title: 160, venue: 84, authors: 64, year: 48, tags: 74, dateAdded: 72, dateModified: 72, volume: 48, issue: 48, fileCount: 48, readStatus: 52 };
const ELASTIC = new Set(["title", "venue", "authors", "source", "tags", "publisher", "doi", "citationKey"]);
const FIT: Record<string, FitColumn> = Object.fromEntries(COLUMNS.map((c) => [c.key, { id: c.key, minimum: Math.min(MINIMUM[c.key] ?? 60, c.width), natural: c.width, elastic: ELASTIC.has(c.key) }]));

/** The widths as they are kept (`v: 2`), or as an earlier version kept them. */
function choiceOf(kept: Record<string, number>): ColumnChoice {
  const { v, titleShare, ...widths } = kept;
  return v === 2 ? { widths, titleShare } : choiceFromEarlier(Object.values(FIT), kept);
}
const keepChoice = ({ widths, titleShare }: ColumnChoice) => setSetting("columnWidths", { v: 2, ...widths, ...(titleShare === undefined ? {} : { titleShare }) });

const dash = (v?: string | number | null) => (v === undefined || v === null || v === "" ? "—" : String(v));

function cellText(key: string, item: Item, s: State): string {
  switch (key) {
    case "source": return dash(item.source);
    case "authors": return dash(item.authorsList);
    case "year": return dash(item.year);
    case "dateAdded": return formatListDate(item.dateAdded);
    case "dateModified": return formatListDate(item.dateModified);
    case "type": return item.kind === "standalone" ? "—" : item.typeName;
    case "publisher": return dash(item.publisher);
    case "doi": return dash(item.doi);
    case "volume": return dash(item.volume);
    case "issue": return dash(item.issue);
    case "pages": return dash(item.pages);
    case "readStatus": return !item.tracksReading ? "—" : item.readStatus === 1 && s.reading[item.id]?.fraction ? percent(s.reading[item.id].fraction) : item.readStatusName;
    case "fileCount": return String(s.filesByItem[item.id]?.length ?? 0);
    case "citationKey": return dash(item.citationKey);
    case "journalRank": return dash(item.journalMetrics?.rank);
    case "impactFactor": return dash(item.journalMetrics?.impactFactor);
    default: return "";
  }
}

export function TranslationProgress({ itemId }: { itemId: string }) {
  const job = useStore((s) => s.jobs[itemId]);
  if (!job) return null;
  const fraction = Math.max(0, Math.min(1, job.fraction ?? 0));
  return (
    <span className="progress" title={t("翻译：%@", job.stage)}>
      <Languages size={12} />
      <span className="stage ellipsis">{job.stage}</span>
      <span className="track"><span className="fill" style={{ width: `${fraction * 100}%`, display: "block" }} /></span>
      <span className="tabular" style={{ width: 30, textAlign: "right" }}>{Math.round(fraction * 100)}%</span>
      <button title={t("取消翻译")} onClick={(e) => { e.stopPropagation(); call("translation.cancel", { item: itemId }); }}><X size={10} /></button>
    </span>
  );
}

/** "已翻译" after the title of a paper that already has a translation (issue #15); the tooltip names each one
 *  (双语对照 · Google …). Hidden while a translation runs, when the progress takes the room. */
export function TranslatedBadge({ itemId }: { itemId: string }) {
  const running = useStore((s) => !!s.jobs[itemId]);
  // 设置 ▸ 通用 ▸ 显示“已翻译”标签.
  const shown = useStore((s) => s.settings.showTranslatedBadge !== false);
  const names = useStore((s) => filesOf(s, itemId).filter((f) => f.translationKind).map((f) => f.title).join("、"));
  if (!shown || running || !names) return null;
  return <span className="translated-badge" title={t("已翻译：%@", names)}>{t("已翻译")}</span>;
}

/** The 出版物 column: the venue as plain text ("CVPR", "TPAMI"), then its ranks in a lighter grey. Ranks that do not fit are
 *  left out (they wrap onto a hidden line); the venue itself always shows, truncated if it must be. */
export function VenueBadges({ item }: { item: Item }) {
  const venue = item.venue;
  if (!venue) return <span className="venue-none">—</span>;
  return (
    <span className="venue-text" title={venue.tip}>
      {venue.badges.map((b) => <span key={b.kind + b.text} className={b.kind === "venue" ? undefined : "rank"}>{b.text}</span>)}
    </span>
  );
}

interface FlatRow { itemId: string; fileId?: string; note?: boolean; link?: LinkRow }
/** A row under a paper, not a paper of the list. */
const isChild = (row?: FlatRow) => !!row && !!(row.fileId || row.note || row.link);
const linkKey = (row: LinkRow) => `${row.itemId}:${row.kind}`;

let anchor: string | null = null;

export function ItemList({ leadInset, trailingInset, tabs }: { leadInset?: number; trailingInset?: number; tabs?: React.ReactNode }) {
  const rows = useStore((s) => s.rows);
  const scope = useStore((s) => s.scope);
  const groups = useStore((s) => s.groups);
  const tags = useStore((s) => s.tags);
  const selection = useStore((s) => s.selection);
  const fileSelection = useStore((s) => s.fileSelection);
  const expanded = useStore((s) => s.expanded);
  const filesByItem = useStore((s) => s.filesByItem);
  const items = useStore((s) => s.items);
  const noted = useStore((s) => s.noted);
  const files = useStore((s) => s.files);
  const itemTags = useStore((s) => s.itemTags);
  const references = useStore((s) => s.references);
  const related = useStore((s) => s.related);
  const expandedLinks = useStore((s) => s.expandedLinks);
  const link = useStore(linkShown);
  const dark = useStore((s) => s.dark);
  const searchText = useStore((s) => s.searchText);
  const wholeLibrary = useStore((s) => s.searchWholeLibrary);
  const includeFulltext = useStore((s) => s.includeFulltext);
  const sortColumn = useStore((s) => s.sortColumn);
  const sortAscending = useStore((s) => s.sortAscending);
  const multi = useStore((s) => s.multiSelect);
  const visible = useStore((s) => s.settings.visibleColumns as string[] | undefined) ?? ["title", "venue", "authors", "year", "tags", "dateAdded"];
  const widths = useStore((s) => s.settings.columnWidths as Record<string, number> | undefined) ?? {};
  const rings = useStore((s) => s.settings.showReadingRings !== false) && !multi && scope !== "trash";
  useStore((s) => s.reading);
  const state = getState();

  const scroller = useRef<HTMLDivElement>(null);
  const searchRef = useRef<HTMLInputElement>(null);
  const [scrollTop, setScrollTop] = useState(0);
  const [height, setHeight] = useState(600);
  const [insertion, setInsertion] = useState<number | null>(null);
  const [liveWidths, setLiveWidths] = useState<number[] | null>(null);
  const [searching, setSearching] = useState(searchText);
  /** The note row chosen: its item is the selection, the note row shows selected. */
  const [noteRow, setNoteRow] = useState<string | null>(null);
  const noteShown = noteRow !== null && selection.length === 1 && selection[0] === noteRow && !fileSelection;
  const previewNote = noteShown ? noteRow : null;
  useEffect(() => { setState({ quickLookNote: previewNote }); }, [previewNote]);
  const typing = useRef(false);

  useEffect(() => { if (!typing.current) setSearching(searchText); }, [searchText]);

  const asked = useMemo(() => visible.map((k) => FIT[k]).filter(Boolean), [visible]);
  // As on macOS: the columns always fill the list exactly (columnFit.ts), and those there is no room for are left out while
  // it is that narrow. The divider dragged follows the pointer (there is none at the list's right edge).
  const [viewWidth, setViewWidth] = useState(0);
  const [pinned, setPinned] = useState<string>();
  const room = Math.max(0, viewWidth - 12);
  const choice = useMemo(() => choiceOf(widths), [widths]);
  const shown = useMemo(() => (room > 0 ? columnsThatFit(asked, room, 0, pinned) : asked), [asked, room, pinned]);
  const columns = useMemo(() => shown.map((f) => COLUMNS.find((c) => c.key === f.id)!), [shown]);
  const fitted = useMemo(() => (room > 0 ? fitColumns(shown, room, choice) : shown.map((c) => c.natural)), [shown, room, choice]);
  /** The widths a drag ended with: nothing moves while the list stays as wide. */
  const held = useRef<{ shown: FitColumn[]; room: number; choice: string; widths: number[] } | null>(null);
  const keeps = held.current && held.current.shown === shown && held.current.room === room && held.current.choice === JSON.stringify(widths);
  const current = liveWidths ?? (keeps ? held.current!.widths : fitted);
  const widthOf = (key: string) => current[columns.findIndex((c) => c.key === key)] ?? FIT[key].natural;
  const titleStyle = { width: widthOf("title"), flex: "none" };
  const minWidth = 12 + columns.reduce((sum, c) => sum + widthOf(c.key), 0);

  const resizing = useRef(false);
  const keepWidths = (start: number[], end: number[]) => {
    if (end.some((w, i) => w !== start[i])) {
      keepChoice(choiceAfter(shown, start, end, room, choice));
      held.current = { shown, room, choice: JSON.stringify(getState().settings.columnWidths ?? {}), widths: end };
    }
    setLiveWidths(null);
  };
  const resizeColumnBy = (e: React.PointerEvent, index: number) => {
    const start = current;
    let latest = start;
    dragPointer(e, (dx) => { latest = resizeColumn(shown, start, index, Math.round(dx)); setLiveWidths(latest); }, () => {
      // The click that ends the drag over a header is not a sort.
      resizing.current = true;
      setTimeout(() => { resizing.current = false; }, 0);
      keepWidths(start, latest);
    });
  };
  /** A divider double-clicked: the column as wide as what it shows. */
  const fitToContent = (index: number) => {
    const key = columns[index].key;
    let widest = 0;
    scroller.current?.querySelectorAll<HTMLElement>(`[data-col="${key}"]`).forEach((cell) => {
      const text = key === "title" ? cell.querySelector<HTMLElement>(".ellipsis") : null, range = document.createRange();
      range.selectNodeContents(text ?? cell);
      const width = Math.max(range.getBoundingClientRect().width, text?.scrollWidth ?? 0);
      widest = Math.max(widest, width + (text ? text.getBoundingClientRect().left - cell.getBoundingClientRect().left + 24 : 18));
    });
    if (widest) keepWidths(current, resizeColumn(shown, current, index, Math.round(Math.min(widest, room * 0.6)) - current[index]));
  };

  const flat: FlatRow[] = useMemo(() => {
    const out: FlatRow[] = [];
    for (const id of rows) {
      out.push({ itemId: id });
      if (expanded.has(id)) {
        // A standalone file is the item itself; its note is still listed under it.
        if (items.get(id)?.kind !== "standalone") for (const f of filesByItem[id] ?? []) out.push({ itemId: id, fileId: f });
        if (noted.has(id)) out.push({ itemId: id, note: true });
        for (const kind of LINK_KINDS) {
          const papers = (kind === "reference" ? references : related)[id] ?? [];
          if (papers.length === 0) continue;
          out.push({ itemId: id, link: { itemId: id, kind } });
          if (expandedLinks.has(`${id}:${kind}`)) for (const relatedId of papers) out.push({ itemId: id, link: { itemId: id, kind, relatedId } });
        }
      }
    }
    return out;
  }, [rows, expanded, filesByItem, noted, items, references, related, expandedLinks]);

  const scopeName = scope === "all" ? t("所有文献") : scope === "recent" ? t("最近阅读") : scope === "unfiled" ? t("未分组") : scope === "trash" ? t("回收站")
    : scope.startsWith("status:") ? statusName(Number(scope.slice(7)))
    : scope.startsWith("group:") ? groups.get(scope.slice(6))?.name ?? "" : tags.find((tag) => `tag:${tag.id}` === scope)?.name ?? "";

  useLayoutEffect(() => {
    const el = scroller.current!;
    const measure = () => { setHeight(el.clientHeight); setViewWidth(el.clientWidth); };
    const observer = new ResizeObserver(measure);
    observer.observe(el);
    measure();
    return () => observer.disconnect();
  }, []);

  useEffect(() => on("focusSearch", () => { searchRef.current?.focus(); searchRef.current?.select(); }), []);
  useEffect(() => on("focusList", () => scroller.current?.focus({ preventScroll: true })), []);
  useEffect(() => on("reveal", (id: string) => {
    setSelection([id]);
    anchor = id;
    requestAnimationFrame(() => scrollToItem(id));
  }));

  // Papers were just added under a paper: its list of them opens.
  useEffect(() => on("links.expand", ({ item, kind }: LinkRow & { item: string }) => {
    const s = getState();
    setState({ expanded: new Set(s.expanded).add(item), expandedLinks: new Set(s.expandedLinks).add(`${item}:${kind}`) });
  }), []);

  function setSelection(ids: string[], file: string | null = null, row: LinkRow | null = null) {
    setState({ selection: ids, fileSelection: file, linkRow: row });
    call("library.select", { ids });
  }

  function scrollToItem(id: string) {
    const el = scroller.current;
    const index = (getState().rows.length, flatRef.current.findIndex((r) => r.itemId === id && !isChild(r)));
    if (!el || index < 0) return;
    const top = index * ROW, bottom = top + ROW, head = 28;
    if (top < el.scrollTop) el.scrollTop = top;
    else if (bottom + head > el.scrollTop + el.clientHeight) el.scrollTop = bottom + head - el.clientHeight;
  }
  const flatRef = useRef(flat);
  flatRef.current = flat;

  const clickRow = (e: React.MouseEvent, row: FlatRow) => {
    scroller.current?.focus({ preventScroll: true });
    if (row.note) { setSelection([row.itemId]); setNoteRow(row.itemId); setState({ inspectorPage: "notes" }); return; }
    setNoteRow(null);
    if (row.link) { setSelection([row.link.relatedId ?? row.itemId], null, row.link); return; }
    if (row.fileId) { setSelection([row.itemId], row.fileId); return; }
    const id = row.itemId;
    if (getState().multiSelect && !e.shiftKey) {
      // 多选: a click adds or removes, no Ctrl needed.
      const current = getState().selection;
      setSelection(current.includes(id) ? current.filter((x) => x !== id) : [...current, id]);
      anchor = id;
    } else if (e.shiftKey && anchor && rows.includes(anchor)) {
      const a = rows.indexOf(anchor), b = rows.indexOf(id);
      setSelection(rows.slice(Math.min(a, b), Math.max(a, b) + 1));
    } else if (e.ctrlKey) {
      setSelection(selection.includes(id) ? selection.filter((x) => x !== id) : [...selection, id]);
      anchor = id;
    } else if (selection.length <= 1 || !selection.includes(id) || !pendingDragSelect.current) {
      setSelection([id]);
      anchor = id;
    }
  };
  const pendingDragSelect = useRef(false);

  const openRow = (row: FlatRow) => {
    if (row.note) openNote(row.itemId);
    else if (row.link) { if (row.link.relatedId) openItems([row.link.relatedId]); else toggleLinks(row.link); }
    else if (row.fileId) call("file.open", { id: row.fileId });
    else call("item.open", { id: row.itemId });
  };

  const toggleExpanded = (id: string) => {
    const next = new Set(getState().expanded);
    if (!next.delete(id)) next.add(id);
    setState({ expanded: next });
  };

  const toggleLinks = (row: LinkRow, open?: boolean) => {
    const next = new Set(getState().expandedLinks);
    if (open ?? !next.has(linkKey(row))) next.add(linkKey(row)); else next.delete(linkKey(row));
    setState({ expandedLinks: next });
  };

  const onKeyDown = (e: React.KeyboardEvent) => {
    const ids = selection;
    const move = (delta: number) => {
      const current = link ? rows.indexOf(link.itemId) : ids.length ? rows.indexOf(ids[ids.length - 1]) : -1;
      const next = Math.max(0, Math.min(rows.length - 1, current + delta));
      const id = rows[next];
      if (!id) return;
      if (e.shiftKey && anchor) {
        const a = rows.indexOf(anchor);
        setSelection(rows.slice(Math.min(a, next), Math.max(a, next) + 1).sort((x, y) => rows.indexOf(x) - rows.indexOf(y)));
      } else { setSelection([id]); anchor = id; }
      requestAnimationFrame(() => scrollToItem(id));
    };
    switch (e.key) {
      case "ArrowDown": move(1); break;
      case "ArrowUp": move(-1); break;
      case "PageDown": move(Math.floor(height / ROW)); break;
      case "PageUp": move(-Math.floor(height / ROW)); break;
      case "Home": move(-rows.length); break;
      case "End": move(rows.length); break;
      case "ArrowRight": { if (link) { if (!link.relatedId) toggleLinks(link, true); break; } const next = new Set(expanded); ids.forEach((i) => next.add(i)); setState({ expanded: next }); break; }
      case "ArrowLeft": { if (link) { if (link.relatedId) setSelection([link.itemId], null, { itemId: link.itemId, kind: link.kind }); else if (expandedLinks.has(linkKey(link))) toggleLinks(link, false); else setSelection([link.itemId]); break; } const next = new Set(expanded); ids.forEach((i) => next.delete(i)); setState({ expanded: next }); break; }
      case "Enter": if (link && !link.relatedId) toggleLinks(link); else openItems(ids); break;
      case " ": toggleQuickLook(); break;
      case "c": case "C": if (!e.ctrlKey || e.shiftKey || e.altKey) return; copyFiles(selection, fileSelection); break;
      case "Escape": if (getState().multiSelect) setState({ multiSelect: false }); else return; break;
      case "a": if (e.ctrlKey) setSelection(rows); else return; break;
      case "Delete": case "Backspace": {
        if (ids.length === 0) return;
        // A row under 参考文献 is a link: deleting it takes the link away, never the paper.
        if (link) { unlink(link); break; }
        const group = scopeGroupId(scope);
        if (fileSelection && scope !== "trash") call("files.trash", { ids: [fileSelection] });
        else if (scope === "trash") purgeItems(ids);
        else if (group && !e.shiftKey) call("items.removeFromGroup", { ids, group });
        else call("items.trash", { ids });
        break;
      }
      default: return;
    }
    e.preventDefault();
    e.stopPropagation();
  };

  const columnsMenu = (e: React.MouseEvent) => {
    e.preventDefault();
    const entries: MenuEntry[] = COLUMNS.map((c) => ({
      label: c.title === "DOI" ? "DOI" : t(c.title), checked: visible.includes(c.key), disabled: c.key === "title",
      action: () => { setPinned(c.key); setSetting("visibleColumns", visible.includes(c.key) ? visible.filter((k) => k !== c.key) : [...visible, c.key]); },
    }));
    openMenu([...entries, sep, { label: t("恢复默认列宽"), action: () => keepChoice({ widths: {} }) }, { label: scope === "recent" ? t("按最近阅读时间排列") : t("按自定义顺序排列"), action: () => call("library.sort", { column: null, ascending: true }) }], e.clientX, e.clientY);
  };

  const canReorder = searchText.trim().length === 0 && scope !== "trash" && scope !== "recent";

  const insertionIndex = (e: React.DragEvent) => {
    const el = scroller.current!;
    const y = e.clientY - el.getBoundingClientRect().top + el.scrollTop - 28;
    let index = Math.round(y / ROW);
    index = Math.max(0, Math.min(flat.length, index));
    while (index < flat.length && isChild(flat[index])) index++;
    return index;
  };

  const first = Math.max(0, Math.floor((scrollTop - 28) / ROW) - 6);
  const last = Math.min(flat.length, Math.ceil((scrollTop + height) / ROW) + 6);

  const selectedSet = useMemo(() => new Set(selection), [selection]);

  const renderCell = useCallback((key: string, item: Item) => {
    if (key === "tags") {
      const s = getState();
      const list = tagsOf(s, item.id);
      return (
        <span className="tag-dots" title={list.map((x) => x.name).join("、") || undefined}>
          {list.slice(0, 1).map((tag) => <span key={tag.id} className="tag-dot"><i style={{ background: tag.color }} /><span>{tag.name}</span></span>)}
          {list.length > 1 && <span className="tag-more">+{list.length - 1}</span>}
        </span>
      );
    }
    if (key === "venue") return <VenueBadges item={item} />;
    // The longer date where it fits, else the short one ("11/25"): a narrow column does not cut it to "11月2…".
    if (key === "dateAdded" || key === "dateModified") {
      const ms = key === "dateAdded" ? item.dateAdded : item.dateModified;
      return <span className={new Date(ms).getFullYear() === new Date().getFullYear() ? "list-date" : "list-date earlier"}><span className="long">{formatListDate(ms)}</span><span className="short">{formatListDateShort(ms)}</span></span>;
    }
    if (key === "rating") return <span style={{ color: "var(--star)", display: "inline-flex", gap: 1 }}>{Array.from({ length: item.rating }, (_, i) => <Star key={i} size={11} fill="currentColor" />)}</span>;
    return cellText(key, item, getState());
  }, [dark, itemTags]);

  const emptyMessage = rows.length > 0 ? null : searchText.trim() ? t("没有匹配的文献") : scope === "trash" ? t("回收站是空的") : scope === "all" ? t("把 PDF 拖到这里，或点击工具栏上的 + 添加文献") : scope === "recent" ? t("在 Folio 中打开的文献会按最近阅读的时间排在这里") : t("这里还没有文献");

  return (
    <>
      <div className="titlebar-row drag" style={{ paddingLeft: leadInset || undefined, paddingRight: trailingInset ? trailingInset + 6 : undefined }}>
        <div className="list-title">
          <div className="name ellipsis">{scopeName}</div>
          <div className="count tabular">{t("%lld 项", rows.length)}</div>
        </div>
        <button className="glass-button" title={t("添加")} onClick={(e) => openMenuAt(e.currentTarget, addMenu())}><Plus size={18} /></button>
        <div className="glass-group">
          <button title={t("打开")} disabled={selection.length === 0} onClick={() => openItems(selection)}><BookOpen size={17} strokeWidth={1.7} /></button>
          <button title={t("翻译")} disabled={selection.length === 0} onClick={() => translate(selection)}><FullTextTranslateIcon size={17} /></button>
          <button title={t("引用与导出")} disabled={selection.length === 0} onClick={(e) => openMenuAt(e.currentTarget, citeMenu(selection))}><Share size={16} strokeWidth={1.7} /></button>
        </div>
        <button className={`glass-button${multi ? " on" : ""}`} title={multi ? t("退出多选（Esc）") : t("多选")} aria-pressed={multi}
          onClick={() => { setState({ multiSelect: !multi, fileSelection: null }); scroller.current?.focus({ preventScroll: true }); }}><ListChecks size={17} strokeWidth={1.7} /></button>
        <SearchBox inputRef={searchRef} value={searching} placeholder={t("搜索文献")} onChange={(v) => { typing.current = true; setSearching(v); call("library.search", { text: v }).finally(() => { typing.current = false; }); }} />
      </div>
      {tabs}
      {searchText.trim() && (
        <div className="scope-bar">
          <span className="secondary"><Search size={11} style={{ verticalAlign: -1 }} /> {t("搜索：")}</span>
          {scope === "all" ? <span>{t("所有文献")}</span> : (
            <Segmented value={wholeLibrary ? "all" : "current"} onChange={(v) => call("library.searchWhole", { on: v === "all" })} options={[{ value: "current", label: `「${scopeName}」` }, { value: "all", label: t("全部文献") }]} />
          )}
          <label className="checkbox" style={{ marginLeft: 10 }}><input type="checkbox" checked={includeFulltext} onChange={(e) => call("library.fulltext", { on: e.target.checked })} />{t("包含 PDF 全文")}</label>
        </div>
      )}
      <div ref={scroller} className="table" tabIndex={0} onKeyDown={onKeyDown} onScroll={(e) => setScrollTop(e.currentTarget.scrollTop)}
        onMouseDown={(e) => { if (e.target === e.currentTarget || (e.target as Element).classList.contains("table-inner")) setSelection([]); }}
        onContextMenu={(e) => {
          // The list's empty space: what can be added here (as the 添加 button offers), and selecting.
          const target = e.target as Element;
          if (target !== e.currentTarget && !target.classList.contains("table-inner") && !target.closest(".empty")) return;
          e.preventDefault();
          setSelection([]);
          openMenu(scope === "trash"
            ? [{ label: t("清空回收站"), disabled: rows.length === 0, action: emptyTrash }]
            : [...addMenu(), sep, { label: t("全选"), key: "Ctrl+A", disabled: rows.length === 0, action: () => setSelection(rows) }, { label: t("多选"), checked: multi, action: () => setState({ multiSelect: !multi }) }],
            e.clientX, e.clientY);
        }}
        onDragOver={(e) => {
          if (!(nativeDrag ? nativeDrag.items.length : e.dataTransfer.types.includes(ITEMS_MIME)) || !canReorder) return;
          e.preventDefault();
          e.dataTransfer.dropEffect = "link";
          setInsertion(insertionIndex(e));
        }}
        onDragLeave={(e) => { if (!e.currentTarget.contains(e.relatedTarget as Node)) setInsertion(null); }}
        onDrop={(e) => {
          setInsertion(null);
          const ids = draggedItems(e);
          if (!ids.length || !canReorder) return;
          e.preventDefault();
          e.stopPropagation();
          const index = insertionIndex(e);
          call("library.moveItems", { ids, index: flat.slice(0, index).filter((r) => !isChild(r)).length });
        }}>
        <div className="table-inner" style={{ height: 28 + flat.length * ROW + 8, minWidth }}>
          <div className="table-head" onContextMenu={columnsMenu}>
            {columns.map((c, index) => (
              <div key={c.key} className={`th${c.key === "title" ? " title" : ""}${index === columns.length - 1 ? " last" : ""}`} style={c.key === "title" ? titleStyle : { width: widthOf(c.key) }}
                onClick={() => { if (!resizing.current) call("library.sort", { column: c.sort, ascending: sortColumn === c.sort ? !sortAscending : true }); }}>
                <span className="ellipsis">{c.title === "DOI" ? "DOI" : t(c.title)}</span>
                {sortColumn === c.sort && (sortAscending ? <ChevronUp size={11} /> : <ChevronDown size={11} />)}
                {/* The last column ends at the list's edge: no divider there to drag. */}
                {index < columns.length - 1 && <span className="grip" onClick={(e) => e.stopPropagation()} onPointerDown={(e) => resizeColumnBy(e, index)} onDoubleClick={(e) => { e.stopPropagation(); fitToContent(index); }} />}
              </div>
            ))}
          </div>
          {flat.slice(first, last).map((row, i) => {
            const index = first + i;
            const item = items.get(row.itemId);
            if (!item) return null;
            const top = 28 + index * ROW;
            if (row.note) {
              return (
                <div key={`note:${row.itemId}`} className={`tr${noteShown && noteRow === row.itemId ? " selected" : ""}`} style={{ top, transform: "none" }}
                  title={t("双击在标签页中打开笔记")} onClick={(e) => clickRow(e, row)} onDoubleClick={() => openRow(row)}
                  onContextMenu={(e) => {
                    e.preventDefault();
                    clickRow(e, row);
                    openMenu([
                      { label: t("在标签页中打开"), icon: <AppWindow size={14} />, action: () => openNote(row.itemId) },
                      { label: t("导出笔记…"), icon: <Share size={14} />, action: () => call("note.export", { item: row.itemId }) },
                    ], e.clientX, e.clientY);
                  }}>
                  <span style={{ width: childInset(rings), flex: "none" }} />
                  <NotebookText size={14} className="secondary" style={{ flex: "none" }} />
                  <span className="td ellipsis" style={{ fontSize: 12, flex: "0 1 auto" }}>{t("笔记")}</span>
                  <span style={{ flex: 1 }} />
                </div>
              );
            }
            if (row.link) return <LinkRowView key={`${linkKey(row.link)}:${row.link.relatedId ?? ""}`} row={row.link} top={top}
              selected={!!link && linkKey(link) === linkKey(row.link) && link.relatedId === row.link.relatedId} open={expandedLinks.has(linkKey(row.link))}
              onToggle={() => toggleLinks(row.link!)} onSelect={(e) => clickRow(e, row)} onOpen={() => openRow(row)} trash={scope === "trash"} inset={childInset(rings)} />;
            if (row.fileId) {
              const file = files.get(row.fileId);
              if (!file) return null;
              return (
                <div key={row.fileId} className={`tr${fileSelection === row.fileId ? " selected" : ""}`} style={{ top, transform: "none" }} draggable
                  onDragStart={(e) => {
                    if (inHost) { e.preventDefault(); dragOut([file.id], []); return; }
                    e.dataTransfer.setData("DownloadURL", `application/octet-stream:${file.fileName}:${dragUrl(getState(), file.id)}`);
                  }} onClick={(e) => clickRow(e, row)} onDoubleClick={() => openRow(row)}
                  onMouseDown={(e) => { if (e.button === 1) e.preventDefault(); }} onAuxClick={(e) => { if (e.button === 1) { setSelection([row.itemId], row.fileId); setState({ quickLook: true }); } }}
                  onContextMenu={(e) => { e.preventDefault(); setSelection([row.itemId], row.fileId); openMenu(scope === "trash" ? itemMenu([row.itemId]) : fileMenu(file), e.clientX, e.clientY); }}>
                  <span style={{ width: childInset(rings), flex: "none" }} />
                  {file.isMarkdown ? <FilePen size={14} className="secondary" style={{ flex: "none" }} /> : <FileText size={14} className="secondary" style={{ flex: "none" }} />}
                  <span className="td ellipsis" style={{ fontSize: 12, flex: "0 1 auto" }} title={file.fileName}>{file.title}</span>
                  {items.get(row.itemId)?.defaultFileId === file.id && <span className="default-badge" aria-label={t("（默认）")}>{t("默认")}</span>}
                  <span style={{ flex: 1 }} />
                </div>
              );
            }
            const fileCount = filesByItem[item.id]?.length ?? 0;
            const standalone = item.kind === "standalone";
            return (
              <div key={item.id} className={`tr${selectedSet.has(item.id) && !fileSelection && !link && !(noteShown && noteRow === item.id) ? " selected" : ""}`} style={{ top }} draggable
                onAuxClick={(e) => { if (e.button === 1) { setSelection([item.id]); anchor = item.id; setState({ quickLook: true }); } }}
                onMouseDown={(e) => {
                  if (e.button === 1) e.preventDefault();
                  if (e.button === 0) { setNoteRow(null); if (link) setState({ linkRow: null }); }
                  if (multi) { pendingDragSelect.current = false; return; }
                  pendingDragSelect.current = selectedSet.has(item.id) && !e.shiftKey && !e.ctrlKey && e.button === 0;
                  if (!selectedSet.has(item.id) && e.button === 0 && !e.shiftKey && !e.ctrlKey) { setSelection([item.id]); anchor = item.id; }
                }}
                onMouseUp={(e) => { if (pendingDragSelect.current && e.button === 0) { pendingDragSelect.current = false; clickRow(e, row); } }}
                onClick={(e) => { if (multi || e.shiftKey || e.ctrlKey) clickRow(e, row); }}
                onDoubleClick={(e) => { if (!multi && !(e.target as Element).closest("button")) openRow(row); }}
                onContextMenu={(e) => {
                  e.preventDefault();
                  const ids = selectedSet.has(item.id) ? selection : [item.id];
                  if (!selectedSet.has(item.id)) { setSelection(ids); anchor = item.id; }
                  openMenu(itemMenu(ids), e.clientX, e.clientY);
                }}
                onDragStart={(e) => {
                  pendingDragSelect.current = false;
                  const ids = selectedSet.has(item.id) ? selection : [item.id];
                  if (!selectedSet.has(item.id)) setSelection(ids);
                  // Papers with files: dragged by Windows, so any program can take them (Explorer, a chat, a mail).
                  const out = ids.map((id) => dragFile(getState(), id)).filter((f): f is string => !!f);
                  if (inHost && out.length) { e.preventDefault(); dragOut(out, ids).finally(() => setInsertion(null)); return; }
                  setDraggingItems(true);
                  e.dataTransfer.setData(ITEMS_MIME, ids.join("\n"));
                  e.dataTransfer.effectAllowed = "copyLink";
                  const s = getState();
                  const first = filesOf(s, ids[0]).find((f) => f.isPdf);
                  // Dragging out to Explorer copies the paper.
                  if (first) e.dataTransfer.setData("DownloadURL", `application/pdf:${first.fileName}:${dragUrl(s, first.id)}`);
                }}
                onDragEnd={() => { setDraggingItems(false); setInsertion(null); }}>
                {columns.map((c) => {
                  if (c.key === "title") {
                    return (
                      <div key="title" data-col="title" className="td title" style={titleStyle}>
                        {(fileCount > 0 && !standalone) || noted.has(item.id) || !!references[item.id]?.length || !!related[item.id]?.length
                          ? <button className="disc" onClick={(e) => { e.stopPropagation(); toggleExpanded(item.id); }} onDoubleClick={(e) => e.stopPropagation()} onMouseDown={(e) => e.stopPropagation()}>{expanded.has(item.id) ? <ChevronDown size={12} /> : <ChevronRight size={12} />}</button>
                          : <span className="disc-space" />}
                        {rings && (item.tracksReading && !item.trashed ? <ReadingRingButton item={item} /> : <span className="ring-space" />)}
                        {multi
                          ? (selectedSet.has(item.id) ? <CircleCheck size={16} strokeWidth={2} className="check-on" style={{ flex: "none" }} /> : <Circle size={16} strokeWidth={1.5} className="secondary" style={{ flex: "none" }} />)
                          : isMarkdownItem(item, getState()) ? <FilePen size={16} strokeWidth={1.5} className="secondary" style={{ flex: "none" }} />
                          : <FileText size={16} strokeWidth={1.5} className="secondary" style={{ flex: "none" }} />}
                        {standalone && item.retrieving && <span className="spinner" />}
                        <span className="ellipsis" style={{ flex: "0 1 auto" }} title={item.title}>{item.title}</span>
                        {noted.has(item.id) && <NotebookText size={13} strokeWidth={1.6} className="note-mark" aria-label={t("有笔记")} />}
                        <TranslatedBadge itemId={item.id} />
                        <span style={{ flex: 1 }} />
                        <TranslationProgress itemId={item.id} />
                      </div>
                    );
                  }
                  return <div key={c.key} data-col={c.key} className={`td${c.key === "dateAdded" || c.key === "dateModified" || c.key === "fileCount" || c.key === "readStatus" ? " dim" : ""}`} style={{ width: widthOf(c.key) }} title={c.key === "tags" || c.key === "rating" || c.key === "venue" ? undefined : cellText(c.key, item, state)}>{renderCell(c.key, item)}</div>;
                })}
              </div>
            );
          })}
          {insertion !== null && <div className="insertion" style={{ top: 28 + insertion * ROW - 1 }} />}
        </div>
        {emptyMessage && <div className="empty">{scope === "all" && !searchText.trim() ? <><div className="big">{t("还没有文献")}</div><div>{emptyMessage}</div></> : <div>{emptyMessage}</div>}</div>}
      </div>
    </>
  );
}

/** Where the icon of a row under a paper is: below the first letter of the paper's title. Its arrow is below the paper's icon. */
const childInset = (rings: boolean) => (rings ? 78 : 50);

/** 参考文献（N） or 相关论文（N） under a paper, or one of the papers in it: 作者 · 年份 · 标题 (REF-03). */
function LinkRowView({ row, top, selected, open, trash, inset, onToggle, onSelect, onOpen }: {
  row: LinkRow; top: number; selected: boolean; open: boolean; trash: boolean; inset: number; onToggle: () => void; onSelect: (e: React.MouseEvent) => void; onOpen: () => void;
}) {
  const paper = useStore((s) => (row.relatedId ? s.items.get(row.relatedId) : undefined));
  const count = useStore((s) => linkedPapers(s, row.itemId, row.kind).length);
  const file = useStore((s) => (row.relatedId ? dragFile(s, row.relatedId) : undefined));
  if (row.relatedId && !paper) return null;
  const lead = paper ? [paper.authorsList, paper.year].filter(Boolean).join(" · ") : "";
  const Icon = row.kind === "reference" ? BookText : Link2;
  return (
    <div className={`tr${selected ? " selected" : ""}`} style={{ top, transform: "none" }} draggable={!!file}
      title={paper ? (file ? paper.title : t("%@\n还没有 PDF", paper.title)) : undefined}
      onClick={onSelect} onDoubleClick={(e) => { if (!(e.target as Element).closest("button")) onOpen(); }}
      onDragStart={(e) => { e.preventDefault(); if (inHost && file) dragOut([file], [paper!.id]); }}
      onMouseDown={(e) => { if (e.button === 1) e.preventDefault(); }} onAuxClick={(e) => { if (e.button === 1 && paper) { onSelect(e); setState({ quickLook: true }); } }}
      onContextMenu={(e) => { e.preventDefault(); onSelect(e); if (!trash) openMenu(linkMenu(row), e.clientX, e.clientY); }}>
      <span style={{ width: paper ? inset + 22 : inset - 23, flex: "none" }} />
      {!paper && <button className="disc" style={{ marginRight: 5 }} aria-label={open ? t("收起") : t("展开")} aria-expanded={open} onClick={(e) => { e.stopPropagation(); onToggle(); }}>{open ? <ChevronDown size={12} /> : <ChevronRight size={12} />}</button>}
      {paper ? <FileText size={14} className="secondary" style={{ flex: "none", opacity: file ? 1 : 0.5 }} /> : <Icon size={14} className="secondary" style={{ flex: "none" }} />}
      <span className="td ellipsis" style={{ fontSize: 12, flex: "0 1 auto" }}>
        {paper ? <>{lead && <span className="secondary">{lead} · </span>}{paper.title}</> : <>{row.kind === "reference" ? t("参考文献") : t("相关论文")}<span className="secondary" style={{ marginLeft: 8 }}>{count}</span></>}
      </span>
      <span style={{ flex: 1 }} />
    </div>
  );
}

/** A document written in Folio: a standalone item whose file is Markdown (MD-01). */
export function isMarkdownItem(item: Item, s: State) {
  if (item.kind !== "standalone" || !item.defaultFileId) return false;
  return !!s.files.get(item.defaultFileId)?.isMarkdown;
}

/** The file an item is dragged out as: the one it opens, else its first. */
function dragFile(s: State, itemId: string): string | undefined {
  const files = filesOf(s, itemId), id = s.items.get(itemId)?.defaultFileId;
  return files.find((f) => f.id === id)?.id ?? files[0]?.id;
}

/** Ctrl+C in the list, 拷贝文件: the files themselves, to paste into other programs. */
export function copyFiles(ids: string[], file?: string | null) {
  const s = getState();
  const out = file ? [file] : ids.map((id) => dragFile(s, id)).filter((f): f is string => !!f);
  if (out.length) call("files.copy", { ids: out });
}

function dragUrl(s: State, fileId: string) {
  const f = s.files.get(fileId);
  return f ? `https://folio.library/${f.path.split("/").map(encodeURIComponent).join("/")}` : "";
}

