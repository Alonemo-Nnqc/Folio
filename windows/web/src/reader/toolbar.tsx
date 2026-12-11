import { useRef, useState } from "react";
import { ChevronDown, SquarePen, Columns2, GripVertical, NotebookPen, PanelRight, PenLine, Printer, Search, ZoomIn, ZoomOut, MoveHorizontal, ChevronUp } from "lucide-react";
import { t } from "../i18n";
import { FullTextTranslateIcon, TranslateIcon } from "../ui/icons";
import { setSetting } from "../store";
import { Sheet } from "../ui/sheet";

/** What the reader's toolbar can hold. The annotation tools are on 标记工具栏, which 标记 shows. */
export const TOOLBAR_ITEMS: { id: string; title: string; icon: any }[] = [
  { id: "view", title: "显示", icon: ChevronDown },
  { id: "markup", title: "标记", icon: PenLine },
  { id: "translate", title: "翻译", icon: FullTextTranslateIcon },
  { id: "editText", title: "编辑 PDF", icon: SquarePen },
  { id: "selectionTranslate", title: "划词翻译", icon: TranslateIcon },
  { id: "search", title: "查找", icon: Search },
  { id: "zoomOut", title: "缩小", icon: ZoomOut },
  { id: "zoomIn", title: "放大", icon: ZoomIn },
  { id: "fitWidth", title: "适合页宽", icon: MoveHorizontal },
  { id: "previousPage", title: "上一页", icon: ChevronUp },
  { id: "nextPage", title: "下一页", icon: ChevronDown },
  { id: "parallel", title: "对照阅读", icon: Columns2 },
  { id: "addNote", title: "添加到笔记", icon: NotebookPen },
  { id: "notes", title: "笔记", icon: PanelRight },
  { id: "print", title: "打印", icon: Printer },
];

export const DEFAULT_TOOLBAR = ["view", "markup", "translate", "editText", "search"];

/** The tools a toolbar saved before 标记 held: 标记 takes the place of the first. */
const OLD_TOOLS = new Set(["select", "highlight", "underline", "strike", "note", "textbox", "ink", "rectangle", "eraser"]);

export function toolbarIds(stored: unknown): string[] {
  const known = new Set(TOOLBAR_ITEMS.map((i) => i.id));
  const raw = Array.isArray(stored) ? (stored as string[]) : [];
  const first = raw.includes("markup") ? -1 : raw.findIndex((id) => OLD_TOOLS.has(id));
  const list = raw.flatMap((id, i) => (i === first ? ["markup"] : known.has(id) ? [id] : []));
  return list.length ? list : DEFAULT_TOOLBAR;
}

/** 自定义工具栏: check what the toolbar shows and drag to put it in order. */
export function CustomizeToolbarSheet({ current, close }: { current: string[]; close: () => void }) {
  const [order, setOrder] = useState<string[]>(() => [...current, ...TOOLBAR_ITEMS.map((i) => i.id).filter((id) => !current.includes(id))]);
  const [shown, setShown] = useState<Set<string>>(() => new Set(current));
  const dragging = useRef<string | null>(null);
  const [over, setOver] = useState<string | null>(null);
  const save = () => { setSetting("readerToolbar", order.filter((id) => shown.has(id))); close(); };
  const reset = () => { setOrder([...DEFAULT_TOOLBAR, ...TOOLBAR_ITEMS.map((i) => i.id).filter((id) => !DEFAULT_TOOLBAR.includes(id))]); setShown(new Set(DEFAULT_TOOLBAR)); };
  return (
    <Sheet title={t("自定义工具栏")} width={400} onEscape={close} actions={
      <>
        <button className="btn" style={{ marginRight: "auto" }} onClick={reset}>{t("恢复默认")}</button>
        <button className="btn" onClick={close}>{t("取消")}</button>
        <button className="btn primary" disabled={shown.size === 0} onClick={save}>{t("完成")}</button>
      </>}>
      <div className="toolbar-editor">
        {order.map((id) => {
          const item = TOOLBAR_ITEMS.find((i) => i.id === id)!;
          const Icon = item.icon;
          return (
            <label key={id} className={`te-row${over === id ? " over" : ""}`} draggable
              onDragStart={(e) => { dragging.current = id; e.dataTransfer.effectAllowed = "move"; }}
              onDragOver={(e) => { if (dragging.current && dragging.current !== id) { e.preventDefault(); setOver(id); } }}
              onDragLeave={() => setOver((o) => (o === id ? null : o))}
              onDrop={(e) => {
                e.preventDefault();
                const from = dragging.current;
                dragging.current = null; setOver(null);
                if (!from || from === id) return;
                setOrder((list) => { const next = list.filter((x) => x !== from); next.splice(next.indexOf(id), 0, from); return next; });
              }}
              onDragEnd={() => { dragging.current = null; setOver(null); }}>
              <GripVertical size={14} className="te-grip" />
              <input type="checkbox" checked={shown.has(id)} onChange={(e) => setShown((s) => { const n = new Set(s); if (e.target.checked) n.add(id); else n.delete(id); return n; })} />
              <span className="te-icon">{Icon ? <Icon size={15} strokeWidth={1.8} /> : <span className="color-dot" style={{ background: "#FFD933" }} />}</span>
              <span>{t(item.title)}</span>
            </label>
          );
        })}
      </div>
    </Sheet>
  );
}
