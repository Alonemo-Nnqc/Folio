import { Fragment, useEffect, useMemo, useRef, useState } from "react";
import { ReadingRing } from "../ui/ring";
import { AlertTriangle, BarChart3, ChevronDown, ChevronRight, ExternalLink, FilePen, FileText, Highlighter, Info, Maximize2, MessagesSquare, NotebookText, Paperclip, Plus, RefreshCw, Search, Star, StickyNote } from "lucide-react";
import { call } from "../rpc";
import { t } from "../i18n";
import { docName, filesOf, getState, groupsForMenus, setState, tagsOf, useStore, type FileRec, type Item, type ItemFieldRow as ItemFieldRowData, type State } from "../store";
import { MarkdownPanel } from "../notes/MarkdownTools";
import { isMarkdownItem } from "./ItemList";
import { MultiSelectionPanel } from "./MultiSelection";
import { ChatPanel, type ChatHandle } from "../chat/ChatPanel";
import { fileMenu, manualMatch, newTag, openNote, openReader, refreshJournalMetrics, revealInLibrary } from "../commands";
import { openMenu, openMenuAt, sep, type MenuEntry } from "../ui/menu";
import { Chip, FitTabs, PlainEdit, Segmented } from "../ui/controls";
import { formatDateTime } from "../ui/util";

const update = (id: string, patch: Record<string, unknown>) => call("item.update", { id, patch });

function Row({ label, children }: { label: string; children: React.ReactNode }) {
  return <div className="ins-row"><div className="label ellipsis" title={label}>{label}</div><div className="value">{children}</div></div>;
}

function FieldRow({ label, value, onCommit, link }: { label: string; value?: string | number; onCommit: (v: string) => void; link?: string }) {
  return (
    <div className="ins-row">
      <div className="label ellipsis" title={label}>{label}</div>
      <div className="value"><PlainEdit value={value === undefined || value === null ? "" : String(value)} placeholder="—" onCommit={onCommit} /></div>
      {link && <button className="link" title={t("在浏览器中打开")} onClick={() => call("shell.open", { target: link })}><ExternalLink size={12} /></button>}
    </div>
  );
}

/** The line of rank capsules under 来源 (META-30), or a quiet hint when there is nothing to show yet. */
function JournalMetricsRow({ item }: { item: Item }) {
  const state = useStore((x) => x.journalMetrics);
  const metrics = item.journalMetrics;
  const refresh = () => refreshJournalMetrics([item.id]);
  const settings = () => call("window.settings", { page: "retrieval" });
  const menu = (e: React.MouseEvent) => {
    e.preventDefault();
    openMenu([
      { label: t("刷新期刊指标"), action: refresh },
      ...(metrics?.badges.length ? [{ label: t("拷贝期刊指标"), action: () => call("shell.copy", { text: metrics.summary }) }] : []),
    ], e.clientX, e.clientY);
  };
  let body: React.ReactNode;
  if (metrics && metrics.badges.length) {
    body = (
      <div className="jm-badges" onContextMenu={menu} aria-label={t("期刊指标：%@", metrics.summary)}>
        {metrics.badges.map((b) => <span key={b.text} className={`jm-badge jm-${b.kind}${b.emphasized ? " strong" : ""}`} title={b.detail}>{b.text}</span>)}
        <button className="jm-refresh" title={t("刷新期刊指标")} onClick={refresh}><RefreshCw size={11} strokeWidth={2.2} /></button>
      </div>
    );
  } else if (metrics) {
    body = <span className="jm-hint" onContextMenu={menu} title={t("按期刊名「%@」没有查到分区信息，可核对期刊全称后刷新", item.source ?? "")}>{t("easyScholar 未收录该期刊")}</span>;
  } else if (!state?.hasKey) {
    body = <button className="jm-hint link" onClick={settings} title={t("填写 easyScholar 密钥后，这里会显示中科院分区、JCR 分区与影响因子")}><BarChart3 size={12} />{t("设置期刊指标…")}</button>;
  } else if (state.attention && state.status && /密钥|key/i.test(state.status)) {
    body = <button className="jm-hint link" onClick={settings}><AlertTriangle size={12} />{t("easyScholar 密钥无效")}</button>;
  } else if (state.pending > 0 && state.autoFetch) {
    body = <span className="jm-hint"><span className="spinner" />{t("正在获取期刊指标…")}</span>;
  } else {
    body = <button className="jm-hint link" onClick={refresh}><RefreshCw size={12} />{t("获取期刊指标")}</button>;
  }
  return <div className="jm-row">{body}</div>;
}

function LibrarySection({ item }: { item: Item }) {
  const s = getState();
  const dark = useStore((x) => x.dark);
  const itemGroups = useStore((x) => x.itemGroups[item.id]);
  useStore((x) => x.itemTags[item.id]);
  const regular = item.kind === "regular";
  const groups = (itemGroups ?? []).map((id) => s.groups.get(id)).filter(Boolean);
  const addGroupMenu = (): MenuEntry[] => groupsForMenus(getState()).map(({ group, depth }) => ({ label: group.name, indent: depth, checked: itemGroups?.includes(group.id), action: () => call("items.addToGroup", { ids: [item.id], group: group.id, includeSubgroups: false, quiet: true }) }));
  const addTagMenu = (): MenuEntry[] => {
    const st = getState();
    const have = st.itemTags[item.id] ?? [];
    return [...st.tags.filter((tag) => !have.includes(tag.id)).map((tag): MenuEntry => ({ label: tag.name, dot: tag.color, action: () => call("items.setTag", { tag: tag.id, ids: [item.id], on: true }) })), sep, { label: t("新建标签…"), icon: <Plus size={14} />, action: () => newTag([item.id]) }];
  };
  return (
    <>
      <div className="ins-section">{t("文库")}</div>
      {regular && (
        <>
          <Row label={t("评分")}>
            <span className="stars">
              {[1, 2, 3, 4, 5].map((v) => <button key={v} onClick={() => update(item.id, { rating: item.rating === v ? 0 : v })}><Star size={15} fill={v <= item.rating ? "currentColor" : "none"} strokeWidth={1.5} /></button>)}
              {item.rating > 0 && <span className="secondary" style={{ fontSize: 11, marginLeft: 4 }}>{t("%lld 星", item.rating)}</span>}
            </span>
          </Row>
          <Row label={t("状态")}>
            <Segmented accent value={item.readStatus} onChange={(v) => update(item.id, { readStatus: v })} options={s.statics.statuses.map((st) => ({ value: st.raw, label: st.name }))} />
            {item.readStatus === 1 && s.reading[item.id]?.pages && (
              <span className="reading-note"><ReadingRing status={1} fraction={s.reading[item.id].fraction} size={13} />{t("读到第 %lld / %lld 页", s.reading[item.id].page, s.reading[item.id].pages!)}{filesOf(s, item.id).filter((f) => f.isPdf).length > 1 && <span className="ellipsis">{s.files.get(s.reading[item.id].file ?? "")?.title}</span>}</span>
            )}
          </Row>
        </>
      )}
      <Row label={t("分组")}>
        <div className="wrap">
          {groups.map((g) => <Chip key={g!.id} label={g!.name} color={g!.color ?? "#007AFF"} dark={dark} onRemove={() => call("items.removeFromGroup", { ids: [item.id], group: g!.id, includeSubgroups: false })} />)}
          <button className="small-add" onClick={(e) => openMenuAt(e.currentTarget, addGroupMenu())}><Plus size={13} /></button>
        </div>
      </Row>
      <Row label={t("标签")}>
        <div className="wrap">
          {tagsOf(s, item.id).map((tag) => <Chip key={tag.id} label={tag.name} color={tag.color} dark={dark} onRemove={() => call("items.setTag", { tag: tag.id, ids: [item.id], on: false })} />)}
          <button className="small-add" onClick={(e) => openMenuAt(e.currentTarget, addTagMenu())}><Plus size={13} /></button>
        </div>
      </Row>
    </>
  );
}

function FilesSection({ item }: { item: Item }) {
  const s = getState();
  useStore((x) => x.filesByItem[item.id]);
  const files = filesOf(s, item.id);
  return (
    <>
      <div className="ins-section">{t("文件")}</div>
      {files.map((file: FileRec) => (
        <button key={file.id} className={`file-row${file.id === item.defaultFileId && files.length > 1 ? " default" : ""}`} title={file.fileName}
          onClick={() => call("file.open", { id: file.id })}
          onContextMenu={(e) => { e.preventDefault(); openMenu(fileMenu(file), e.clientX, e.clientY); }}>
          {file.isMarkdown ? <FilePen size={14} className="secondary" style={{ flex: "none" }} /> : <FileText size={14} className="secondary" style={{ flex: "none" }} />}
          <span className="ellipsis">{file.title}</span>
          {file.id === item.defaultFileId && <span className="default-badge">{t("默认")}</span>}
        </button>
      ))}
      {item.kind === "regular" && <button className="btn small" style={{ marginTop: 6 }} onClick={() => call("files.attachPick", { item: item.id })}><Paperclip size={12} />{t("添加文件…")}</button>}
    </>
  );
}

let abstractOpen = true;

let moreFieldsOpen = false;

/** One bibliographic field; DOI, arXiv and URL open in the browser. */
/** 参考文献 12 and its papers, the first few until it is opened further (REF-05). */
function LinkedPaperList({ title, ids }: { title: string; ids: string[] }) {
  const [all, setAll] = useState(false);
  const items = useStore((s) => s.items);
  return (
    <div className="linked-list">
      <div className="head"><span>{title}</span><span className="count">{ids.length}</span>{ids.length > 4 && <button className="link-button" onClick={() => setAll(!all)}>{all ? t("收起") : t("显示全部")}</button>}</div>
      {(all ? ids : ids.slice(0, 4)).map((id) => {
        const paper = items.get(id);
        if (!paper) return null;
        const who = [paper.authorsList, paper.year].filter(Boolean).join(" · ");
        return (
          <button key={id} className="paper" title={paper.source ? `${paper.title}\n${paper.source}` : paper.title} onClick={() => revealInLibrary(id)}>
            <FileText size={14} className="secondary" style={{ flex: "none", opacity: paper.defaultFileId ? 1 : 0.5 }} />
            <span className="text"><span className="ellipsis">{paper.title}</span>{who && <span className="who ellipsis">{who}</span>}</span>
          </button>
        );
      })}
    </div>
  );
}

/** The papers of the library this one cites, those that cite it, and those related to it: a click shows them. */
function LinksSection({ item }: { item: Item }) {
  const references = useStore((s) => s.references[item.id]);
  const referencedBy = useStore((s) => s.referencedBy[item.id]);
  const related = useStore((s) => s.related[item.id]);
  const lists: [string, string[]][] = [[t("参考文献"), references ?? []], [t("被引自"), referencedBy ?? []], [t("相关论文"), related ?? []]];
  if (lists.every(([, ids]) => ids.length === 0)) return null;
  return (
    <>
      <div className="ins-section">{t("关联论文")}</div>
      {lists.filter(([, ids]) => ids.length > 0).map(([title, ids]) => <LinkedPaperList key={title} title={title} ids={ids} />)}
    </>
  );
}

function ItemFieldRow({ item, field }: { item: Item; field: ItemFieldRowData }) {
  const value = field.value ?? undefined;
  const link = !value ? undefined : field.key === "doi" ? `https://doi.org/${value}` : field.key === "arxivId" ? `https://arxiv.org/abs/${value}` : field.key === "url" ? value : undefined;
  return <FieldRow label={field.label} value={value} link={link} onCommit={(v) => update(item.id, { [field.key]: v })} />;
}

function InfoPage({ item }: { item: Item }) {
  const [open, setOpen] = useState(abstractOpen);
  const [moreOpen, setMoreOpen] = useState(moreFieldsOpen);
  const types = getState().statics.itemTypes;
  if (item.kind === "standalone") {
    const state = item.metadataState === "Pending" ? t("正在检索元数据…") : item.metadataState === "Failed" ? t("未检索到元数据") : item.metadataState === "NetworkFailed" ? t("网络不可用，稍后自动重试") : t("独立文件");
    return (
      <>
        <div className="ins-title selectable" style={{ overflowWrap: "anywhere" }}>{item.title}</div>
        <div className="secondary" style={{ fontSize: 12, marginTop: 6 }}>{state}</div>
        <div className="wrap" style={{ gap: 8, margin: "12px 0" }}>
          <button className="btn small" onClick={() => call("items.retrieve", { ids: [item.id] })}>{t("重新检索元数据")}</button>
          <button className="btn small" onClick={() => manualMatch(item)}>{t("手动匹配…")}</button>
        </div>
        <FilesSection item={item} />
        <LinksSection item={item} />
        <LibrarySection item={item} />
      </>
    );
  }
  return (
    <>
      <button className="ins-type" onClick={(e) => openMenuAt(e.currentTarget, types.map((ty) => ({ label: ty.name, checked: ty.raw === item.type, action: () => update(item.id, { type: ty.raw }) })))}>{item.typeName}<ChevronDown size={10} /></button>
      <PlainEdit className="ins-title" value={item.title} onCommit={(v) => { if (v) update(item.id, { title: v }); }} />
      <div className="ins-authors"><PlainEdit value={item.authors.map((a) => a.full).join("; ")} placeholder={t("无作者")} title={t("编辑作者")} onCommit={(v) => update(item.id, { authors: v })} /></div>
      {item.citationKey && <div className="ins-key selectable">{item.citationKey}</div>}

      <div className="ins-section">{t("引用")}</div>
      <FieldRow label={t("年份")} value={item.year} onCommit={(v) => update(item.id, { year: v })} />
      {/* The fields that have a value, named for this type of work ("期刊", "所属图书", "授予单位"…), and its venue even when
          empty (#19). A column of "—" for every empty field read as missing data; like Contacts, it shows what there is. */}
      {item.fields.filter((f) => f.key === "source" || !!f.value).map((f) => (
        <Fragment key={f.key}>
          <ItemFieldRow item={item} field={f} />
          {f.key === "source" && item.hasJournal && <JournalMetricsRow item={item} />}
        </Fragment>
      ))}
      {/* The empty ones, this type's first, folded away but there to fill in. */}
      {(() => {
        const empty = [...item.fields.filter((f) => f.key !== "source" && !f.value), ...item.moreFields];
        return empty.length > 0 && (
          <>
            <button className="disclose-head" onClick={() => { moreFieldsOpen = !moreOpen; setMoreOpen(!moreOpen); }}>{moreOpen ? <ChevronDown size={11} /> : <ChevronRight size={11} />}{t("更多字段")}</button>
            {moreOpen && empty.map((f) => <ItemFieldRow key={f.key} item={item} field={f} />)}
          </>
        );
      })()}
      <FieldRow label={t("引用键")} value={item.citationKey} onCommit={(v) => update(item.id, { citationKey: v })} />

      <LibrarySection item={item} />

      {item.abstract && (
        <>
          <div className="ins-section">{t("内容")}</div>
          <button className="disclose-head" onClick={() => { abstractOpen = !open; setOpen(!open); }}>{open ? <ChevronDown size={11} /> : <ChevronRight size={11} />}{t("摘要")}</button>
          {open && <div className="abstract"><PlainEdit multiline value={item.abstract} onCommit={(v) => update(item.id, { abstract: v })} /></div>}
        </>
      )}
      <FilesSection item={item} />
      <LinksSection item={item} />
      <div className="stamps">{t("添加于 %@ · 修改于 %@", formatDateTime(item.dateAdded), formatDateTime(item.dateModified))}</div>
    </>
  );
}

function AnnotationsPage({ item }: { item: Item }) {
  const [results, setResults] = useState<any[] | null>(null);
  const [query, setQuery] = useState("");
  const sha = useStore((s) => filesOf(s, item.id).map((f) => f.id + f.sha).join(","));
  useEffect(() => {
    let live = true;
    setResults(null);
    call("annotations.read", { item: item.id }).then((r) => { if (live) setResults(r); }).catch(() => { if (live) setResults([]); });
    return () => { live = false; };
  }, [item.id, sha]);
  const s = getState();
  const q = query.trim().toLowerCase();
  let total = 0;
  return (
    <>
      <div className="search-small"><Search size={13} /><input placeholder={t("搜索标注")} spellCheck={false} value={query} onChange={(e) => setQuery(e.target.value)} onKeyDown={(e) => e.stopPropagation()} /></div>
      {results === null && <div style={{ textAlign: "center", paddingTop: 30 }}><span className="spinner" style={{ width: 18, height: 18 }} /></div>}
      {results?.map((r) => {
        const file = s.files.get(r.fileId);
        const matching = r.annotations.filter((a: any) => !q || (a.text ?? "").toLowerCase().includes(q) || (a.comment ?? "").toLowerCase().includes(q));
        if (!file || matching.length === 0) return null;
        total += matching.length;
        return (
          <div key={r.fileId}>
            <div className="anno-file"><span className="ellipsis">{file.title}</span><button onClick={() => call("file.open", { id: file.id })}>{t("阅读")}</button></div>
            {matching.map((a: any, i: number) => (
              <button key={i} className="anno-card" style={{ borderLeftColor: a.color }} onClick={() => openReader(file.id, a.page)}>
                {a.text && <div>{a.text}</div>}
                {a.comment && <div className="comment">{a.comment}</div>}
                <div className="meta">{t("第 %lld 页", a.page)}{a.author ? ` · ${a.author}` : ""}</div>
              </button>
            ))}
          </div>
        );
      })}
      {results && total === 0 && (
        <div className="ins-empty" style={{ paddingTop: 40 }}>
          <div>{q ? t("没有匹配的标注") : t("没有标注")}</div>
          {!q && <div style={{ fontSize: 11, marginTop: 4 }}>{t("在 Folio 阅读器中添加的高亮和批注会显示在这里")}</div>}
        </div>
      )}
    </>
  );
}

/** An item's documents where its note is edited (the inspector's 笔记, the reader's notes panel): the note, or one of
 *  the item's Markdown attachments, chosen from the title's menu (which can also add one), and a button to open the one
 *  shown in a tab. The note and the attachments are written in the same editor, here or in a tab. */
export function NoteEditor({ itemId, title, inputRef }: { itemId: string | null; title?: string; inputRef?: React.MutableRefObject<{ focus: () => void } | null> }) {
  const [chosen, setChosen] = useState("");
  useStore((s) => (itemId ? s.filesByItem[itemId] : undefined));
  useStore((s) => s.files);
  const documents = itemId ? filesOf(getState(), itemId).filter((f) => f.isMarkdown) : [];
  const current = documents.find((f) => f.id === chosen);
  useEffect(() => { setChosen(""); }, [itemId]);
  const noteSource = useMemo(() => ({
    key: itemId ? `note:${itemId}` : null,
    load: () => call<string>("note.get", { item: itemId }),
    save: (text: string, base: string) => { call("note.set", { item: itemId, text, base }); },
  }), [itemId]);
  const fileSource = useMemo(() => (current ? markdownSource(current.id) : null), [current?.id]);
  const name = docName;
  const menu = (e: React.MouseEvent<HTMLButtonElement>) => {
    if (!itemId) return;
    openMenuAt(e.currentTarget, [
      { label: t("笔记"), icon: <NotebookText size={14} />, checked: !current, action: () => setChosen("") },
      ...documents.map((f): MenuEntry => ({ label: name(f), icon: <FilePen size={14} />, checked: current?.id === f.id, action: () => setChosen(f.id) })),
      sep,
      { label: t("新建 Markdown 附件"), icon: <Plus size={14} />, action: async () => {
        const id = await call<string>("markdown.attach", { item: itemId, title: t("未命名文档") });
        if (id) setChosen(id);
      } },
    ]);
  };
  return (
    <div className="note-area">
      <div className="note-header">
        <button className="note-switch" disabled={!itemId} onClick={menu}>
          <span className="ellipsis">{current ? name(current) : t("笔记")}</span><ChevronDown size={11} />
        </button>
        <span style={{ flex: 1 }} />
        {itemId && <button className="icon-button" title={t("在标签页中打开")} onClick={() => (current ? openReader(current.id) : openNote(itemId))}><Maximize2 size={13} /></button>}
      </div>
      {title !== undefined && title && <div className="note-sub">{title}</div>}
      {current && fileSource
        ? <MarkdownPanel key={current.id} source={fileSource} className="note-text" placeholder="" />
        : <MarkdownPanel source={noteSource} inputRef={inputRef} className="note-text" placeholder="" />}
    </div>
  );
}

/** A Markdown file in the inspector (MD-01): its name, a button to open it in a tab, and the editor. */
function MarkdownFileInspector({ file }: { file: FileRec }) {
  const focus = useStore((s) => s.markdownFocus === file.id);
  const source = useMemo(() => markdownSource(file.id), [file.id]);
  useEffect(() => { if (focus) setState({ markdownFocus: null }); }, [focus]);
  return (
    <div className="md-inspector">
      <div className="md-file-head">
        <FilePen size={14} className="secondary" style={{ flex: "none" }} />
        <span className="ellipsis" title={file.fileName}>{docName(file)}</span>
        <span style={{ flex: 1 }} />
        <button className="icon-button" title={t("在标签页中打开")} onClick={() => openReader(file.id)}><Maximize2 size={13} /></button>
      </div>
      <MarkdownPanel source={source} focus={focus} className="md-text" placeholder="" />
    </div>
  );
}

/** Where a Markdown file's text comes from and goes to. */
export function markdownSource(fileId: string) {
  return {
    key: `file:${fileId}`,
    load: () => call<string>("markdown.get", { file: fileId }),
    save: (text: string, base: string) => { call("markdown.set", { file: fileId, text, base }); },
  };
}

/** The Markdown file the inspector shows: a selected .md file, or a document item's own file. */
function inspectedMarkdownFile(s: State): FileRec | undefined {
  if (s.fileSelection) {
    const file = s.files.get(s.fileSelection);
    return file?.isMarkdown ? file : undefined;
  }
  if (s.selection.length !== 1) return undefined;
  const item = s.items.get(s.selection[0]);
  return item && isMarkdownItem(item, s) ? s.files.get(item.defaultFileId!) : undefined;
}

/** The chat in the library window, the same one the readers show (CHAT-21). A citation opens its paper in a reader tab at
 *  the page. */
function LibraryChat() {
  const handle = useRef<ChatHandle | null>(null);
  const visible = useStore((s) => s.activeTab === "library");
  return (
    <div className="library-chat">
      <ChatPanel itemId={null} visible={visible} handleRef={handle}
        onCite={(target) => { if (target.itemId) call("item.open", { id: target.itemId, page: target.page, quote: target.quote }); }} />
    </div>
  );
}

export function Inspector() {
  const selection = useStore((s) => s.selection);
  const page = useStore((s) => s.inspectorPage);
  const item = useStore((s) => (s.selection.length === 1 ? s.items.get(s.selection[0]) : undefined));
  const multi = useStore((s) => s.multiSelect);
  const fileSelection = useStore((s) => s.fileSelection);
  const markdown = useStore(inspectedMarkdownFile);
  const scroll = useRef<HTMLDivElement>(null);
  useEffect(() => { scroll.current?.scrollTo(0, 0); }, [item?.id, page]);
  const switcher = (
    <div className="inspector-switch">
      <FitTabs value={page} onChange={(v) => setState({ inspectorPage: v })} options={[
        { value: "info", label: t("信息"), icon: <Info size={15} strokeWidth={1.8} /> }, { value: "annotations", label: t("标注"), icon: <Highlighter size={15} strokeWidth={1.8} /> },
        { value: "notes", label: t("笔记"), icon: <StickyNote size={15} strokeWidth={1.8} /> }, { value: "chat", label: t("对话"), icon: <MessagesSquare size={15} strokeWidth={1.8} /> },
      ]} />
    </div>
  );
  // 对话 (CHAT-17): the library's chat does not follow the selection; it offers it.
  if (page === "chat") return <>{switcher}<LibraryChat /></>;
  // Several papers (or 多选): what can be done to all of them at once.
  if ((multi || selection.length > 1) && !fileSelection) return <>{switcher}<MultiSelectionPanel /></>;
  return (
    <>
      {switcher}
      {page === "info" && markdown
        ? <MarkdownFileInspector key={markdown.id} file={markdown} />
        : page === "notes"
        ? <NoteEditor itemId={item?.id ?? null} />
        : (
          <div className="inspector-scroll" ref={scroll}>
            {!item && <div className="ins-empty">{selection.length > 1 ? t("已选择 %lld 项", selection.length) : t("未选择文献")}</div>}
            {item && page === "info" && <InfoPage key={item.id} item={item} />}
            {item && page === "annotations" && <AnnotationsPage key={item.id} item={item} />}
          </div>
        )}
    </>
  );
}
