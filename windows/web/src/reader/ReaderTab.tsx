import { useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import { ReadingRing } from "../ui/ring";
import { ChevronDown, ChevronUp, Columns2, ScanText, SquarePen, MessagesSquare, MoveHorizontal, NotebookPen, PanelRight, PanelRightDashed, PenLine, Printer, Search, StickyNote, X, ZoomIn, ZoomOut } from "lucide-react";
import { CustomizeToolbarSheet, toolbarIds } from "./toolbar";
import { call, on } from "../rpc";
import { t } from "../i18n";
import { FullTextTranslateIcon, TranslateIcon } from "../ui/icons";
import { filesOf, getState, setSetting, setState, useStore, veilFor, type FileRec, type Item } from "../store";
import { revealInLibrary, translate } from "../commands";
import { openMenu, openMenuAt, sep, type MenuEntry } from "../ui/menu";
import { askText, openSheet, Sheet } from "../ui/sheet";
import { LEAD_ROOM, PanelToggle, SidebarButtons, Splitter, TabBar, TOGGLE_ROOM } from "../library/LibraryPage";
import { isEntering, useMoving, usePanelPhase } from "../ui/slide";
import { NoteEditor } from "../library/Inspector";
import { ChatPanel, type ChatHandle } from "../chat/ChatPanel";
import { handleRequest } from "../rpc";
import { ReturnToTabsButton } from "../ui/detach";
import { TranslationProgress } from "../library/ItemList";
import { TranslatePopover, type Anchor, type Pinned } from "./SelectionTranslate";
import { AnnotationToolbar, SelectionToolbar } from "./SelectionToolbar";
import { AUTO_TRANSLATION_AUTHOR, annotationColorCatalog, colorHex, colorRule, isHex } from "./annotationColors";
import { barThickness, MarkupDock } from "./MarkupDock";
import { TOOLS, toolsShown } from "./markupTools";
import { NoteCard, pickColor, TextBoxField, type CardColor, type ThreadReply } from "./AnnotationEditors";
import { isChineseText } from "./textLanguage";

/** "Alt+D": the modifiers and the key, as 设置 stores 划词翻译's shortcut. */
export function shortcutOf(k: { code: string; ctrl: boolean; alt: boolean; shift: boolean }) {
  const key = k.code.replace(/^Key|^Digit/, "");
  return [k.ctrl && "Ctrl", k.alt && "Alt", k.shift && "Shift", key].filter(Boolean).join("+");
}

/** One iframe with the pdf.js page. */
class Pane {
  ready = false;
  pending: unknown[] = [];
  session: string | null = null;
  fileId: string | null;
  preview: string | null = null;
  frame: HTMLIFrameElement | null = null;
  constructor(fileId: string | null) { this.fileId = fileId; }
  send(command: unknown) {
    if (this.ready && this.frame?.contentWindow) this.frame.contentWindow.postMessage(command, location.origin);
    else this.pending.push(command);
  }
  onReady() {
    this.ready = true;
    for (const c of this.pending) this.frame?.contentWindow?.postMessage(c, location.origin);
    this.pending = [];
  }
}

/** Each tool's colours, its usual one first (as on the Mac): no black highlighter, no yellow pen. */
const PALETTES: Record<string, string[]> = {
  highlight: ["yellow", "green", "blue", "pink", "purple", "orange"], note: ["yellow", "green", "blue", "pink", "purple", "orange"],
  underline: ["red", "blue", "green", "purple", "orange", "black"], strike: ["black", "red", "blue", "green", "purple", "orange"],
  textbox: ["black", "red", "blue", "green", "purple", "orange"], ink: ["black", "red", "blue", "green", "purple", "orange"],
  rectangle: ["red", "blue", "green", "purple", "orange", "black"],
};
/** Whether dark reads better on this colour than white. */
const isLight = (hex: string) => {
  const [r, g, b] = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255);
  return 0.299 * r + 0.587 * g + 0.114 * b > 0.6;
};
const hexOfRgb = (rgb: number[]) => `#${rgb.map((x) => Math.round(x).toString(16).padStart(2, "0")).join("")}`.toUpperCase();
/** A note's or a text box's size, in points: an upright card, as on the Mac. */
const NOTE_SIZE = { width: 16, height: 19.2 };
const EMPTY_COLOR_RULES: Record<string, { enabled: boolean; meaning: string }> = {};
/** The tool that makes an annotation of a PDF type (for the colours offered when it is recoloured). */
const SUBTYPE_TOOL: Record<string, string> = { Highlight: "highlight", Underline: "underline", Squiggly: "underline", StrikeOut: "strike", Text: "note", FreeText: "textbox", Ink: "ink", Square: "rectangle" };
/** The pen's widths and the text box's sizes the tools' menus offer, in points. */
const INK_WIDTHS = [{ title: "细", width: 1 }, { title: "中", width: 2 }, { title: "粗", width: 3.5 }, { title: "特粗", width: 6 }];
export const TEXT_SIZES = [{ title: "小", size: 11 }, { title: "中", size: 13 }, { title: "大", size: 16 }, { title: "特大", size: 20 }];


/** The eraser's sizes (READER-30), as on the Mac: diameters 8, 16 and 32 pt; the ring is drawn in proportion. */
const ERASER_SIZES = [{ key: "small", title: "小", ring: 6 }, { key: "medium", title: "中", ring: 10 }, { key: "large", title: "大", ring: 15 }];


let labels: Record<string, string> | null = null;
export async function readerLabels() { return (labels ??= await call("reader.labels")); }

export interface ReaderApi {
  handleKey(e: { key: string; code: string; ctrl: boolean; alt: boolean; shift: boolean }): boolean;
  toggleSidebar(): void;
  toggleNotes(): void;
  checkForChanges(): void;
  focusPage(): void;
  flush(): void;
  /** The page shown (1-based), once known. */
  currentPage?(): number | undefined;
}
export const readers = new Map<string, ReaderApi>();

/** Readers the reading chat's tools reach (CHAT-12), by tab: what they show, a page with quoted words, a highlight. */
const chatTargets = new Map<string, (op: string, args: any) => Promise<unknown>>();
let lastChatTarget = "";
handleRequest("reader.chat", async (p) => {
  const target = chatTargets.get(p.reader) ?? chatTargets.get(lastChatTarget) ?? [...chatTargets.values()].pop();
  if (!target) return { none: true }; // The host asks the next window.
  try { return await target(p.op, p.args ?? {}); } catch (e: any) { return { error: e?.message ?? String(e) }; }
});

function PasswordSheet({ wrong, close }: { wrong: boolean; close: (v?: string) => void }) {
  const [value, setValue] = useState("");
  return (
    <Sheet title={t("这个 PDF 需要密码")} width={380} onEscape={() => close()} actions={<><button className="btn" onClick={() => close()}>{t("取消")}</button><button className="btn primary" onClick={() => close(value)}>{t("好")}</button></>}>
      {wrong && <div style={{ color: "var(--red)", fontSize: 12, marginBottom: 6 }}>{t("密码不正确")}</div>}
      <input className="field" type="password" autoFocus placeholder={t("密码")} value={value} onChange={(e) => setValue(e.target.value)} onKeyDown={(e) => { e.stopPropagation(); if (e.key === "Enter") close(value); }} />
    </Sheet>
  );
}

export function ReaderTab({ tabKey, fileId, page, quote, cite, visible }: { tabKey: string; fileId: string; page?: number; quote?: string; cite?: number; visible: boolean }) {
  const file = useStore((s) => s.files.get(fileId)) as FileRec | undefined;
  const item = useStore((s) => (file ? s.items.get(file.itemId) : undefined)) as Item | undefined;
  const job = useStore((s) => (file ? s.jobs[file.itemId] : undefined));
  const captionWidth = useStore((s) => s.captionWidth);
  const colors = useStore((s) => s.statics.annotationColors);
  const settings = useStore((s) => s.settings);
  const dark = useStore((s) => s.dark);
  const fileRef = useRef(file);
  // The reading chat (CHAT-01): its panel, and answers the page gives its tools.
  const chatRef = useRef<ChatHandle | null>(null);
  const viewerWaits = useRef(new Map<string, (reply: any) => void>());
  const rightTab = useStore((s) => (s.settings.readerRightTab === "chat" ? "chat" : "notes"));
  const [chatOpened, setChatOpened] = useState(false);
  useEffect(() => { if (rightTab === "chat") setChatOpened(true); }, [rightTab]);
  fileRef.current = file;

  const main = useMemo(() => new Pane(fileId), [fileId]);
  const [parallel, setParallel] = useState<Pane | null>(null);
  const parallelRef = useRef<Pane | null>(null);
  /** The highlights the reader lists, saved or not, for Export Highlights… (sent whenever its list changes). */
  const highlightsRef = useRef<{ page: number; text: string }[]>([]);
  parallelRef.current = parallel;
  const following = useRef<string | null>(null);

  const [tool, setTool] = useState("select");
  const shownTools = toolsShown(settings.markupBarHiddenTools, tool);
  // Each tool's colour, remembered from one paper to the next (as on the Mac); 默认高亮颜色 before 1.4 is the highlighter's.
  // 删除线 is black by default since 1.3.1: a red one from before (the old default) becomes black, once.
  useState(() => {
    try {
      if (localStorage.getItem("folio.strikeBlack")) return;
      localStorage.setItem("folio.strikeBlack", "1");
      const stored = getState().settings.annotationToolColors ?? {};
      if (stored.strike === "red") { const { strike, ...rest } = stored; setSetting("annotationToolColors", rest); }
    } catch {}
  });
  const [toolColors, setToolColors] = useState<Record<string, string>>(() => ({
    ...(settings.highlightColor ? { highlight: settings.highlightColor } : {}), ...(getState().settings.annotationToolColors ?? {}),
  }));
  const toolColorsRef = useRef(toolColors); toolColorsRef.current = toolColors;
  const toolRef = useRef(tool); toolRef.current = tool;
  const colorSettings = settings.annotationColorSettings ?? EMPTY_COLOR_RULES;
  const catalog = annotationColorCatalog(colors);
  const colorSettingsRef = useRef(colorSettings); colorSettingsRef.current = colorSettings;
  const catalogRef = useRef(catalog); catalogRef.current = catalog;
  const colorsRef = useRef(colors); colorsRef.current = colors;
  const colorEnabled = (keyOrHex: string) => colorRule(colorSettingsRef.current, colorHex(keyOrHex, colorsRef.current)).enabled;
  const colorRulePayload = () => catalogRef.current.map((c) => { const r = colorRule(colorSettingsRef.current, c.hex); return { hex: c.hex, name: c.name, enabled: r.enabled, meaning: r.meaning }; });
  const colorFor = (key: string) => {
    const palette = PALETTES[key];
    if (!palette) return "yellow";
    const chosen = toolColorsRef.current[key];
    if (chosen && (palette.includes(chosen) || isHex(chosen)) && colorEnabled(chosen)) return chosen;
    const own = palette.find((c) => colorEnabled(c));
    if (own) return own;
    const first = catalogRef.current.find((c) => colorRule(colorSettingsRef.current, c.hex).enabled);
    return first?.key ?? palette[0];
  };
  const colorRef = { get current() { return colorFor(toolRef.current); } };
  const hexOf = (key: string) => colorHex(key, colorsRef.current);
  const titleOf = (key: string) => (isHex(key) ? t("自定义颜色") : colors.find((c) => c.key === key)?.title ?? key);
  // Colours mixed with 自定义颜色…, newest first: every tool offers them after its own.
  const [customColors, setCustomColors] = useState<string[]>(() => (settings.annotationCustomColors ?? []).filter(isHex));
  const rememberCustom = (hex: string) => {
    const next = [hex, ...customColors.filter((c) => c.toUpperCase() !== hex.toUpperCase())].slice(0, 5);
    setCustomColors(next);
    setSetting("annotationCustomColors", next);
  };
  /** The colours a tool offers: its own, then the mixed ones, without the ones turned off in 设置. */
  const choicesFor = (key: string, _current?: string | null) => {
    const list = [...(PALETTES[key] ?? PALETTES.highlight), ...customColors].filter((c) => colorEnabled(c));
    return list.filter((c, i) => list.findIndex((x) => x.toUpperCase() === c.toUpperCase()) === i);
  };
  const cardPalette = (key: string, current?: string | null): CardColor[] => choicesFor(key, current).map((c) => ({ key: c, title: titleOf(c), hex: hexOf(c) }));
  /** 自定义颜色…: the system's picker; what is mixed is remembered for every tool. */
  const mix = (initial: string, apply: (hex: string) => void) => pickColor(hexOf(initial), (hex) => { rememberCustom(hex); apply(hex); });
  /** What the page is told about the tools: the chosen one, every tool's colour, the pen's width and the text size. */
  const toolCommand = (next: string) => ({
    cmd: "tool", tool: next, color: colorFor(next), eraserSize: eraserSizeRef.current,
    colors: Object.fromEntries(Object.keys(PALETTES).map((k) => [k, colorFor(k)])),
    inkWidth: getState().settings.inkLineWidth ?? 2, textSize: getState().settings.textBoxFontSize ?? 13,
    rectangleWidth: getState().settings.rectangleLineWidth ?? 2,
  });
  const [eraserSize, setEraserSize] = useState<string>(ERASER_SIZES.some((s) => s.key === settings.readerEraserSize) ? settings.readerEraserSize : "medium");
  const eraserSizeRef = useRef(eraserSize); eraserSizeRef.current = eraserSize;
  const sidebarVisible = useStore((s) => s.settings.readerSidebarVisible !== false);
  const visibleRef = useRef(visible);
  visibleRef.current = visible;
  const [sidebarWidth, setSidebarWidth] = useState<number>(settings.readerSidebarWidth ?? 220);
  const [notesVisible, setNotesVisible] = useState(false);
  // Never so narrow that its buttons would run under each other beside the window's own.
  const minNotesWidth = captionWidth + TOGGLE_ROOM + 140;
  const [chosenNotesWidth, setNotesWidth] = useState(() => captionWidth + TOGGLE_ROOM + 180);
  const notesWidth = Math.max(chosenNotesWidth, minNotesWidth);
  // 笔记 | 对话 as symbols (their word on hover) where the words have no room beside those buttons.
  const narrowTabs = notesWidth < captionWidth + TOGGLE_ROOM + 176;
  const [pageLabel, setPageLabel] = useState("");
  const shownPage = useRef<number | undefined>(undefined);
  const [query, setQuery] = useState("");
  const [searchOpen, setSearchOpen] = useState(false);
  const [findCount, setFindCount] = useState("");
  const searchRef = useRef<HTMLInputElement>(null);
  const noteBox = useRef<{ focus: () => void } | null>(null);
  const selection = useRef<any>(null);
  const pageCount = useRef(0);
  const [editor, setEditorState] = useState<EditorState | null>(null);
  const editorRef = useRef<EditorState | null>(null);
  editorRef.current = editor;
  /** The card or the text box being written stays with its place on the page: the page says where it is as it scrolls
   *  and zooms (`tracked`). */
  const trackedPane = useRef<Pane | null>(null);
  const setEditor = (next: EditorState | null, track?: { pane: Pane; page: number; rect: number[] }) => {
    editorRef.current = next;
    setEditorState(next);
    if (track) { trackedPane.current = track.pane; track.pane.send({ cmd: "track", page: track.page, rect: track.rect, key: next?.id }); }
    else if (!next && trackedPane.current) { trackedPane.current.send({ cmd: "track" }); trackedPane.current = null; }
  };
  const [selectionBar, setSelectionBar] = useState<{ pane: Pane; anchor: Anchor; text: string; pages: any[]; page: number; translate: boolean } | null>(null);
  /** The bar of a clicked markup annotation (highlight, underline, strikethrough): where it is in the window and what the
   *  page said about it (in the page's own coordinates, as the annotation editor takes it). */
  const [annotationBar, setAnnotationBar] = useState<{ pane: Pane; anchor: Anchor; data: any } | null>(null);
  // 选中文字后点“添加评论”: the page names the new annotation temporarily; its card waits for its real id, which the
  // app's markup answer may arrive before or after the page's comment message.
  const pendingComments = useRef<{ pane: Pane; message: any }[]>([]);
  const resolvedIds = useRef(new Map<string, string>());
  const [translation, setTranslation] = useState<{ anchor: Anchor; text: string; page: number } | null>(null);
  // Dragged off its selection, the 划词翻译 window stays where it was put, and later selections are translated in it (SEL-21).
  const [pinned, setPinned] = useState<Pinned | null>(null);
  const pinnedRef = useRef(pinned);
  pinnedRef.current = pinned;
  const autoTranslate = useRef(0);
  const [opened, setOpened] = useState(false);

  // A tab left alone has no page until it is first shown.
  useEffect(() => { if (visible && !opened) setOpened(true); }, [visible, opened]);

  const send = (command: unknown) => main.send(command);
  const sendBoth = (command: unknown) => { main.send(command); parallelRef.current?.send(command); };

  const applyTool = (next: string) => {
    // A tool ends 编辑 PDF 文字: annotating and editing the text are not done at once.
    if (editingRef.current) setEditing(false);
    setSelectionBar(null);
    setAnnotationBar(null);
    setTool(next);
    toolRef.current = next;
    main.send(toolCommand(next));
    // A tool chosen with its shortcut brings 标记工具栏, so what is chosen can be seen (as on the Mac).
    if (next !== "select" && !markupRef.current) setMarkup(true);
  };
  // 标记工具栏 (as in Preview on the Mac): the tools, drawn in one colour, over the top of the pages; the chosen tool's
  // colour is in the well at its end. Remembered from one paper to the next.
  const [markupShown, setMarkupShown] = useState(() => localStorage.getItem("readerMarkupBar") === "1");
  const markupRef = useRef(markupShown);
  const setMarkup = (on: boolean) => {
    markupRef.current = on;
    setMarkupShown(on);
    localStorage.setItem("readerMarkupBar", on ? "1" : "0");
    // Hiding the bar puts the tool down.
    if (!on && toolRef.current !== "select") applyTool("select");
  };
  /** A tool's colour from now on (remembered from one paper to the next). */
  const keepColor = (key: string, value: string) => {
    const next = { ...toolColorsRef.current, [key]: value };
    toolColorsRef.current = next;
    setToolColors(next);
    setSetting("annotationToolColors", next);
  };
  /** A colour chosen in a tool's menu: the tool takes it, and is chosen. */
  const chooseColor = (key: string, value: string) => { keepColor(key, value); applyTool(key); };
  /** A row of a tool's or an annotation's colours, as circles; the last, many-coloured one mixes a colour of one's own. */
  const colorRow = (key: string, current: string | null | undefined, pick: (color: string) => void): MenuEntry => ({
    kind: "row", label: t("颜色"), choices: [
      ...choicesFor(key, current).map((c) => ({ title: titleOf(c), look: { color: hexOf(c) }, selected: c === current, action: () => pick(c) })),
      { title: t("自定义颜色…"), look: { custom: true as const }, action: () => mix(current ?? "yellow", pick) },
    ],
  });
  /** A tool's menu: its colours, and the pen's width, the text size or the eraser's size, each shown as it looks. */
  const toolMenu = (key: string): MenuEntry[] => {
    if (key === "eraser") return eraserMenu();
    const palette = PALETTES[key];
    if (!palette) return [];
    const tip = TOOLS.find((x) => x.key === key)?.tip ?? "";
    const current = colorFor(key);
    const entries: MenuEntry[] = [{ kind: "title", label: key === "textbox" ? t("文字颜色") : t("%@颜色", t(tip)) }, colorRow(key, current, (c) => chooseColor(key, c))];
    if (key === "ink" || key === "rectangle") {
      const setting = key === "ink" ? "inkLineWidth" : "rectangleLineWidth";
      const width = getState().settings[setting] ?? 2;
      entries.push(sep, { kind: "title", label: t("粗细") }, { kind: "row", label: t("粗细"), choices: INK_WIDTHS.map((w) => ({
        title: t(w.title), look: { dot: w.width * 2 + 2, color: hexOf(current) }, selected: width === w.width,
        action: () => { setSetting(setting, w.width); setTimeout(() => applyTool(key)); },
      })) });
    }
    if (key === "textbox") {
      const size = getState().settings.textBoxFontSize ?? 13;
      entries.push(sep, { kind: "title", label: t("字号") }, { kind: "row", label: t("字号"), choices: TEXT_SIZES.map((x) => ({
        title: `${t(x.title)}（${x.size} pt）`, look: { letter: x.size - 1 }, selected: size === x.size,
        action: () => { setSetting("textBoxFontSize", x.size); setTimeout(() => applyTool("textbox")); },
      })) });
    }
    return entries;
  };
  // 编辑 PDF 文字 (EDIT-01).
  const [editing, setEditingState] = useState(false);
  const editingRef = useRef(false);
  const setEditing = (on: boolean) => {
    editingRef.current = on;
    setEditingState(on);
    if (on) { setSelectionBar(null); setAnnotationBar(null); setTool("select"); toolRef.current = "select"; main.send(toolCommand("select")); }
    main.send({ cmd: "editMode", on });
  };
  /** A size is chosen to erase with: the eraser becomes the tool, and the size is remembered. */
  const chooseEraserSize = (size: string) => {
    setEraserSize(size);
    eraserSizeRef.current = size;
    setSetting("readerEraserSize", size);
    applyTool("eraser");
  };
  const eraserMenu = (): MenuEntry[] => [{ kind: "title", label: t("橡皮擦大小") }, { kind: "row", label: t("橡皮擦大小"), choices: ERASER_SIZES.map((s) => ({
    title: t(s.title), look: { ring: s.ring * 1.6 }, selected: s.key === eraserSizeRef.current, action: () => chooseEraserSize(s.key),
  })) }, sep, { label: t("按 [ 或 ] 调整大小"), disabled: true }];
  const zoom = (value: string) => sendBoth({ cmd: "zoom", value });
  const layout = (value: "single" | "twoUp") => { sendBoth({ cmd: "layout", value }); setSetting("readerLayout", value); };
  const step = (value: string) => send({ cmd: "step", value });
  const showSidebarTab = (value: string) => {
    if (!sidebarVisible) toggleSidebar();
    send({ cmd: "sidebarTab", value });
  };
  const toggleSidebar = () => setSetting("readerSidebarVisible", getState().settings.readerSidebarVisible === false);

  const goToPage = async () => {
    const text = await askText(t("前往页面"), pageCount.current > 0 ? t("页码（1–%lld）", pageCount.current) : t("页码"), "", t("前往"));
    const n = parseInt(text?.trim() ?? "", 10);
    if (n >= 1) send({ cmd: "goto", page: pageCount.current > 0 ? Math.min(n, pageCount.current) : n });
  };

  const focusSearch = () => { setSearchOpen(true); requestAnimationFrame(() => { searchRef.current?.focus(); searchRef.current?.select(); }); };
  const find = (previous: boolean) => { if (!query) focusSearch(); else send({ cmd: "find", query, previous }); };

  const addToNote = async (text: string, pageNumber: number) => {
    const f = fileRef.current;
    if (!f) return;
    setNotesVisible(true);
    const current = (await call<string>("note.get", { item: f.itemId })).trimEnd();
    const addition = t("%@\n> —— 第 %lld 页", "> " + text.replace(/\n/g, "\n> "), pageNumber);
    await call("note.set", { item: f.itemId, text: (current ? current + "\n\n" + addition : addition) + "\n" });
    call("toast.show", { message: t("已添加到笔记"), icon: "note" });
    requestAnimationFrame(() => noteBox.current?.focus());
  };
  const addSelectionToNote = () => {
    const sel = selection.current;
    if (!sel?.text) { call("toast.show", { message: t("先选中要摘录的文字"), icon: "info" }); return; }
    addToNote(sel.text, sel.pages?.[0]?.page ?? 1);
  };
  const copyAsCitation = (text: string, pageNumber: number) => {
    const it = fileRef.current && getState().items.get(fileRef.current.itemId);
    let reference = "";
    if (it?.kind === "regular") {
      const first = it.authors[0]?.family;
      const author = !first ? "" : it.authors.length > 1 ? `${first} et al.` : first;
      reference = [author, it.year].filter(Boolean).join(", ");
    }
    const citation = reference ? `${reference}, p. ${pageNumber}` : `p. ${pageNumber}`;
    call("shell.copy", { text: t("“%1$@”（%2$@）", text, citation) });
    call("toast.show", { message: t("已拷贝为引用"), icon: "cite" });
  };

  // MARK: 划词翻译

  /** A rectangle of the page in the iframe, in this window's coordinates. */
  const toWindow = (pane: Pane, r: Anchor): Anchor => {
    const f = pane.frame?.getBoundingClientRect();
    const dx = f?.left ?? 0, dy = f?.top ?? 0;
    return { left: r.left + dx, top: r.top + dy, right: r.right + dx, bottom: r.bottom + dy };
  };
  const openTranslation = (anchor: Anchor, text: string, page: number) => {
    clearTimeout(autoTranslate.current);
    setSelectionBar(null);
    setAnnotationBar(null);
    setTranslation({ anchor, text, page });
  };
  const addTranslationToNote = async (source: string, translated: string, pageNumber: number) => {
    const f = fileRef.current;
    if (!f) return;
    setNotesVisible(true);
    const current = (await call<string>("note.get", { item: f.itemId })).trimEnd();
    const addition = t("%@\n> —— 第 %lld 页", "> " + source.replace(/\n/g, "\n> "), pageNumber) + "\n\n" + translated;
    await call("note.set", { item: f.itemId, text: (current ? current + "\n\n" + addition : addition) + "\n" });
    call("toast.show", { message: t("已添加到笔记"), icon: "note" });
  };
  const onSelectionDone = (pane: Pane, m: any) => {
    const s = getState().settings;
    if (toolRef.current !== "select" || !m.rect || !m.end || !m.text) return;
    setAnnotationBar(null);
    const anchor = toWindow(pane, m.rect);
    const page = m.pages?.[0]?.page ?? 1;
    const enabled = s.selectionTranslationEnabled !== false;
    clearTimeout(autoTranslate.current);
    if (enabled && s.selectionTranslationTrigger === "automatic") {
      // A double or triple click is still under way: wait for the selection to settle.
      setSelectionBar(null);
      autoTranslate.current = window.setTimeout(() => openTranslation(anchor, m.text, page), 220);
      return;
    }
    setSelectionBar({
      pane, anchor, text: m.text, pages: m.pages ?? [], page,
      translate: enabled && (s.selectionTranslationTrigger ?? "button") === "button",
    });
  };
  const applyMarkupFromBar = (bar: NonNullable<typeof selectionBar>, subtype: string, color?: string, comment = false) => {
    if (color) {
      keepColor(SUBTYPE_TOOL[subtype] ?? "highlight", color);
      // Keep the iframe's tool colours in step, so H and the context menu reuse the chosen colour.
      bar.pane.send(toolCommand(toolRef.current));
    }
    bar.pane.send({ cmd: "markSelection", subtype, color, comment, found: { text: bar.text, pages: bar.pages } });
    setSelectionBar(null);
    clearTimeout(autoTranslate.current);
  };
  const addTextBoxFromSelection = (bar: NonNullable<typeof selectionBar>) => {
    bar.pane.send({ cmd: "textboxAtSelection", found: { text: bar.text, pages: bar.pages }, color: colorFor("textbox"),
      textSize: getState().settings.textBoxFontSize ?? 13 });
    setSelectionBar(null);
    clearTimeout(autoTranslate.current);
  };

  // MARK: Parallel reading

  const openPane = async (pane: Pane, target: FileRec | null, previewPath: string | null) => {
    const lbl = await readerLabels();
    const s = getState();
    const common = { labels: lbl, layout: s.settings.readerLayout === "twoUp" ? "twoUp" : "single", author: s.settings.annotationAuthor ?? "", colorRules: colorRulePayload() };
    if (previewPath) {
      const r = await call("reader.openPreview", { path: previewPath });
      pane.session = r.session; pane.preview = previewPath;
      pane.send({ cmd: "open", url: r.url, zoom: "fitWidth", ...common });
    } else if (target) {
      const r = await call("reader.openFile", { file: target.id });
      pane.session = r.session; pane.fileId = target.id;
      const isMain = pane === main;
      // 设置 ▸ 阅读 ▸ 记住每篇论文的阅读位置 off: every paper opens at its top, at the usual zoom.
      const st = isMain && s.settings.rememberReadingPosition !== false ? r.state : null;
      pane.send({
        cmd: "open", url: r.url, page: (isMain ? page : undefined) ?? st?.page, scale: page === undefined ? st?.scale : undefined, top: page === undefined ? st?.top : undefined, left: page === undefined ? st?.left : undefined,
        zoom: s.settings.readerZoom === "actualSize" && isMain ? "actualSize" : "fitWidth", ...common,
      });
    }
  };

  const closeParallel = () => {
    following.current = null;
    const p = parallelRef.current;
    if (p?.session) call("reader.close", { session: p.session });
    setParallel(null);
  };

  const showParallel = (target: FileRec | null, previewPath: string | null) => {
    const p = parallelRef.current;
    if (p?.session) call("reader.close", { session: p.session });
    const pane = new Pane(target?.id ?? null);
    parallelRef.current = pane;
    setParallel(pane);
    openPane(pane, target, previewPath);
    pane.send({ cmd: "sidebar", visible: false });
    pane.send({ cmd: "insets", top: 86, sidebarTop: 0 });
    pane.send({ cmd: "theme", dark: getState().dark });
  };

  /** The newest translation, plain before side by side; from a translation, its original. */
  const translationFile = (): FileRec | undefined => {
    const f = fileRef.current;
    if (!f) return undefined;
    const s = getState();
    const files = filesOf(s, f.itemId);
    if (f.translationOf) return files.find((x) => x.id === f.translationOf);
    const list = files.filter((x) => x.translationOf === f.id).sort((a, b) => b.dateAdded - a.dateAdded);
    return list.find((x) => x.translationKind === "mono") ?? list[0];
  };

  const toggleParallel = () => {
    if (parallelRef.current) { closeParallel(); return; }
    const f = fileRef.current;
    if (!f) return;
    const running = getState().jobs[f.itemId];
    const translation = translationFile();
    if (!translation && running?.preview) {
      following.current = running.preview;
      showParallel(null, running.preview);
      return;
    }
    if (!translation) { call("toast.show", { message: t("这篇论文还没有译文。可以先\"翻译全文\""), icon: "translate" }); return; }
    showParallel(translation, null);
  };

  // 边翻边看: while this paper is being translated, 对照阅读 shows the pages done so far; when the translation is filed it switches to it.
  useEffect(() => {
    if (!following.current || !parallelRef.current) return;
    if (job?.preview) {
      if (job.preview !== following.current) { following.current = job.preview; showParallel(null, job.preview); following.current = job.preview; }
    } else if (!job) {
      const finished = translationFile();
      closeParallel();
      if (finished) showParallel(finished, null);
    }
  }, [job?.preview, !!job]);

  // MARK: Messages from the pages

  const applyResult = async (pane: Pane, result: any) => {
    if (!result) return;
    if (result.cmd === "reloadCurrent") {
      const url = pane.preview ? await call("reader.previewUrl", { path: pane.preview }) : await call("reader.url", { session: pane.session });
      pane.send({ cmd: "reload", url });
    } else if (result.cmd === "pageChanged") {
      // 编辑 PDF 文字: only that page is read again and drawn again.
      const url = pane.preview ? await call("reader.previewUrl", { path: pane.preview }) : await call("reader.url", { session: pane.session });
      pane.send({ cmd: "pageChanged", page: result.page, url });
    } else pane.send(result);
  };

  /** Adds a reply (child annotation) under a note or markup annotation, through the PDF writer. */
  const addAnnotationReply = async (pane: Pane, parent: { id: string; page: number; colorKey?: string | null }, text: string): Promise<ThreadReply | null> => {
    if (!pane.session || !text.trim()) return null;
    const temp = `pending-${crypto.randomUUID().replace(/-/g, "")}`;
    const color = parent.colorKey ?? colorFor("highlight");
    try {
      const res = await call<any>("reader.addReply", { session: pane.session, page: parent.page, parentId: parent.id, temp, color, contents: text });
      const id = res?.map?.find((x: any) => x.temp === temp)?.id;
      if (!id) return null;
      pane.send({ cmd: "addEntry", temp, page: parent.page, subtype: "Text", color, contents: text, parentId: parent.id });
      applyResult(pane, res);
      return { id, contents: text, author: getState().settings.annotationAuthor ?? "", modified: Date.now(), colorKey: color, translation: false };
    } catch (e: any) {
      call("toast.show", { message: t("添加批注失败：%@", e?.message ?? String(e)), icon: "warning" });
      return null;
    }
  };

  /** Opens an annotation for writing: a text box in place, anything else on its card. */
  const editAnnotation = (pane: Pane, m: any) => {
    const frame = pane.frame?.getBoundingClientRect();
    const fx = frame?.left ?? 0, fy = frame?.top ?? 0;
    if (m.subtype === "FreeText" && m.box) {
      const scale = m.scale ?? 1, inset = 2 * scale;
      const colorKey = m.colorKey && (isHex(m.colorKey) || colors.some((c) => c.key === m.colorKey)) ? m.colorKey : hexOfRgb(m.textRgb ?? [0, 0, 0]);
      pane.send({ cmd: "editingBox", id: m.id, page: m.page });
      const widthPt = Math.max(m.box.width - 2 * inset, 8) / scale;
      setEditor({ kind: "text", id: m.id, left: fx + m.box.left + inset, top: fy + m.box.top + inset, width: widthPt * scale, widthPt, scale,
        size: m.fontSize ?? 12, colorKey, palette: cardPalette("textbox", colorKey), text: m.contents ?? "",
        done: (text, box, style) => {
          pane.send({ cmd: "editingBox", id: null, page: m.page });
          if (!text.trim()) { removeAnnotation(pane, m, false); return; }
          const moved = style.moved.dx !== 0 || style.moved.dy !== 0;
          if (text === (m.contents ?? "") && !style.changed && !moved) return;
          // The box keeps its width and top (where it was dragged); its height follows the text.
          const s = style.scale, dx = style.moved.dx, dy = -style.moved.dy;
          const height = box.height / s + 4;
          const rect = [m.rect[0] + dx, m.rect[3] + dy - height, m.rect[2] + dx, m.rect[3] + dy];
          const change = { contents: text, rect, ...(style.changed ? { color: style.colorKey, fontSize: style.size } : {}) };
          pane.send({ cmd: "modifyEntry", page: m.page, id: m.id, ...change });
          call("reader.modify", { session: pane.session, page: m.page, id: m.id, ...change }).then((r) => applyResult(pane, r));
        } }, { pane, page: m.page, rect: [m.rect[0] + 2, m.rect[3] - 2, m.rect[0] + 2, m.rect[3] - 2] });
      return;
    }
    const kind = SUBTYPE_TOOL[m.subtype] ?? "highlight";
    // The card stands beside the annotation, and stays with it.
    const anchor = m.anchor
      ? { left: fx + m.anchor.left, top: fy + m.anchor.top, right: fx + m.anchor.right, bottom: fy + m.anchor.bottom }
      : { left: fx + (m.clientX ?? 0), top: fy + (m.clientY ?? 0), right: fx + (m.clientX ?? 0), bottom: fy + (m.clientY ?? 0) };
    const original = m.contents ?? "";
    let shown = original;
    const replies: ThreadReply[] = (m.replies ?? []).map((r: any) => ({
      id: r.id, contents: r.contents ?? "", author: r.author, modified: r.modified, colorKey: r.colorKey,
      translation: r.translation === true || r.author === AUTO_TRANSLATION_AUTHOR,
    }));
    setEditor({ kind: "note", id: m.id, page: m.page, anchor, text: original, quote: m.subtype === "Text" ? undefined : (m.quoted ?? ""),
      author: m.author, date: shortDate(m.modified), colorKey: m.colorKey, tool: kind, replies,
      onColor: (key) => setAnnotationColor(pane, m, key),
      onText: (text) => {
        // The note shows whether it has words as they are typed; the change is recorded once, when the card closes.
        if (m.subtype !== "Text" || !text.trim() === !shown.trim()) return;
        shown = text;
        pane.send({ cmd: "modifyEntry", silent: true, page: m.page, id: m.id, contents: text });
      },
      onReplyText: (id, text) => {
        const reply = replies.find((r) => r.id === id);
        if (!reply || reply.contents === text) return;
        reply.contents = text;
        setContents(pane, { id, page: m.page, subtype: "Text" }, text);
      },
      onReplyDelete: (id) => {
        const index = replies.findIndex((r) => r.id === id);
        if (index < 0) return;
        replies.splice(index, 1);
        setEditorState((cur) => (cur && cur.kind === "note" && cur.id === m.id ? { ...cur, replies: [...replies] } : cur));
        removeAnnotation(pane, { id, page: m.page, parentId: m.id }, false);
      },
      onReplyAdd: async (text) => {
        const added = await addAnnotationReply(pane, m, text);
        if (!added) return false;
        replies.push(added);
        setEditorState((cur) => (cur && cur.kind === "note" && cur.id === m.id ? { ...cur, replies: [...replies] } : cur));
        return true;
      },
      onDelete: () => removeAnnotation(pane, m, false),
      done: (text) => {
        if (shown !== original) pane.send({ cmd: "modifyEntry", silent: true, page: m.page, id: m.id, contents: original });
        if (text !== original) setContents(pane, m, text);
      } }, m.rect ? { pane, page: m.page, rect: m.rect } : undefined);
  };

  const setContents = (pane: Pane, m: any, text: string) => {
    pane.send({ cmd: "modifyEntry", page: m.page, id: m.id, contents: text });
    call("reader.modify", { session: pane.session, page: m.page, id: m.id, contents: text }).then((r) => applyResult(pane, r));
  };
  const setAnnotationColor = (pane: Pane, m: any, key: string) => {
    pane.send({ cmd: "modifyEntry", page: m.page, id: m.id, color: key });
    call("reader.modify", { session: pane.session, page: m.page, id: m.id, color: key }).then((r) => applyResult(pane, r));
  };
  const removeAnnotation = (pane: Pane, m: any, pageUpdated: boolean) => {
    // What is being written about it goes with it.
    if (editorRef.current?.id === m.id) setEditor(null);
    setAnnotationBar((cur) => (cur && cur.pane === pane && cur.data.id === m.id ? null : cur));
    if (!pageUpdated) pane.send({ cmd: "removeEntry", page: m.page, id: m.id });
    call("reader.remove", { session: pane.session, page: m.page, id: m.id }).then((r) => applyResult(pane, r));
  };

  // MARK: The bar of a clicked highlight / underline / strikethrough

  const annotationFromMessage = (pane: Pane, m: any) => {
    const frame = pane.frame?.getBoundingClientRect();
    const anchor = m.anchor
      ? toWindow(pane, m.anchor)
      : (() => { const x = (frame?.left ?? 0) + (m.clientX ?? 0), y = (frame?.top ?? 0) + (m.clientY ?? 0); return { left: x, top: y, right: x, bottom: y }; })();
    clearTimeout(autoTranslate.current);
    setSelectionBar(null);
    setAnnotationBar({ pane, anchor, data: { ...m } });
  };
  const recolorAnnotation = (bar: NonNullable<typeof annotationBar>, key: string) => {
    keepColor(SUBTYPE_TOOL[bar.data.subtype] ?? "highlight", key);
    bar.pane.send(toolCommand(toolRef.current));
    setAnnotationColor(bar.pane, bar.data, key);
    setAnnotationBar((cur) => (cur && cur.pane === bar.pane && cur.data.id === bar.data.id ? { ...cur, data: { ...cur.data, colorKey: key } } : cur));
  };
  const retypeAnnotation = (bar: NonNullable<typeof annotationBar>, subtype: string) => {
    if (bar.data.subtype === subtype) return;
    bar.pane.send({ cmd: "modifyEntry", page: bar.data.page, id: bar.data.id, subtype });
    call("reader.modify", { session: bar.pane.session, page: bar.data.page, id: bar.data.id, subtype }).then((r) => applyResult(bar.pane, r));
    setAnnotationBar((cur) => (cur && cur.pane === bar.pane && cur.data.id === bar.data.id ? { ...cur, data: { ...cur.data, subtype } } : cur));
  };
  const clearAnnotationComment = (bar: NonNullable<typeof annotationBar>) => {
    if (!bar.data.contents) return;
    bar.pane.send({ cmd: "modifyEntry", page: bar.data.page, id: bar.data.id, contents: "" });
    call("reader.modify", { session: bar.pane.session, page: bar.data.page, id: bar.data.id, contents: "" }).then((r) => applyResult(bar.pane, r));
    setAnnotationBar((cur) => (cur && cur.pane === bar.pane && cur.data.id === bar.data.id ? { ...cur, data: { ...cur.data, contents: "" } } : cur));
  };
  const openAnnotationComment = (bar: NonNullable<typeof annotationBar>) => {
    setAnnotationBar(null);
    editAnnotation(bar.pane, bar.data);
  };
  const copyAnnotationText = (bar: NonNullable<typeof annotationBar>) => {
    const text = bar.data.quoted || bar.data.contents;
    if (text) call("shell.copy", { text });
  };
  const addAnnotationToNote = (bar: NonNullable<typeof annotationBar>) => {
    const text = bar.data.quoted || bar.data.contents;
    if (!text) return;
    setAnnotationBar(null);
    addToNote(text, bar.data.page);
  };
  const deleteAnnotation = (bar: NonNullable<typeof annotationBar>) => {
    setAnnotationBar(null);
    removeAnnotation(bar.pane, bar.data, false);
  };

  const contextMenu = (pane: Pane, m: any) => {
    const rect = pane.frame?.getBoundingClientRect();
    const x = (rect?.left ?? 0) + m.clientX, y = (rect?.top ?? 0) + m.clientY;
    let entries: MenuEntry[] = [];
    if (m.kind === "eraser") {
      openMenu(eraserMenu(), x, y);
      return;
    }
    if (m.kind === "annotation") {
      const textual = m.subtype === "Text" || m.subtype === "FreeText";
      const contents = m.contents ?? "";
      const text = m.quoted || contents;
      entries = [
        colorRow(SUBTYPE_TOOL[m.subtype] ?? "highlight", m.colorKey, (key) => setAnnotationColor(pane, m, key)),
        sep,
        { label: m.subtype === "FreeText" ? t("编辑文字") : textual ? t("打开便签") : contents ? t("编辑评论…") : t("添加评论…"), action: () => editAnnotation(pane, m) },
        ...(text ? [{ label: t("添加到笔记"), action: () => addToNote(text, m.page) } as MenuEntry, { label: t("拷贝文字"), action: () => call("shell.copy", { text }) } as MenuEntry] : []),
        sep,
        { label: t("删除批注"), action: () => removeAnnotation(pane, m, false) },
      ];
    } else if (m.kind === "selection") {
      const text: string = m.text;
      const pageNumber = m.pages?.[0]?.page ?? 1;
      const anchor = m.rect ? toWindow(pane, m.rect) : { left: x, top: y, right: x, bottom: y };
      entries = [
        { label: t("翻译"), action: () => openTranslation(anchor, text, pageNumber) },
        { label: t("问智能体"), key: "Ctrl+L", action: () => askAgent(text, pageNumber, false) },
        { label: t("让智能体解释"), action: () => askAgent(text, pageNumber, true) },
        sep,
        { label: t("拷贝"), action: () => call("shell.copy", { text }) },
        { label: t("拷贝为引用"), action: () => copyAsCitation(text, pageNumber) },
        sep,
        ...([["Highlight", "高亮"], ["Underline", "下划线"], ["StrikeOut", "删除线"]] as const).map(([subtype, title]) => ({ label: t(title), action: () => pane.send({ cmd: "markSelection", subtype }) })),
        sep,
        { label: t("添加到笔记"), action: () => addToNote(text, pageNumber) },
      ];
    } else if (m.kind === "page") {
      entries = pageMenu();
    }
    if (entries.length) openMenu(entries, x, y);
  };

  const pageMenu = (): MenuEntry[] => [
    { label: t("放大"), key: "Ctrl+=", action: () => zoom("in") },
    { label: t("缩小"), key: "Ctrl+-", action: () => zoom("out") },
    { label: t("实际大小"), key: "Ctrl+0", action: () => zoom("page-actual") },
    { label: t("适合页宽"), key: "Ctrl+9", action: () => zoom("page-width") },
    sep,
    { label: t("单页连续"), checked: getState().settings.readerLayout !== "twoUp", action: () => layout("single") },
    { label: t("双页连续"), checked: getState().settings.readerLayout === "twoUp", action: () => layout("twoUp") },
  ];

  const viewMenu = (): MenuEntry[] => {
    const f = fileRef.current;
    return [
      ...pageMenu(),
      sep,
      { label: t("阅读边栏"), submenu: [
        { label: t("缩略图"), key: "Ctrl+Alt+2", action: () => showSidebarTab("thumbnails") }, { label: t("目录"), key: "Ctrl+Alt+3", action: () => showSidebarTab("outline") },
        { label: t("批注"), key: "Ctrl+Alt+4", action: () => showSidebarTab("annotations") }, { label: t("查找结果"), key: "Ctrl+Alt+5", action: () => showSidebarTab("hits") },
      ] },
      { label: t("前往"), submenu: [
        { label: t("上一页"), key: "Ctrl+Alt+↑", action: () => step("previous") }, { label: t("下一页"), key: "Ctrl+Alt+↓", action: () => step("next") },
        { label: t("第一页"), action: () => step("first") }, { label: t("最后一页"), action: () => step("last") }, sep,
        { label: t("后退"), key: "Alt+←", action: () => send({ cmd: "history", value: "back" }) }, { label: t("前进"), key: "Alt+→", action: () => send({ cmd: "history", value: "forward" }) }, sep,
        { label: t("前往页面…"), key: "Ctrl+Alt+G", action: goToPage },
      ] },
      sep,
      { label: t("添加到笔记"), key: "Ctrl+Alt+M", action: addSelectionToNote },
      // As the Mac's Annotations ▸ Export Highlights…: Markdown, each with its page.
      ...(f ? [{ label: t("导出高亮…"), disabled: highlightsRef.current.length === 0, action: () => call("reader.exportHighlights", { file: f.id, highlights: highlightsRef.current }) } as MenuEntry] : []),
      { label: t("自定义工具栏…"), action: () => customizeToolbarRef.current() },
      { label: t("打印…"), key: "Ctrl+P", action: () => send({ cmd: "print" }) },
      ...(f ? [{ label: t("在文献库中显示"), action: () => revealInLibrary(f.itemId) } as MenuEntry] : []),
      ...(f ? [{ label: t("在资源管理器中显示"), action: () => call("file.reveal", { id: f.id }) } as MenuEntry] : []),
    ];
  };

  const translateMenu = (): MenuEntry[] => {
    const f = fileRef.current;
    if (!f) return [];
    const running = !!getState().jobs[f.itemId];
    return [
      ...(f.isPdf && !f.translationOf ? [{ label: t("翻译全文…"), disabled: running, action: () => translate([f.itemId], f) } as MenuEntry] : []),
      { label: t("对照阅读"), checked: !!parallelRef.current, action: toggleParallel },
      { label: t("取消翻译"), disabled: !running, action: () => call("translation.cancel", { item: f.itemId }) },
    ];
  };

  /** A new highlight with 高亮自动翻译 on: translate its words and hang the translation under it as a reply. */
  const translateHighlight = async (pane: Pane, target: { id: string; page: number; color: string; text: string }) => {
    if (!pane.session || isChineseText(target.text)) return;
    try {
      const tr = await call<{ ok: boolean; text: string }>("translation.selection", { text: target.text });
      if (!tr?.ok || !String(tr.text ?? "").trim()) {
        call("toast.show", { message: t("高亮翻译失败：%@", tr?.text || t("服务没有返回译文")), icon: "warning" });
        return;
      }
      if (!pane.session) return;
      const temp = `pending-${crypto.randomUUID().replace(/-/g, "")}`;
      const res = await call<any>("reader.addReply", { session: pane.session, page: target.page, parentId: target.id, temp, color: target.color, contents: tr.text, kind: "translation" });
      const id = res?.map?.find((x: any) => x.temp === temp)?.id;
      if (!id) return;
      pane.send({ cmd: "addEntry", temp, page: target.page, subtype: "Text", color: target.color, contents: tr.text, parentId: target.id, author: AUTO_TRANSLATION_AUTHOR });
      applyResult(pane, res);
    } catch (e: any) {
      call("toast.show", { message: t("高亮翻译失败：%@", e?.message ?? String(e)), icon: "warning" });
    }
  };

  const handle = async (pane: Pane, m: any) => {
    switch (m.type) {
      case "ready":
        pane.onReady();
        // The sidebar opens on the page last chosen (缩略图、目录或批注).
        if (pane === main) pane.send({ cmd: "sidebarPane", value: getState().settings.readerSidebarTab ?? "thumbnails" });
        break;
      case "sidebarTab":
        if (pane === main && m.pane !== "hits") setSetting("readerSidebarTab", m.pane);
        break;
      case "error":
        if (m.fatal) call("toast.show", { message: m.name === "PasswordException" ? t("这个 PDF 需要密码") : t("无法打开这个 PDF"), icon: "warning" });
        else if (m.renderFailure) call("toast.show", { message: t("无法绘制 PDF 的第 %lld 页。请重新打开文件后重试。", m.page), icon: "warning" });
        break;
      case "password": {
        const value = await openSheet<string>((close) => <PasswordSheet wrong={!!m.wrong} close={close} />);
        pane.send({ cmd: "password", request: m.request, value: value ?? null });
        break;
      }
      case "loaded": if (pane === main) pageCount.current = m.pages; break;
      case "highlights": if (pane === main) highlightsRef.current = m.items ?? []; break;
      case "page": if (pane === main && m.pages > 0) { shownPage.current = m.page; pageCount.current = m.pages; noteSeen(m.page, m.pages); setPageLabel(t("第 %lld / %lld 页", m.page, m.pages)); } break;
      case "position":
        if (pane === main && pane.fileId) call("reader.savePosition", { file: pane.fileId, page: m.page, left: m.left ?? 0, top: m.top ?? 0, scale: m.scale ?? 1, autoScale: m.autoScale ?? true, pages: pageCount.current || undefined, viewed: visibleRef.current });
        break;
      case "scroll": (pane === main ? parallelRef.current : main)?.send({ cmd: "scrollTo", page: m.page, fraction: m.fraction }); break;
      case "zoomed": (pane === main ? parallelRef.current : main)?.send({ cmd: "syncZoom", factor: m.factor, page: m.page, fraction: m.fraction, xFraction: m.xFraction }); break;
      case "chatDone": viewerWaits.current.get(m.req)?.(m); viewerWaits.current.delete(m.req); break;
      case "selection":
        selection.current = m.text ? m : null;
        if (!m.text) { setSelectionBar(null); clearTimeout(autoTranslate.current); }
        else { setAnnotationBar(null); if (m.done) onSelectionDone(pane, m); }
        break;
      case "pointerDown":
        setSelectionBar(null);
        setAnnotationBar(null);
        if (!pinnedRef.current) setTranslation(null);
        clearTimeout(autoTranslate.current);
        // The service's connection is opened (and its token fetched) while the text is being chosen (SEL-20).
        call("translation.prewarm").catch(() => {});
        break;
      case "viewMoved": setSelectionBar(null); setAnnotationBar(null); break;
      case "translateSelection":
        if (m.rect) openTranslation(toWindow(pane, m.rect), m.text, m.page ?? 1);
        break;
      case "markup":
        call("reader.markup", { session: pane.session, subtype: m.subtype, color: m.color ?? colorRef.current, pages: m.pages }).then((r) => {
          for (const x of r?.map ?? []) resolvedIds.current.set(x.temp, x.id);
          applyResult(pane, r);
          // A comment asked for while the selection was marked: its card opens once the page has the annotation's real id.
          const rest: typeof pendingComments.current = [];
          for (const item of pendingComments.current) {
            const id = item.message.id && resolvedIds.current.get(item.message.id);
            if (item.pane === pane && id) {
              resolvedIds.current.delete(item.message.id);
              editAnnotation(pane, { ...item.message, id });
            } else rest.push(item);
          }
          pendingComments.current = rest;
          const first = m.pages?.[0];
          const highlightId = r?.map?.find((x: any) => x.temp === first?.temp)?.id;
          const s = getState().settings;
          const text = String(m.text ?? "");
          if (m.subtype === "Highlight" && highlightId && text.trim() && s.highlightAutoTranslate === true && s.selectionTranslationEnabled !== false) {
            void translateHighlight(pane, { id: highlightId, page: first.page ?? 1, color: m.color ?? colorFor("highlight"), text });
          }
        });
        break;
      case "annotationClick": annotationFromMessage(pane, m); break;
      case "annotationReplies": {
        setAnnotationBar((cur) => (cur && cur.pane === pane && cur.data.id === m.parentId ? { ...cur, data: { ...cur.data, replies: m.replies ?? [] } } : cur));
        const cur = editorRef.current;
        if (cur && cur.kind === "note" && cur.id === m.parentId) setEditorState({ ...cur, replies: m.replies ?? [] });
        break;
      }
      case "annotationComment": {
        const id = resolvedIds.current.get(m.id);
        if (id) {
          resolvedIds.current.delete(m.id);
          editAnnotation(pane, { ...m, id });
        } else pendingComments.current.push({ pane, message: m });
        break;
      }
      case "needBlocks":
        call("reader.textBlocks", { session: pane.session, page: m.page })
          .then((blocks) => pane.send({ cmd: "textBlocks", page: m.page, blocks }))
          .catch((e) => {
            pane.send({ cmd: "textBlocks", page: m.page, blocks: [] });
            call("toast.show", { message: t("无法读取第 %lld 页的文字：%@", m.page, e?.message ?? String(e)), icon: "warning" });
          });
        break;
      // A paragraph edited in place: its changes go to the app as they are typed, and it is written when it is left.
      case "paragraph":
        call(`reader.${m.op}`, { session: pane.session, ...m.args })
          .then((result) => pane.send({ cmd: "paragraphResult", req: m.req, result }))
          .catch((e) => pane.send({ cmd: "paragraphResult", req: m.req, error: e?.message ?? String(e) }));
        break;
      case "paragraphCommit":
        call("reader.paragraphCommit", { session: pane.session, id: m.id })
          .then((r) => (r ? applyResult(pane, r) : pane.send({ cmd: "paragraphSettled", page: m.page })))
          .catch((e) => {
            call("toast.show", { message: t("无法修改这段文字：%@", e?.message ?? String(e)), icon: "warning" });
            pane.send({ cmd: "paragraphSettled", page: m.page });
          });
        break;
      case "editRefused": call("toast.show", { message: t("这里不能编辑：%@", m.reason), icon: "warning" }); break;
      case "leaveEditing": if (editingRef.current) setEditing(false); break;
      case "erase":
        if (editorRef.current && m.ids?.includes(editorRef.current.id)) setEditor(null);
        setAnnotationBar((cur) => (cur && cur.pane === pane && m.ids?.includes(cur.data.id) ? null : cur));
        call("reader.erase", { session: pane.session, page: m.page, ids: m.ids, paths: m.paths, radius: m.radius, results: m.results }).then((r) => applyResult(pane, r)); break;
      case "eraserStep": {
        const index = ERASER_SIZES.findIndex((s) => s.key === eraserSizeRef.current);
        const next = ERASER_SIZES[Math.min(Math.max(index + m.step, 0), ERASER_SIZES.length - 1)];
        if (next.key !== eraserSizeRef.current) chooseEraserSize(next.key);
        break;
      }
      case "ink": call("reader.ink", { session: pane.session, page: m.page, color: m.color ?? colorRef.current, width: m.width ?? 2, strokes: m.strokes, temp: m.temp }).then((r) => applyResult(pane, r)); break;
      case "rectangle":
        // Selected at once, with its handles, when the select tool comes back after placing (as on the Mac).
        if (getState().settings.returnToSelectAfterPlacing !== false) {
          applyTool("select");
          pane.send({ cmd: "selectAnnotation", page: m.page, id: m.temp });
        }
        call("reader.rectangle", { session: pane.session, page: m.page, color: m.color ?? colorFor("rectangle"), width: m.width ?? 2, rect: m.rect, temp: m.temp }).then((r) => applyResult(pane, r));
        break;
      case "annotationResized":
        setAnnotationBar(null);
        call("reader.modify", { session: pane.session, page: m.page, id: m.id, rect: m.rect }).then((r) => applyResult(pane, r)); break;
      case "note": {
        // The note is put down at once, where it was clicked, and its card opens beside it. It stays, written in or not
        // (as on the Mac); it is recorded for 撤销 once, with its words, when the card closes.
        if (getState().settings.returnToSelectAfterPlacing !== false) applyTool("select");
        const frame = pane.frame?.getBoundingClientRect();
        const scale = m.scale ?? 1;
        const { width: w, height: h } = NOTE_SIZE;
        const rect = [m.x - w / 2, m.y - h / 2, m.x + w / 2, m.y + h / 2];
        const draft = `pending-${crypto.randomUUID().replace(/-/g, "")}`;
        let color: string = m.color ?? colorFor("note");
        let written = false;
        pane.send({ cmd: "addEntry", silent: true, temp: draft, page: m.page, subtype: "Text", rect, color, contents: "" });
        const cx = (frame?.left ?? 0) + m.clientX, cy = (frame?.top ?? 0) + m.clientY;
        setEditor({ kind: "note", id: draft, page: m.page, anchor: { left: cx - (w / 2) * scale, top: cy - (h / 2) * scale, right: cx + (w / 2) * scale, bottom: cy + (h / 2) * scale },
          text: "", colorKey: color, tool: "note", author: settings.annotationAuthor ?? "", date: shortDate(new Date()),
          onColor: (key) => { color = key; keepColor("note", key); pane.send({ cmd: "modifyEntry", silent: true, page: m.page, id: draft, color: key }); },
          onText: (text) => {
            if (!!text.trim() === written) return;
            written = !!text.trim();
            pane.send({ cmd: "modifyEntry", silent: true, page: m.page, id: draft, contents: text });
          },
          onDelete: () => pane.send({ cmd: "removeEntry", silent: true, page: m.page, id: draft }),
          done: (text) => {
            pane.send({ cmd: "removeEntry", silent: true, page: m.page, id: draft });
            const temp = `pending-${crypto.randomUUID().replace(/-/g, "")}`;
            pane.send({ cmd: "addEntry", temp, page: m.page, subtype: "Text", rect, color, contents: text });
            call("reader.addText", { session: pane.session, page: m.page, subtype: "Text", rect, color, contents: text, temp }).then((res) => applyResult(pane, res));
          } }, { pane, page: m.page, rect });
        break;
      }
      case "textbox": {
        // Written in place: the field starts where the click was (the first line's middle there) and widens as it is typed.
        if (getState().settings.returnToSelectAfterPlacing !== false) applyTool("select");
        const frame = pane.frame?.getBoundingClientRect();
        const size = m.textSize ?? 13, scale = m.scale ?? 1, color = m.color ?? colorFor("textbox");
        const line = size * 1.22;
        const id = `new-text-${Date.now()}`;
        setEditor({ kind: "text", id, left: (frame?.left ?? 0) + m.clientX, top: (frame?.top ?? 0) + m.clientY - (line / 2) * scale, scale,
          size, colorKey: color, palette: cardPalette("textbox", color), text: "", done: (text, box, style) => {
            // A colour or size chosen on the bar is the text box's from now on.
            if (style.changed) {
              keepColor("textbox", style.colorKey);
              setSetting("textBoxFontSize", style.size);
              setTimeout(() => main.send(toolCommand(toolRef.current)));
            }
            if (!text.trim()) return;
            // Where it was dragged to (page points), from where it was put.
            const s = style.scale, dx = style.moved.dx, dy = -style.moved.dy;
            const width = box.width / s + 6, height = box.height / s + 4;
            const top = m.y + line / 2 + 2 + dy;
            const r = [m.x - 2 + dx, top - height, m.x - 2 + dx + width, top];
            const temp = `pending-${crypto.randomUUID().replace(/-/g, "")}`;
            pane.send({ cmd: "addEntry", temp, page: m.page, subtype: "FreeText", rect: r, color: style.colorKey, contents: text, fontSize: style.size });
            call("reader.addText", { session: pane.session, page: m.page, subtype: "FreeText", rect: r, color: style.colorKey, contents: text, fontSize: style.size, temp }).then((res) => applyResult(pane, res));
          } }, { pane, page: m.page, rect: [m.x, m.y + line / 2, m.x, m.y + line / 2] });
        break;
      }
      case "annotationEdit": setAnnotationBar(null); editAnnotation(pane, m); break;
      case "tracked": {
        const current = editorRef.current;
        if (!current || current.id !== m.key) break;
        const frame = pane.frame?.getBoundingClientRect();
        const fx = frame?.left ?? 0, fy = frame?.top ?? 0;
        const anchor = { left: fx + m.anchor.left, top: fy + m.anchor.top, right: fx + m.anchor.right, bottom: fy + m.anchor.bottom };
        if (current.kind === "note") setEditorState({ ...current, anchor });
        else setEditorState({ ...current, left: anchor.left, top: anchor.top, scale: m.scale, width: current.widthPt ? current.widthPt * m.scale : undefined });
        break;
      }
      case "annotationDelete": removeAnnotation(pane, m, true); break;
      case "annotationMoved":
        setAnnotationBar(null);
        call("reader.modify", { session: pane.session, page: m.page, id: m.id, dx: m.dx, dy: m.dy }).then((r) => applyResult(pane, r)); break;
      case "contextMenu":
        setSelectionBar(null);
        setAnnotationBar(null);
        contextMenu(pane, m); break;
      case "findCount": if (pane === main) setFindCount(m.total > 0 ? `${m.current}/${m.total}` : ""); break;
      case "toolReset": applyTool("select"); break;
      case "key": window.dispatchEvent(new CustomEvent("folio-key", { detail: { key: m.key, code: m.code, ctrl: m.ctrl, alt: m.alt, shift: m.shift } })); break;
      case "link": call("shell.open", { target: m.url }); break;
      case "sidebarWidth":
        if (pane === main) { setSidebarWidth(m.width); clearTimeout(saveWidth.current); saveWidth.current = window.setTimeout(() => setSetting("readerSidebarWidth", m.width), 300); }
        break;
    }
  };
  const saveWidth = useRef(0);
  const handleRef = useRef(handle);
  handleRef.current = handle;

  useEffect(() => {
    const listener = (e: MessageEvent) => {
      const m = e.data?.folioReader;
      if (!m) return;
      if (e.source === main.frame?.contentWindow) handleRef.current(main, m);
      else if (parallelRef.current && e.source === parallelRef.current.frame?.contentWindow) handleRef.current(parallelRef.current, m);
    };
    window.addEventListener("message", listener);
    return () => window.removeEventListener("message", listener);
  }, [main]);

  // First load.
  useEffect(() => {
    if (!opened || !file) return;
    main.send({ cmd: "theme", dark: getState().dark });
    main.send({ cmd: "insets", top: 86, sidebarTop: 52, sidebarWidth });
    main.send({ cmd: "sidebar", visible: getState().settings.readerSidebarVisible !== false, animate: false });
    main.send({ cmd: "shadows", on: getState().settings.readerPageShadows });
    main.send(toolCommand("select"));
    openPane(main, file, null);
    return () => {
      main.send({ cmd: "flushPosition" });
      if (main.session) call("reader.close", { session: main.session });
      if (parallelRef.current?.session) call("reader.close", { session: parallelRef.current.session });
    };
  }, [opened]);

  const sidebarMounted = useRef(false);
  useEffect(() => {
    if (!sidebarMounted.current) { sidebarMounted.current = true; return; }
    if (!opened) return;
    main.send({ cmd: "sidebar", visible: sidebarVisible, animate: visibleRef.current });
  }, [sidebarVisible]);

  useEffect(() => { main.send({ cmd: "theme", dark }); parallelRef.current?.send({ cmd: "theme", dark }); }, [dark]);
  useEffect(() => { main.send({ cmd: "shadows", on: settings.readerPageShadows }); }, [settings.readerPageShadows]);
  useEffect(() => { main.send({ cmd: "tooltips", on: settings.showAnnotationTooltips !== false }); }, [settings.showAnnotationTooltips]);
  // 批注颜色与含义: the sidebar's filters and the tools' colours follow 设置 at once.
  useEffect(() => {
    if (!opened) return;
    const rules = { cmd: "colorRules", colors: colorRulePayload() };
    main.send(rules);
    parallelRef.current?.send(rules);
    const next = toolCommand(toolRef.current);
    main.send(next);
    parallelRef.current?.send(next);
  }, [colorSettings, colors, opened]);
  // 背景透明度: the grey around the pages and the reader's sidebar let the desktop through.
  const surface = veilFor(getState().statics.translucency ? settings.backgroundTranslucency ?? 0 : 0);
  useEffect(() => { main.send({ cmd: "surface", alpha: surface }); parallelRef.current?.send({ cmd: "surface", alpha: surface }); }, [surface, parallel]);
  useEffect(() => { if (page !== undefined && main.session && !quote) main.send({ cmd: "goto", page }); }, [page]);
  // A citation from another tab or a note's link: the page with its quoted words selected (once the PDF is there).
  useEffect(() => {
    if (!cite || !quote || page === undefined) return;
    const timer = window.setTimeout(() => { askViewer({ cmd: "chatShow", page, quote }); }, main.session ? 0 : 900);
    return () => window.clearTimeout(timer);
  }, [cite]);

  const checkForChanges = async (ocrFile?: string) => {
    for (const pane of [main, parallelRef.current]) {
      if (!pane?.session || pane.preview || (ocrFile && pane.fileId !== ocrFile)) continue;
      const session = pane.session;
      try {
        const url = ocrFile
          ? await call<string>("reader.reloadAfterOcr", { session })
          : await call<boolean>("reader.changedOnDisk", { session }) ? await call<string>("reader.url", { session }) : null;
        if (url && pane.frame && pane.session === session) pane.send({ cmd: "reload", url });
      } catch { /* A closed pane has no session to reload. */ }
    }
  };

  useEffect(() => { if (visible) { checkForChanges(); requestAnimationFrame(() => main.frame?.contentWindow?.focus()); } }, [visible]);

  // READ-01: a page on screen for a moment counts as seen. At the end of a paper most of which was seen, marking it read is
  // offered once (jumping to the last page for its references is not reading it); it is never done by itself.
  const floating = useStore((s) => !!s.settings.inspectorFloating);
  const [readOffer, setReadOffer] = useState(false);
  const readOffered = useRef(false);
  const seenTimer = useRef(0);
  const noteSeen = (page: number, pages: number) => {
    clearTimeout(seenTimer.current);
    const id = main.fileId;
    // Only in the tab that is in front.
    if (!id || getState().activeTab !== tabKey) return;
    seenTimer.current = window.setTimeout(async () => {
      const two = getState().settings.readerLayout === "twoUp";
      const seen = await call<{ atEnd: boolean }>("reader.seen", { file: id, page, pages, two }).catch(() => null);
      const s = getState();
      const item = s.items.get(s.files.get(id)?.itemId ?? "");
      if (!seen || readOffered.current || s.settings.offerMarkAsRead === false || pages < 2 || page + (two ? 1 : 0) < pages || !seen.atEnd || item?.readStatus !== 1) return;
      readOffered.current = true;
      setReadOffer(true);
    }, 1000);
  };
  useEffect(() => () => clearTimeout(seenTimer.current), []);

  // 扫描件 (OCR-01): a banner offers to recognise the text; the file is reloaded once that is done.
  const [isScan, setIsScan] = useState(false);
  const [scanDismissed, setScanDismissed] = useState(false);
  const ocr = useStore((s) => (file ? s.ocr[file.id] : undefined));
  useEffect(() => {
    if (!opened || !file?.isPdf) return;
    let live = true;
    call<boolean>("ocr.isScanned", { file: file.id }).then((v) => { if (live) setIsScan(!!v); }).catch(() => {});
    return () => { live = false; };
  }, [opened, file?.id, file?.sha]);
  useEffect(() => on("ocr.recognized", (id: string) => {
    if (id === file?.id) setIsScan(false);
    checkForChanges(id);
  }), [file?.id]);
  useEffect(() => on("window.active", (active) => { if (active && visible) checkForChanges(); }), [visible]);

  // Keys of the reader. True when the key was used.
  const handleKey: ReaderApi["handleKey"] = ({ code, ctrl, alt, shift }) => {
    const st = getState().settings;
    if (st.selectionTranslationEnabled && shortcutOf({ code, ctrl, alt, shift }) === (st.selectionTranslationShortcut || "Alt+D")) {
      if (translation) setTranslation(null); else main.send({ cmd: "translateSelection" });
      return true;
    }
    if (code === "F3") { find(shift); return true; }
    if (ctrl && alt) {
      const digit = code.startsWith("Digit") ? Number(code.slice(5)) : -1;
      if (digit >= 2 && digit <= 5) { showSidebarTab(["thumbnails", "outline", "annotations", "hits"][digit - 2]); return true; }
      if (code === "ArrowUp") { step("previous"); return true; }
      if (code === "ArrowDown") { step("next"); return true; }
      if (code === "KeyG") { goToPage(); return true; }
      if (code === "KeyM") { addSelectionToNote(); return true; }
      const letter = digit === 0 ? "0" : code.startsWith("Key") ? code.slice(3) : "";
      const hit = TOOLS.find((x) => x.shortcut === letter);
      if (hit) { applyTool(hit.key); return true; }
      return false;
    }
    if (ctrl && shift && code === "KeyA") { setMarkup(!markupRef.current); return true; }
    if (alt && code === "ArrowLeft") { send({ cmd: "history", value: "back" }); return true; }
    if (alt && code === "ArrowRight") { send({ cmd: "history", value: "forward" }); return true; }
    if (!ctrl) return false;
    if (code === "KeyL" && !shift) { focusChat(); return true; }
    switch (code) {
      case "Equal": case "NumpadAdd": zoom("in"); return true;
      case "Minus": case "NumpadSubtract": zoom("out"); return true;
      case "Digit0": case "Numpad0": zoom("page-actual"); return true;
      case "Digit9": zoom("page-width"); return true;
      case "KeyZ": if (shift) redo(); else undo(); return true;
      case "KeyY": redo(); return true;
      case "KeyP": send({ cmd: "print" }); return true;
      case "KeyF": focusSearch(); return true;
      case "KeyG": find(shift); return true;
      case "BracketLeft": send({ cmd: "history", value: "back" }); return true;
      case "BracketRight": send({ cmd: "history", value: "forward" }); return true;
    }
    return false;

  };
  const undo = () => { if (main.session) call("reader.undo", { session: main.session }).then((r) => applyResult(main, r)); };
  const redo = () => { if (main.session) call("reader.redo", { session: main.session }).then((r) => applyResult(main, r)); };

  const toggleNotes = () => setNotesVisible((v) => !v);

  // MARK: Reading chat (CHAT-01, CHAT-08, CHAT-09, CHAT-12)
  const askViewer = (command: Record<string, unknown>) => new Promise<any>((resolve) => {
    const req = crypto.randomUUID();
    viewerWaits.current.set(req, resolve);
    main.send({ ...command, req });
    setTimeout(() => { if (viewerWaits.current.delete(req)) resolve({ error: "The reader did not answer." }); }, 8000);
  });
  const openChat = () => {
    setNotesVisible(true);
    if (getState().settings.readerRightTab !== "chat") setSetting("readerRightTab", "chat");
  };
  /** Ctrl+L: the chat, with the selection (if any) waiting to be asked about. */
  const focusChat = () => {
    openChat();
    const current = selection.current;
    setTimeout(() => {
      if (current?.text) chatRef.current?.ask({ text: current.text, page: current.pages?.[0]?.page ?? shownPage.current ?? 1, label: fileRef.current?.title ?? "" });
      else chatRef.current?.focus();
    }, 50);
  };
  const askAgent = (text: string, page: number, explain: boolean) => {
    openChat();
    setTimeout(() => {
      const quote = { text, page, label: fileRef.current?.title ?? "" };
      if (explain) chatRef.current?.explain(quote); else chatRef.current?.ask(quote);
    }, 50);
  };
  /** 更多 of the selection bar: the actions the context menu also offers, in one menu beside the bar. */
  const openSelectionMore = (bar: NonNullable<typeof selectionBar>, button: HTMLElement) => {
    setSelectionBar(null);
    openMenuAt(button, [
      { label: t("添加到笔记"), action: () => addToNote(bar.text, bar.page) },
      { label: t("拷贝为引用"), action: () => copyAsCitation(bar.text, bar.page) },
      sep,
      { label: t("让智能体解释"), action: () => askAgent(bar.text, bar.page, true) },
    ]);
  };
  /** The selection bar's AI button: the same as 问智能体 (Ctrl+L) in the context menu. */
  const askAgentFromBar = (bar: NonNullable<typeof selectionBar>) => {
    setSelectionBar(null);
    clearTimeout(autoTranslate.current);
    askAgent(bar.text, bar.page, false);
  };
  /** A citation in an answer: its page with the quoted words selected; another paper opens in its own tab (CHAT-08). */
  const showCitation = (target: { itemId: string | null; page: number; quote: string | null }) => {
    const f = fileRef.current;
    if (target.itemId && f && target.itemId !== f.itemId) { call("item.open", { id: target.itemId, page: target.page, quote: target.quote }); return; }
    askViewer({ cmd: "chatShow", page: target.page, quote: target.quote });
  };
  useEffect(() => {
    chatTargets.set(tabKey, async (op, args) => {
      const f = fileRef.current;
      if (op === "state") {
        const current = selection.current;
        return { item: f?.itemId, title: f ? getState().items.get(f.itemId)?.title ?? f.title : "", page: shownPage.current, page_count: pageCount.current || undefined,
                 selection: current?.text || undefined, selection_page: current?.pages?.[0]?.page };
      }
      if (op === "goto") {
        if (args.item && f && args.item !== f.itemId) { call("item.open", { id: args.item, page: args.page }); return { shown: true, page: args.page, opened: true }; }
        const reply = await askViewer({ cmd: "chatShow", page: args.page, quote: args.quote ?? null });
        return reply.error ? reply : { shown: true, page: args.page, quote_found: !!reply.found || !args.quote };
      }
      if (op === "highlight") {
        if (args.item && f && args.item !== f.itemId) return { error: "Open that paper in Folio first; highlights go into the paper shown in the reader." };
        const reply = await askViewer({ cmd: "chatHighlight", page: args.page, quote: args.quote, color: args.color ?? null, comment: args.comment ?? null });
        return reply.error ? reply : { highlighted: reply.text, page: args.page };
      }
      return { error: `Unknown reader request ${op}` };
    });
    return () => { chatTargets.delete(tabKey); };
  }, []);
  useEffect(() => { if (visible) lastChatTarget = tabKey; }, [visible]);
  // 最近阅读: the paper in front is the one read last.
  useEffect(() => { if (visible && main.fileId) call("reader.viewed", { file: main.fileId }); }, [visible, main.fileId]);
  useEffect(() => {
    readers.set(tabKey, { handleKey: (e) => handleKeyRef.current(e), toggleSidebar: () => toggleSidebarRef.current(), toggleNotes, checkForChanges: () => checkRef.current(), focusPage: () => main.frame?.contentWindow?.focus(), flush: () => main.send({ cmd: "flushPosition" }), currentPage: () => shownPage.current });
    return () => { readers.delete(tabKey); };
  }, [tabKey]);
  const customizeToolbarRef = useRef(() => {});
  const handleKeyRef = useRef(handleKey); handleKeyRef.current = handleKey;
  const toggleSidebarRef = useRef(toggleSidebar); toggleSidebarRef.current = toggleSidebar;
  const checkRef = useRef(checkForChanges); checkRef.current = checkForChanges;

  customizeToolbarRef.current = () => openSheet((close) => <CustomizeToolbarSheet current={toolbarIds(getState().settings.readerToolbar)} close={close} />);

  /** One of the toolbar's buttons other than the tools. */
  const toolbarButton = (id: string) => {
    const icon = (Icon: any, size = 17) => <Icon size={size} strokeWidth={1.7} />;
    const plain = (title: string, Icon: any, action: () => void, extra?: string) => <button className={`glass-button${extra ?? ""}`} title={title} onClick={action}>{icon(Icon)}</button>;
    switch (id) {
      case "view": return <button className="glass-button" style={{ width: 52 }} title={t("显示")} onClick={(e) => openMenuAt(e.currentTarget, viewMenu())}><ChevronDown size={14} /></button>;
      case "markup": return plain(t("显示标记工具栏（Ctrl+Shift+A）"), PenLine, () => setMarkup(!markupRef.current), markupShown ? " on" : "");
      case "editText": return plain(t("编辑 PDF 中的文字"), SquarePen, () => setEditing(!editingRef.current), editing ? " on" : "");
      case "translate": return <button className="glass-button" title={t("保留排版翻译全文、对照阅读")} onClick={(e) => openMenuAt(e.currentTarget, translateMenu())}><FullTextTranslateIcon size={17} /></button>;
      case "selectionTranslate": return plain(t("翻译所选文字"), TranslateIcon, () => main.send({ cmd: "translateSelection" }));
      case "search": return searchOpen || query ? (
        <label className="search-field" style={{ flex: "0 1 200px", minWidth: 130 }}>
          <Search size={14} />
          <input ref={searchRef} value={query} placeholder={t("在文档中查找")} spellCheck={false}
            onChange={(e) => { setQuery(e.target.value); if (!e.target.value) send({ cmd: "find", query: "" }); }}
            onBlur={() => { if (!query) setSearchOpen(false); }}
            onKeyDown={(e) => {
              e.stopPropagation();
              if (e.key === "Enter") find(e.shiftKey);
              else if (e.key === "Escape") { setQuery(""); send({ cmd: "find", query: "" }); setSearchOpen(false); main.frame?.contentWindow?.focus(); }
            }} />
          {findCount && <span className="tabular" style={{ fontSize: 11, flex: "none" }}>{findCount}</span>}
          {query && <button className="clear-button" onMouseDown={(e) => { e.preventDefault(); setQuery(""); send({ cmd: "find", query: "" }); }}><X size={10} strokeWidth={3} /></button>}
        </label>
      ) : plain(t("在文档中查找"), Search, focusSearch);
      case "zoomOut": return plain(t("缩小"), ZoomOut, () => zoom("out"));
      case "zoomIn": return plain(t("放大"), ZoomIn, () => zoom("in"));
      case "fitWidth": return plain(t("适合页宽"), MoveHorizontal, () => zoom("page-width"));
      case "previousPage": return plain(t("上一页"), ChevronUp, () => step("previous"));
      case "nextPage": return plain(t("下一页"), ChevronDown, () => step("next"));
      case "parallel": return plain(t("对照阅读"), Columns2, toggleParallel, parallel ? " on" : "");
      case "addNote": return plain(t("添加到笔记"), NotebookPen, addSelectionToNote);
      case "notes": return plain(t("笔记"), PanelRight, toggleNotes, notesVisible ? " on" : "");
      case "print": return plain(t("打印…"), Printer, () => send({ cmd: "print" }));
    }
    return null;
  };

  if (!file) return null;
  const title = item?.kind === "regular" ? item.title : file.fileName;
  // The colours 设置 ▸ 阅读 ▸ 工具条 enables (the five standard ones, plus any added under 其他颜色…).
  const barColors = catalog
    .filter((c) => colorRule(colorSettings, c.hex).enabled)
    .map((c) => ({ key: c.key, hex: c.hex, title: c.name }));
  const sidebarPhase = usePanelPhase(sidebarVisible);
  const notesPhase = usePanelPhase(notesVisible);
  // The pages keep to their size while the panes around them move, and settle at the end.
  const moving = useMoving([sidebarVisible, notesVisible], () => { if (visibleRef.current) sendBoth({ cmd: "hold" }); });
  useLayoutEffect(() => { setState({ readerNotes: { ...getState().readerNotes, [tabKey]: notesVisible } }); }, [notesVisible]);

  const left = sidebarVisible ? sidebarWidth : 0;
  const right = notesVisible && !floating ? notesWidth : 0;
  const area = `calc(100% - ${right}px)`;
  const leftPaneWidth = parallel ? `calc(${left}px + (100% - ${left + right}px) / 2)` : area;
  const rightPaneWidth = `calc((100% - ${left + right}px) / 2)`;
  const running = !!job;

  return (
    <div className={`reader${moving ? " moving" : ""}`} style={{ display: visible ? "block" : "none" }}>
      {opened && <iframe ref={(el) => { main.frame = el; }} title="reader" src="reader/viewer.html" style={{ left: 0, width: leftPaneWidth }} />}
      {parallel && <iframe key={parallel.preview ?? parallel.fileId ?? "preview"} ref={(el) => { parallel.frame = el; }} title="parallel" src="reader/viewer.html" style={{ left: `calc(${left}px + (100% - ${left + right}px) / 2)`, width: rightPaneWidth, borderLeft: "1px solid var(--separator)" }} />}

      {sidebarPhase !== "closed" && (
        <div className={`reader-left-top drag${isEntering(sidebarPhase) ? " entering" : ""}`} style={{ width: sidebarWidth, transform: sidebarPhase === "closing" ? "translateX(-100%)" : undefined }} />
      )}

      <div className="reader-top" style={{ left, right }}>
        <div className="reader-head drag" onContextMenu={(e) => { e.preventDefault(); openMenu([{ label: t("自定义工具栏…"), action: () => customizeToolbarRef.current() }], e.clientX, e.clientY); }} style={{ paddingLeft: sidebarVisible ? undefined : LEAD_ROOM + 2, paddingRight: notesVisible ? undefined : captionWidth + TOGGLE_ROOM + 2 }}>
          <ReturnToTabsButton tabKey={tabKey} page={() => shownPage.current} />
          <div className="reader-title">
            <div className="name ellipsis" title={title}>{title}</div>
            <div className="page tabular ellipsis">{pageLabel}</div>
          </div>
          {toolbarIds(settings.readerToolbar).map((id) => <span key={id} style={{ display: "contents" }}>{toolbarButton(id)}</span>)}
        </div>
        <TabBar />
        {/* Over the pages: along their top, or down their left side. */}
        <MarkupDock shown={markupShown} count={shownTools.length + 2} dividers={shownTools.filter((x) => x.starts).length + 1} uses={tool}
          tint={PALETTES[tool] ? { color: hexOf(colorFor(tool)), light: isLight(hexOf(colorFor(tool))) } : null} tools={<>
          {shownTools.map((x) => {
            const Icon = x.icon;
            const hasMenu = !!PALETTES[x.key] || x.key === "eraser";
            return (
              <span key={x.key} style={{ display: "contents" }}>
                {x.starts && <span className="sep" />}
                {/* The chosen tool clicked again is put down (as in Preview); right-click opens its menu. */}
                <button className={`tool${x.key === "select" ? " select" : ""}${tool === x.key ? " on" : ""}`} title={`${t(x.tip)}（Ctrl+Alt+${x.shortcut}）`} aria-label={t(x.tip)} aria-pressed={tool === x.key}
                  onClick={() => applyTool(tool === x.key && x.key !== "select" ? "select" : x.key)}
                  onContextMenu={(e) => { if (!hasMenu) return; e.preventDefault(); e.stopPropagation(); openMenuAt(e.currentTarget, toolMenu(x.key), settings.markupBarPlacement === "left"); }}>
                  <Icon size={18} strokeWidth={1.6} />
                </button>
              </span>
            );
          })}
          <button className="markup-well" disabled={!PALETTES[tool] && tool !== "eraser"} title={t("颜色与样式")} aria-label={t("颜色与样式")} aria-haspopup="menu"
            onClick={(e) => openMenuAt(e.currentTarget, toolMenu(tool), settings.markupBarPlacement === "left")}>
            <span className={`well-dot${tool === "eraser" ? " ring" : ""}`} style={PALETTES[tool] ? { background: hexOf(colorFor(tool)) } : undefined} />
          </button>
        </>} />
      </div>

      {notesPhase !== "closed" && (
        <div className={`reader-notes${floating ? " floating" : ""}${isEntering(notesPhase) ? " entering" : ""}`} style={{ width: notesWidth, transform: notesPhase === "closing" ? "translateX(100%)" : undefined }}>
          {/* 笔记 | 对话 in the title bar row (the window's buttons take its end). */}
          <div className="titlebar-row drag reader-right-head" style={{ paddingRight: captionWidth + TOGGLE_ROOM }}>
            <div className={`glass-group pane-tabs${narrowTabs ? " icons" : ""}`} role="tablist">
              {(["notes", "chat"] as const).map((tab) => (
                <button key={tab} role="tab" aria-selected={rightTab === tab} className={rightTab === tab ? "on" : ""} title={narrowTabs ? (tab === "notes" ? t("笔记") : t("对话")) : undefined}
                  onClick={() => { setSetting("readerRightTab", tab); if (tab === "chat") setTimeout(() => chatRef.current?.focus(), 0); }}>
                  {narrowTabs ? (tab === "notes" ? <StickyNote size={15} strokeWidth={1.8} /> : <MessagesSquare size={15} strokeWidth={1.8} />) : tab === "notes" ? t("笔记") : t("对话")}
                </button>
              ))}
            </div>
            {/* Floating over the pages, or beside them. */}
            <button className="glass-group pane-style" title={floating ? t("与正文并排显示右侧栏") : t("浮空显示右侧栏")}
              onClick={() => setSetting("inspectorFloating", !floating)}>
              {floating ? <Columns2 size={15} strokeWidth={1.8} /> : <PanelRightDashed size={15} strokeWidth={1.8} />}
            </button>
          </div>
          <div className="reader-right-body">
            <div className={rightTab === "chat" ? "hidden" : "reader-right-notes"}>
              <NoteEditor itemId={file.itemId} title={item?.title ?? file.fileName} inputRef={noteBox} />
            </div>
            {(rightTab === "chat" || chatOpened) && (
              <div className={rightTab === "chat" ? "reader-right-chat" : "hidden"}>
                <ChatPanel itemId={file.itemId} handleRef={chatRef} onCite={showCitation} visible={visible && rightTab === "chat"} />
              </div>
            )}
          </div>
          <Splitter side="right" width={notesWidth} min={minNotesWidth} max={floating ? Math.round(window.innerWidth * 0.8) : 560} onLive={setNotesWidth} onDone={setNotesWidth} />
        </div>
      )}

      <SidebarButtons visible={sidebarVisible} width={sidebarWidth} onToggle={toggleSidebar} />
      <PanelToggle onClick={toggleNotes} />

      {readOffer && (
        <div className="scan-banner read-offer" role="status" style={{ left: `calc(${left}px + (100% - ${left + right}px) / 2)` }}>
          <ReadingRing status={1} fraction={1} size={17} />
          <span>{t("看到最后一页了")}</span>
          <button className="btn small primary" onClick={() => { setReadOffer(false); call("items.update", { ids: [file.itemId], patch: { readStatus: 2 } }); }}>{t("标为已读")}</button>
          <button className="scan-close" title={t("关闭")} onClick={() => setReadOffer(false)}><X size={11} strokeWidth={2.6} /></button>
        </div>
      )}
      {running && <div className="hud"><TranslationProgress itemId={file.itemId} /></div>}
      {(ocr || (isScan && !scanDismissed)) && (
        <div className="scan-banner" role="status" style={{ top: markupShown && settings.markupBarPlacement !== "left" ? 106 + barThickness(settings.markupBarSize) : undefined, left: `calc(${left}px + (100% - ${left + right}px) / 2)` }}>
          <ScanText size={15} strokeWidth={1.8} />
          {ocr ? (
            <>
              <span className="tabular">{ocr.total > 0 ? t("正在识别文字（%lld/%lld 页）", ocr.done, ocr.total) : t("正在识别文字…")}</span>
              <span className="scan-bar"><i style={{ width: `${ocr.total ? (ocr.done / ocr.total) * 100 : 4}%` }} /></span>
              <button className="btn small" onClick={() => call("ocr.cancel", { file: file.id })}>{t("取消")}</button>
            </>
          ) : (
            <>
              <span>{t("这是扫描件，识别文字后即可选中、搜索与翻译")}</span>
              <button className="btn small primary" onClick={() => call("ocr.recognize", { files: [file.id] })}>{t("识别文字")}</button>
              <button className="scan-close" title={t("关闭")} onClick={() => setScanDismissed(true)}><X size={11} strokeWidth={2.6} /></button>
            </>
          )}
        </div>
      )}

      {selectionBar && visible && <SelectionToolbar anchor={selectionBar.anchor}
        translate={selectionBar.translate}
        onHighlight={() => applyMarkupFromBar(selectionBar, "Highlight", colorFor("highlight"))}
        onUnderline={() => applyMarkupFromBar(selectionBar, "Underline", colorFor("underline"))}
        onStrike={() => applyMarkupFromBar(selectionBar, "StrikeOut", colorFor("strike"))}
        onTextBox={() => addTextBoxFromSelection(selectionBar)}
        onComment={() => applyMarkupFromBar(selectionBar, "Highlight", colorFor("highlight"), true)}
        onCopy={() => { call("shell.copy", { text: selectionBar.text }); setSelectionBar(null); }}
        onTranslate={() => openTranslation(selectionBar.anchor, selectionBar.text, selectionBar.page)}
        onAskAgent={() => askAgentFromBar(selectionBar)}
        onMore={(button) => openSelectionMore(selectionBar, button)}
        close={() => setSelectionBar(null)} />}
      {annotationBar && visible && <AnnotationToolbar key={`${annotationBar.data.page}-${annotationBar.data.id}`} anchor={annotationBar.anchor}
        colors={barColors} current={hexOf(annotationBar.data.colorKey ?? "yellow")} subtype={annotationBar.data.subtype}
        hasComment={!!annotationBar.data.contents} replyCount={annotationBar.data.replies?.length ?? 0}
        onColor={(key) => recolorAnnotation(annotationBar, key)}
        onCustom={() => mix(hexOf(annotationBar.data.colorKey ?? "yellow"), (hex) => recolorAnnotation(annotationBar, hex))}
        onUnderline={() => retypeAnnotation(annotationBar, "Underline")}
        onStrike={() => retypeAnnotation(annotationBar, "StrikeOut")}
        onEdit={() => openAnnotationComment(annotationBar)}
        onCopy={() => copyAnnotationText(annotationBar)}
        onAddToNote={() => addAnnotationToNote(annotationBar)}
        onClearComment={() => clearAnnotationComment(annotationBar)}
        onDelete={() => deleteAnnotation(annotationBar)}
        close={() => setAnnotationBar(null)} />}
      {translation && visible && <TranslatePopover anchor={translation.anchor} text={translation.text} close={() => { setTranslation(null); setPinned(null); main.frame?.contentWindow?.focus(); }}
        pinned={pinned} onPin={setPinned} addToNote={(source, translated) => addTranslationToNote(source, translated, translation.page)} />}
      {editor?.kind === "note" && <NoteCard key={editor.id} anchor={editor.anchor} page={editor.page} kind={t(TOOLS.find((x) => x.key === editor.tool)?.tip ?? "批注")}
        text={editor.text} quote={editor.quote} author={editor.author} date={editor.date}
        colorKey={editor.colorKey} palette={cardPalette(editor.tool, editor.colorKey)} onColor={editor.onColor} onText={editor.onText}
        onMix={(apply) => mix(editor.colorKey ?? "yellow", apply)} onDelete={editor.onDelete} done={editor.done}
        replies={editor.replies} onReplyText={editor.onReplyText} onReplyDelete={editor.onReplyDelete} onReplyAdd={editor.onReplyAdd}
        close={() => { editorRef.current = null; setEditor(null); main.frame?.contentWindow?.focus(); }} />}
      {editor?.kind === "text" && <TextBoxField key={editor.id} left={editor.left} top={editor.top} width={editor.width} scale={editor.scale} size={editor.size} colorKey={editor.colorKey}
        palette={cardPalette("textbox", editor.colorKey)} text={editor.text} onMix={(apply) => mix(editor.colorKey, apply)}
        done={editor.done} close={() => { setEditor(null); main.frame?.contentWindow?.focus(); }} />}
    </div>
  );
}

type EditorState =
  | { kind: "note"; id: string; page: number; anchor: { left: number; top: number; right: number; bottom: number }; text: string; quote?: string; author?: string; date?: string;
      colorKey?: string | null; tool: string; replies?: ThreadReply[]; onColor: (key: string) => void; onText?: (text: string) => void; onDelete: () => void;
      onReplyText?: (id: string, text: string) => void; onReplyDelete?: (id: string) => void; onReplyAdd?: (text: string) => Promise<boolean>;
      done: (text: string) => void }
  | { kind: "text"; id: string; left: number; top: number; width?: number; widthPt?: number; scale: number; size: number; colorKey: string; palette: CardColor[]; text: string;
      done: (text: string, box: { width: number; height: number }, style: { colorKey: string; size: number; changed: boolean; moved: { dx: number; dy: number }; scale: number }) => void };

/** When a note was written, short ("11月15日"; who wrote it shows on hover). */
function shortDate(value: unknown) {
  const date = value instanceof Date ? value : typeof value === "string" || typeof value === "number" ? new Date(value) : null;
  if (!date || isNaN(date.getTime())) return undefined;
  return date.toLocaleDateString(document.documentElement.lang || undefined, { month: "short", day: "numeric" });
}
