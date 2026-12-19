// 设置 ▸ 智能体 ▸ 记忆与规则: what every agent in Folio shares, written here and by the agents (AgentMemorySection.swift).
// The pane shows how much there is and what was last in it; the texts themselves are written in a sheet, as Markdown.
import { useEffect, useMemo, useRef, useState } from "react";
import { FolderOpen } from "lucide-react";
import { call } from "../rpc";
import { t } from "../i18n";
import { setSetting, useStore } from "../store";
import { Switch } from "../ui/controls";
import { openSheet, Sheet } from "../ui/sheet";
import { MarkdownEditor, type MarkdownSource } from "../notes/markdown";
import { Card, Header, Note, Row } from "./parts";

type Doc = "rules" | "memory";
const DOCS: Doc[] = ["rules", "memory"];
/** What goes into every chat's instructions at most, in bytes (AgentMemory.ByteLimit). */
const LIMIT: Record<Doc, number> = { rules: 8000, memory: 12000 };
const title = (doc: Doc) => (doc === "rules" ? t("规则") : t("记忆"));

/** The lines that are entries: list items and lines of text, not headings, blank lines, code or a list item's further
 *  lines (AgentMemory.entries). */
export function entries(text: string): string[] {
  let fenced = false;
  const out: string[] = [];
  for (const line of text.split("\n")) {
    const trimmed = line.trim(), belongs = fenced || /^\s/.test(line);
    if (trimmed.startsWith("```")) { fenced = !fenced; continue; }
    if (belongs || !trimmed || /^#{1,6}( .*)?$/.test(trimmed)) continue;
    const entry = trimmed.replace(/^[-*+]( +|$)/, "");
    if (entry) out.push(entry);
  }
  return out;
}

/** The two files as they are: an agent may write them at any time. */
function useMemoryFiles() {
  const [files, setFiles] = useState<Record<Doc, string> | null>(null);
  useEffect(() => {
    let gone = false;
    const read = () => call<Record<Doc, string>>("memory.get").then((now) => {
      if (!gone) setFiles((was) => (was && was.rules === now.rules && was.memory === now.memory ? was : now));
    }).catch(() => {});
    read();
    const timer = setInterval(() => { if (!document.hidden) read(); }, 1000);
    return () => { gone = true; clearInterval(timer); };
  }, []);
  return files;
}

export function MemorySettings() {
  const updates = useStore((s) => s.settings.agentMemoryUpdates !== false);
  const files = useMemoryFiles();
  const edit = (doc: Doc) => openSheet((close) => <MemorySheet first={doc} close={close} />);
  useEffect(() => {
    const preview = new URLSearchParams(location.hash.split("?")[1] ?? "").get("memory");
    if (preview === "rules" || preview === "memory") edit(preview);
  }, []);
  const row = (doc: Doc, detail: string) => {
    const list = entries(files?.[doc] ?? "");
    // The latest is the last one: agents add at the end.
    return (
      <Row title={title(doc)} detail={<span className="one-line" title={list.at(-1)}>{list.at(-1) ?? detail}</span>}>
        {list.length > 0 && <span className="count">{t("%lld 条", list.length)}</span>}
        <button className="btn" disabled={!files} onClick={() => edit(doc)}>{list.length ? t("编辑…") : t("添加…")}</button>
      </Row>
    );
  };
  return (
    <>
      <Header>{t("记忆与规则")}</Header>
      <Card>
        {row("rules", t("希望所有智能体始终遵守的要求"))}
        {row("memory", t("关于你的长期信息，如研究方向、阅读偏好"))}
        <Row title={t("允许智能体更新")} detail={t("对话中让它“记住”或“忘掉”某件事时，智能体会修改这里；关闭后只能读取")}>
          <Switch on={updates} onChange={(v) => setSetting("agentMemoryUpdates", v)} />
        </Row>
      </Card>
      <Note>{t("Folio 对话中的所有智能体共用这一份，换一个智能体或新开一个对话都有效；正在进行的对话从下一条消息起生效")}</Note>
    </>
  );
}

/** One of the two texts in Folio's own Markdown editor, saved as it is written. */
function MemorySheet({ first, close }: { first: Doc; close: () => void }) {
  const [doc, setDoc] = useState<Doc>(first);
  const files = useMemoryFiles();
  const [problem, setProblem] = useState("");
  // What the editor's text was last loaded or saved as: what an agent changed since is kept when it is saved.
  const base = useRef<Record<Doc, string | undefined>>({ rules: undefined, memory: undefined });
  const [revision, setRevision] = useState(0);
  useEffect(() => { if (files && base.current[doc] !== undefined && files[doc] !== base.current[doc]) setRevision((r) => r + 1); }, [files, doc]);
  const source = useMemo<MarkdownSource>(() => ({
    key: doc,
    load: async () => {
      const now = await call<Record<Doc, string>>("memory.get");
      base.current[doc] = now[doc];
      return now[doc];
    },
    save: (text) => {
      const shown = base.current[doc] ?? "";
      base.current[doc] = text;
      call<string>("memory.save", { document: doc, text, shown })
        .then((now) => { setProblem(""); if (now !== text) setRevision((r) => r + 1); })
        .catch((e) => setProblem(String(e?.message ?? e)));
    },
  }), [doc]);
  const long = new TextEncoder().encode(files?.[doc] ?? "").length > LIMIT[doc];
  // Esc in the editor closes the sheet too (unless the editor took it, for its / menu): it keeps its keys to itself.
  const body = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const key = (e: KeyboardEvent) => { if (e.key === "Escape" && !e.defaultPrevented) { e.preventDefault(); close(); } };
    const element = body.current!;
    element.addEventListener("keydown", key);
    return () => element.removeEventListener("keydown", key);
  }, []);
  return (
    <Sheet className="settings memory-sheet" width={640} onEscape={close}>
      <div className="memory-sheet-head">
        <div>
          <div className="memory-tabs" role="tablist">
            {DOCS.map((one) => (
              <button key={one} role="tab" aria-selected={one === doc} className={one === doc ? "on" : ""} onClick={() => setDoc(one)}>{title(one)}</button>
            ))}
          </div>
          <div className="detail">{doc === "rules" ? t("所有智能体在每次回答时都会遵守") : t("智能体会在需要时用到，也会在对话中自己补充")}</div>
        </div>
        <button className="btn" onClick={() => call("memory.reveal", { document: doc })}><FolderOpen size={14} strokeWidth={1.7} />{t("在资源管理器中显示")}</button>
      </div>
      <div className="memory-sheet-body" ref={body}>
        <MarkdownEditor key={doc} source={source} revision={revision} focus fixedSize className="memory-editor"
          placeholder={doc === "rules" ? t("例如：\n先用一句话说结论，再展开\n专业术语第一次出现时附上英文") : t("例如：\n研究方向是医学图像分割，熟悉 Transformer\n习惯先看图表，再看公式")} />
      </div>
      <div className="memory-sheet-foot">
        {problem ? <span className="status-bad">{problem}</span>
          : long ? <span className="memory-long">{t("内容过长，对话开头只带上前面的部分")}</span>
          : <span className="hint">{t("支持 Markdown，输入 / 插入标题、列表等；修改自动保存")}</span>}
        <button className="btn primary" onClick={close}>{t("完成")}</button>
      </div>
    </Sheet>
  );
}
