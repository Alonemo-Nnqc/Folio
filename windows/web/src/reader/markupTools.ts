import { Eraser, Highlighter, MousePointer2, Pen, RectangleHorizontal, Strikethrough, Type, Underline } from "lucide-react";
import { NoteToolIcon } from "../ui/icons";

/** The tools on 标记工具栏, in its order; a line between its groups. */
export const TOOLS: { key: string; icon: any; tip: string; shortcut: string; group: number }[] = [
  { key: "select", icon: MousePointer2, tip: "选择", shortcut: "0", group: 0 }, { key: "highlight", icon: Highlighter, tip: "高亮", shortcut: "H", group: 1 },
  { key: "underline", icon: Underline, tip: "下划线", shortcut: "U", group: 1 }, { key: "strike", icon: Strikethrough, tip: "删除线", shortcut: "K", group: 1 },
  { key: "note", icon: NoteToolIcon, tip: "便签", shortcut: "N", group: 2 }, { key: "textbox", icon: Type, tip: "文本框", shortcut: "T", group: 2 }, { key: "ink", icon: Pen, tip: "手绘", shortcut: "D", group: 2 },
  { key: "rectangle", icon: RectangleHorizontal, tip: "方框", shortcut: "R", group: 2 }, { key: "eraser", icon: Eraser, tip: "橡皮擦", shortcut: "E", group: 3 },
];

/** A tool's name in the settings (工具条 ▸ 显示的工具), the same as on macOS: they travel in a settings package. */
export const toolName = (key: string) => (key === "strike" ? "strikeOut" : key === "textbox" ? "text" : key);

/** Those on the bar: without the ones left off it, but with the one in use wherever it came from. */
export const toolsShown = (hidden: string[] | null | undefined, inUse: string) =>
  TOOLS.filter((x) => x.key === "select" || x.key === inUse || !hidden?.includes(toolName(x.key))).map((x, i, all) => ({ ...x, starts: i > 0 && all[i - 1].group !== x.group }));
