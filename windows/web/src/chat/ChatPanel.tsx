// The 对话 tab on Windows (CHAT-01…CHAT-21), in the library's inspector and beside each paper: every one shows the same
// chat, as it is written, with the same text in its message box (the host keeps both). The same as on macOS: the transcript (shared/agent-chat, the same
// renderer as the Mac's), then the message box with what goes with the next message and the agent, model and level
// under it. The window's own buttons take the title bar row's end, so history, new chat and more are in a strip with the
// chat's title over the transcript (on macOS they are in the toolbar).
import { useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { AlertCircle, ArrowUp, BookOpenText, ChartColumn, ChevronDown, Clock, Box, Ellipsis, FileText, Link2, ListChecks, NotebookPen, Plus, Quote,
  Sigma, MessageSquareText, Square, SquarePen, X, BookA, CheckCircle2, Circle, Folder, Inbox, Library, Gauge, Check, ChevronRight, MessagesSquare,
  Pencil, Pause, Search, Trash2, ArrowLeftRight, Tag, FolderSearch, ListOrdered, FilePlus2, Layers, Settings, Waypoints, Code } from "lucide-react";
import { groupModels, modelProvider, modelShortName, mountTranscript, type FigureRect, type FigureResult, type Message, type Outgoing, type Transcript } from "@folio/agent-chat";
import { call, on } from "../rpc";
import { t } from "../i18n";
import { getState, groupsForMenus, setSetting, useStore, type Item } from "../store";
import { openMenu, openMenuAt, type MenuEntry } from "../ui/menu";
import { askText, confirm, openSheet, Sheet } from "../ui/sheet";
import { ServiceLogo, serviceLogoSource } from "../ui/serviceLogo";
import { keepTyping } from "../ui/util";
import { newMarkdownDocumentWith } from "../commands";
import { GROUP_MIME, ITEMS_MIME } from "../library/Sidebar";
import { cutFigure } from "./chatFigure";
import { openFigureCanvas } from "./figureCanvas";
import { contextWords, trigger } from "./draft";
import "./chat.css";

export interface AgentInfo { id: string; serviceId: string; name: string; effortLevels: string[] }
/** For a model, `levels` are the thinking levels its agent states for it (null: it does not say; empty: none). */
interface Choice { value: string; name: string; description?: string | null; levels?: string[] | null }
interface Option { id: string; name: string; category: "model" | "effort" | "mode" | "other"; current?: string | null; choices: Choice[] }
interface ContextItem { id: string; kind: string; ref: string; label: string; page?: number | null }
/** `item`: the paper it was selected in. */
export interface Selection { text: string; page: number; label: string; item?: string | null }
/** The message box: what is being written, and the selections waiting with it. */
interface Box { draft: string; quotes: Selection[] }
/** `messages`: as this panel has them; the host sends them only with another chat, and each as "chat.message". */
interface ChatState {
  conversation: { id: string; title: string; agent: string; model?: string | null; effort?: string | null; sessionId?: string | null };
  context: ContextItem[];
  messages: Message[];
  options: Option[];
  commands: { name: string; description: string; hint?: string | null }[];
  papers: { label: string; itemId: string; title: string }[];
  isRunning: boolean;
  /** An agent chosen while another was answering: it takes over when that answer ends (CHAT-16). */
  pending?: { agent: string; model?: string | null; effort?: string | null } | null;
  isConnecting: boolean;
  status: string;
  isStarted: boolean;
  canContinue: boolean;
  /** The agents that answered (CHAT-16). */
  agents?: string[];
  actions: { id: string; name: string }[];
  /** Asked while an answer is being written: they wait for it. */
  queue?: { id: string; text: string; editable: boolean }[];
  /** How full the agent's context is, when it says so (tokens). */
  contextUsage?: { used: number; size: number } | null;
}

export interface ChatHandle {
  /** "问智能体": the selection waits in the message box. */
  ask(selection: Selection): void;
  /** "解释": sent at once. */
  explain(selection: Selection): void;
  focus(): void;
}

const LABELS = () => ({
  thinking: t("正在思考…"), thoughtFor: t("思考了 %@ 秒"), seconds: t("%@ 秒"), allowOnce: t("允许一次"), allowForChat: t("本对话内允许"), reject: t("拒绝"),
  allowed: t("已允许"), rejected: t("已拒绝"), cancelled: t("已取消"), wantsTo: t("智能体想要"), copy: t("拷贝"), copied: t("已拷贝"),
  insertNote: t("插入笔记"), inserted: t("已插入笔记"), askAbout: t("追问"), newMessages: t("新消息"), added: t("已添加"), plan: t("计划"),
  page: t("第 %@ 页"), stopped: t("已停止"), input: t("输入"), output: t("输出"), steps: t("%@ 个步骤"), answeredBy: t("以下由 %@ 回答"), figureLoading: t("正在取出 %@…"), figureOpen: t("在阅读器中打开这一页"), figureExpand: t("在画布中展开"), figureWhole: t("整张图"), figureAdjust: t("拖动方框或它的四角可调整范围"), figureReset: t("恢复自动识别的范围"), contents: t("目录"),
  stepKinds: { read: t("读取 %@ 处"), search: t("搜索 %@ 次"), execute: t("运行 %@ 条命令"), edit: t("修改 %@ 个文件"), fetch: t("查看 %@ 个网页"), other: t("%@ 个其他步骤") },
  errorActions: { login: t("在终端中登录"), settings: t("打开设置"), retry: t("重试") },
});

/** Thinking levels in the agent's own words (low, medium, high, xhigh …). */
const effortName = (level: string) => level;
/** A model whose name carries its level (Antigravity's "…-high"): no separate level to choose. */
const effortInModelName = (model?: string | null) => !!model && /(?:[-:](low|medium|high|xhigh|thinking)|:(off|minimal|max))$/i.test(model.trim());

let nextKey = 1;

/** What each quick action does, under its name in an empty chat (as on macOS). */
export const ACTION_HINTS: Record<string, string> = {
  "explain-paper": "讲透它要解决的矛盾、关键想法和每个模块为何有效", "figure-tour": "在论文的框架图上标出每个模块并逐个讲解",
  "code-walkthrough": "对照官方代码讲清每个模块怎么实现", "figure-table": "看懂图表的数据和它支撑的结论", "math-derivation": "补全推导步骤，解释每个符号",
  "critical-review": "优点、不足和该问作者的问题", "compare-papers": "并排比较几篇论文", "glossary": "列出术语和缩写及其含义", "reading-notes": "整理成可插入笔记的阅读笔记",
  "literature-review": "按主题梳理几篇论文的异同和脉络", "organize-library": "先给出分组方案，同意后才改动文献库",
  "find-related": "在文献库里找相关的论文，未读的在前", "reading-list": "排出阅读顺序和每篇的读法",
};
const ACTION_ICONS: Record<string, typeof MessageSquareText> = {
  "explain-paper": BookOpenText, "figure-tour": Waypoints, "code-walkthrough": Code, "figure-table": ChartColumn, "math-derivation": Sigma, "critical-review": ListChecks, "compare-papers": FileText,
  "glossary": BookA, "reading-notes": NotebookPen,
  "literature-review": Layers, "organize-library": Folder, "find-related": FolderSearch, "reading-list": ListOrdered,
};

/** The models each agent lists itself (read once per agent), for before its session reports them. */
const listedModels = new Map<string, Promise<Choice[]>>();

/** At most `limit` characters, the middle left out. */
const short = (text: string, limit: number) => text.length <= limit ? text : text.slice(0, (limit - 1) >> 1) + "…" + text.slice(text.length - (limit - 1 - ((limit - 1) >> 1)));

function ProviderIcon({ model, size = 14 }: { model: string; size?: number }) {
  const icon = modelProvider(model)?.icon;
  return icon ? <ServiceLogo id={icon} size={size} /> : <Box size={size - 1} strokeWidth={1.6} />;
}

export function ChatPanel({ itemId, handleRef, onCite, visible }: {
  /** The paper read beside the chat, which is offered to it; null in the library, which offers its selection. */
  itemId: string | null;
  /** On screen: a hidden panel does not draw what is streamed until it shows again. */
  visible: boolean;
  handleRef: React.MutableRefObject<ChatHandle | null>;
  onCite: (target: { itemId: string | null; page: number; quote: string | null }) => void;
}) {
  /** This panel, so that it does not hear its own typing back. */
  const key = useMemo(() => `chat-${nextKey++}-${Math.random().toString(36).slice(2, 8)}`, []);
  const inLibrary = itemId === null;
  const [state, setChatState] = useState<ChatState | null>(null);
  const [agents, setAgents] = useState<AgentInfo[] | null>(null);
  const [{ draft, quotes }, showBox] = useState<Box>({ draft: "", quotes: [] });
  const boxNow = useRef<Box>({ draft: "", quotes: [] });
  const [listIndex, setListIndex] = useState(0);
  /** Where the "/" or "@" stands whose list was closed with Esc: it stays closed for that one. */
  const [dismissed, setDismissed] = useState<number | null>(null);
  /** Where the caret stands in the message box, for a "@" in the middle of what is written. */
  const [caret, setCaret] = useState(0);
  /** Where it goes with the next text shown (a paper chosen for a "@"). */
  const caretNext = useRef<number | null>(null);
  const listBox = useRef<HTMLDivElement>(null);
  const [popover, setPopover] = useState<{ kind: "picker" | "history"; anchor: DOMRect } | null>(null);
  /** A library drag is over the panel (CHAT-18). */
  const [dropping, setDropping] = useState(false);
  const transcriptHost = useRef<HTMLDivElement>(null);
  const transcript = useRef<Transcript | null>(null);
  const box = useRef<HTMLTextAreaElement>(null);
  const stateRef = useRef(state); stateRef.current = state;
  const itemMap = useStore((s) => s.items);
  const items = useMemo(() => [...itemMap.values()], [itemMap]);
  const theme = useStore((s) => s.settings.appearance);

  const takeBox = (next: Box) => { boxNow.current = next; showBox(next); };
  /** Changes the message box here and in every other panel. */
  const edit = (change: Partial<Box>) => {
    takeBox({ ...boxNow.current, ...change });
    if (stateRef.current) call("chat.box", { from: key, ...boxNow.current }).catch(() => {});
  };
  const setDraft = (value: string | ((d: string) => string)) => edit({ draft: typeof value === "string" ? value : value(boxNow.current.draft) });
  const addQuote = (q: Selection) => edit({ quotes: [...boxNow.current.quotes, { ...q, item: q.item ?? itemId }] });

  // The chat as it is, with what is being written to it.
  const opening = useRef(false);
  const alive = useRef(true);
  const open = () => {
    if (opening.current) return;
    opening.current = true;
    call<{ state: ChatState; agents: AgentInfo[]; draft: string; quotes: Selection[] }>("chat.open").then((r) => {
      if (!alive.current) return;
      stateRef.current = r.state;
      setChatState(r.state);
      setAgents(r.agents);
      // A selection asked about while the panel was opening joins those already waiting.
      const early = boxNow.current.quotes;
      takeBox({ draft: r.draft, quotes: r.quotes });
      if (early.length) edit({ quotes: [...r.quotes, ...early] });
    }).catch((e) => call("toast.show", { message: String(e?.message ?? e), icon: "warning" })).finally(() => { opening.current = false; });
  };
  useEffect(() => { alive.current = true; open(); return () => { alive.current = false; }; }, []);
  // Where the pointer was in the transcript: a menu for its buttons opens there.
  const pointer = useRef({ x: 0, y: 0 });
  useEffect(() => on("chat.state", ({ state: next }) => {
    const shown = stateRef.current;
    if (!shown) return;
    if (!next.messages && shown.conversation.id !== next.conversation.id) { open(); return; }
    stateRef.current = { ...next, messages: next.messages ?? shown.messages };
    // (The messages as they are when React comes to it: more may have been added meanwhile.)
    setChatState((s) => ({ ...next, messages: next.messages ?? s?.messages ?? [] }));
  }), []);
  useEffect(() => on("chat.message", (d) => {
    if (visibleRef.current) {
      shownMessages.current.add(d.message.id);
      transcript.current?.update(withLook(d.message));
    } else missed.current = true;
    setChatState((s) => s && { ...s, messages: upsert(s.messages, d.message) });
  }), []);
  useEffect(() => on("chat.box", (d) => { if (d.from !== key) takeBox({ draft: d.draft, quotes: d.quotes }); }), []);
  useLayoutEffect(() => {
    if (caretNext.current != null) box.current?.setSelectionRange(caretNext.current, caretNext.current);
    caretNext.current = null;
    if (box.current && visible) autosize(box.current);
  }, [draft, visible, state != null]);

  // While the tab shows, the agent starts ahead of the first message, so the pickers list its own models.
  const agentId = state?.conversation.agent;
  const [models, setModels] = useState<{ agent: string; list: Choice[] | null }>({ agent: "", list: null });
  useEffect(() => {
    if (!visible || !agentId) return;
    call("chat.connect").catch(() => {});
    if (!listedModels.has(agentId)) listedModels.set(agentId, call<Choice[]>("chat.models", { agent: agentId }).catch(() => []));
    setModels({ agent: agentId, list: null });
    let alive = true;
    listedModels.get(agentId)!.then((list) => { if (alive) setModels({ agent: agentId, list }); });
    return () => { alive = false; };
  }, [visible, agentId, state?.conversation.id]);
  // Every agent's models, for the picker's submenus (agent ▸ model ▸ level).
  const [allModels, setAllModels] = useState<Record<string, Choice[]>>({});
  useEffect(() => {
    if (!visible || !agents) return;
    let alive = true;
    for (const a of agents) {
      if (!listedModels.has(a.id)) listedModels.set(a.id, call<Choice[]>("chat.models", { agent: a.id }).catch(() => []));
      listedModels.get(a.id)!.then((list) => { if (alive) setAllModels((m) => ({ ...m, [a.id]: list })); });
    }
    return () => { alive = false; };
  }, [visible, agents]);

  // The transcript, drawn by the renderer shared with macOS. Its host exists once the session has loaded.
  const loaded = state != null;
  const shownConversation = useRef<string | null>(null);
  const shownMessages = useRef(new Set<string>());
  const visibleRef = useRef(visible); visibleRef.current = visible;
  /** Something was streamed while the panel was hidden. */
  const missed = useRef(false);
  useEffect(() => {
    if (!loaded || !transcriptHost.current) return;
    transcript.current = mountTranscript(transcriptHost.current, (m) => handleOutgoing(m), { labels: LABELS() });
    transcriptHost.current.setAttribute("data-theme", document.documentElement.dataset.theme === "dark" ? "dark" : "light");
    return () => { transcript.current?.destroy(); transcript.current = null; shownConversation.current = null; };
  }, [loaded]);
  // A state redraws the transcript when the conversation changes or brings messages it has not shown (the user's own,
  // in the state's order); streamed ones arrive as "chat.message".
  useEffect(() => {
    if (!state || !transcript.current || !visible) return;
    transcript.current.setPapers(state.papers);
    if (shownConversation.current !== state.conversation.id || missed.current) {
      missed.current = false;
      shownConversation.current = state.conversation.id;
      shownMessages.current = new Set(state.messages.map((m) => m.id));
      transcript.current.setMessages(state.messages.map(withLook));
    } else if (state.messages.some((m) => !shownMessages.current.has(m.id))) {
      shownMessages.current = new Set(state.messages.map((m) => m.id));
      transcript.current.setMessages(state.messages.map(withLook));
    }
  }, [loaded, visible, state?.conversation.id, state?.papers, state?.messages]);
  useEffect(() => {
    const dark = document.documentElement.dataset.theme === "dark";
    transcriptHost.current?.setAttribute("data-theme", dark ? "dark" : "light");
  }, [theme]);
  // What the agent is doing (starting, a step's progress) shows under its answer in the transcript, as on macOS.
  useEffect(() => {
    if (!state || !transcript.current) return;
    const name = agents?.find((a) => a.id === state.conversation.agent)?.name ?? state.conversation.agent;
    transcript.current.setStatus(state.isRunning ? (state.isConnecting ? t("正在启动 %@…", name) : state.status || null) : null);
  }, [loaded, state?.isRunning, state?.isConnecting, state?.status, agents]);

  // Each answer's agent as the transcript shows it (CHAT-16): its name and logo.
  const agentsRef = useRef(agents);
  agentsRef.current = agents;
  const withLook = (m: Message): Message => {
    if (!m.author) return m;
    const info = agentsRef.current?.find((a) => a.id === m.author!.agent);
    const logo = info ? serviceLogoSource(info.serviceId) : null;
    return { ...m, author: { ...m.author, name: info?.name ?? m.author.agent, icon: logo?.url ?? null, template: logo?.mono ?? false } };
  };

  // 插入笔记: the paper read beside the chat, when the chat is about no other; the chat's one paper, in the library; else
  // a menu of its papers and a new document.
  const insertNote = (messageId: string, text: string) => {
    const done = (r: { added: boolean; document?: boolean } | null) => transcript.current?.flash(messageId,
      r?.document ? t("已新建 Markdown 文档") : r?.added === false ? t("笔记中已有这段回答") : t("已插入笔记"));
    const papers = stateRef.current?.papers ?? [];
    const only = !inLibrary && papers.every((p) => p.itemId === itemId) ? itemId : inLibrary && papers.length === 1 ? papers[0].itemId : null;
    if (only) {
      call<{ added: boolean } | null>("chat.insertNote", { text, item: only }).then(done);
      return;
    }
    const newDocument = () => newMarkdownDocumentWith(text, t("对话摘录")).then((ok) => ok && done({ added: true, document: true }));
    if (papers.length === 0) { newDocument(); return; }
    // Inserted only once a place is chosen: closing the menu leaves the button as it was.
    transcript.current?.setInserted(messageId, false);
    const chosen = (run: () => void) => () => { transcript.current?.setInserted(messageId, true); run(); };
    openMenu([
      { kind: "title", label: t("插入到哪里？") },
      ...papers.map((p) => ({ label: t("%@ 的笔记 · %@", p.label, short(p.title, 40)), icon: <NotebookPen size={14} />,
        action: chosen(() => call<{ added: boolean }>("chat.insertNote", { text, item: p.itemId }).then(done)) })),
      { kind: "separator" },
      { label: t("新建 Markdown 文档"), icon: <FilePlus2 size={14} />, action: chosen(newDocument) },
    ] as MenuEntry[], pointer.current.x, pointer.current.y);
  };

  // What is offered to the chat (CHAT-17, CHAT-21), dashed and never added on its own: the paper being read; in the
  // library, the selected papers, else the group or tag shown.
  const selection = useStore((x) => x.selection);
  const scope = useStore((x) => x.scope);
  const groupMap = useStore((x) => x.groups);
  const tagList = useStore((x) => x.tags);
  const suggestion = useMemo(() => {
    if (!state) return null;
    const present = new Set(state.context.map((c) => `${c.kind}:${c.ref}`));
    if (!inLibrary) {
      const paper = itemId ? itemMap.get(itemId) : undefined;
      if (!paper || paper.trashed || present.has(`item:${paper.id}`)) return null;
      return { label: short(paper.title, 28), icon: <FileText size={11} />, items: [{ kind: "item", ref: paper.id, label: paper.title }] };
    }
    if (selection.length) {
      const papers = selection.map((id) => itemMap.get(id)).filter((i): i is Item => !!i && !i.trashed && !present.has(`item:${i.id}`));
      if (!papers.length) return null;
      return { label: papers.length === 1 ? short(papers[0].title, 28) : t("已选 %lld 篇", papers.length), icon: <FileText size={11} />,
               items: papers.map((i) => ({ kind: "item", ref: i.id, label: i.title })) };
    }
    if (scope.startsWith("group:")) {
      const group = groupMap.get(scope.slice(6));
      if (!group || present.has(`group:${group.id}`)) return null;
      return { label: t("分组：%@", group.name), icon: <Folder size={11} />, items: [{ kind: "group", ref: group.id, label: group.name }] };
    }
    if (scope.startsWith("tag:")) {
      const tag = tagList.find((x) => `tag:${x.id}` === scope);
      if (!tag || present.has(`tag:${tag.id}`)) return null;
      return { label: t("标签：%@", tag.name), icon: <Tag size={11} />, items: [{ kind: "tag", ref: tag.id, label: tag.name }] };
    }
    return null;
  }, [inLibrary, itemId, state?.context, selection, scope, groupMap, tagList, itemMap]);

  // The figures cut for this chat, as the transcript was given them.
  const figureResults = useRef(new Map<string, FigureResult>());
  const handleOutgoing = (m: Outgoing) => {
    switch (m.type) {
      case "cite": onCite({ itemId: m.itemId ?? stateRef.current?.papers.find((p) => p.label === m.label)?.itemId
        ?? stateRef.current?.papers[0]?.itemId ?? null, page: m.page, quote: m.quote }); break;
      case "permission": call("chat.answer", { id: m.id, answer: m.answer }); break;
      case "copy": call("shell.copy", { text: m.text }); if (!m.code) transcript.current?.flash(m.messageId, t("已拷贝")); break;
      case "insertNote": insertNote(m.messageId, m.text); break;
      // After what is already written there.
      case "askAbout": setDraft((d) => (d.trim() ? d + (d.endsWith("\n") ? "" : "\n") : "") + t("关于「%@」：", m.text)); box.current?.focus(); break;
      // A figure tour (CHAT-20): the figure cut out of the paper's PDF.
      case "figure": {
        const paper = m.itemId ?? stateRef.current?.papers.find((p) => p.label.toUpperCase() === (m.label ?? "").toUpperCase())?.itemId
          ?? stateRef.current?.papers[0]?.itemId ?? null;
        // Each part's labels (earlier transcripts sent one label per part).
        const anchors = (m.anchors as unknown[]).map((a) => (Array.isArray(a) ? a.map(String) : [String(a)]));
        // With the boxes the user adjusted on the canvas before, kept with the chat.
        Promise.all([cutFigure(paper, m.page, m.figure, anchors), call<{ manual?: (FigureRect | null)[] } | null>("chat.figureEdits", { id: m.id }).catch(() => null)])
          .then(([result, edits]) => {
            const shown = edits?.manual && result.src ? { ...result, manual: edits.manual } : result;
            figureResults.current.set(m.id, shown);
            transcript.current?.setFigure(m.id, shown);
          });
        break;
      }
      // Boxes adjusted by hand on the canvas: kept with the chat; the transcript's figure follows.
      case "figureBoxes": {
        call("chat.figureEdits", { id: m.id, manual: m.manual });
        const result = figureResults.current.get(m.id);
        if (result) {
          const shown = { ...result, manual: m.manual };
          figureResults.current.set(m.id, shown);
          transcript.current?.setFigure(m.id, shown);
        }
        break;
      }
      // ⤢: the figure tour on a canvas over the whole window.
      case "figureCanvas": openFigureCanvas(m.data, m.index, stateRef.current?.papers ?? [], (out) => handleOutgoing(out)); break;
      case "openLink": call("shell.open", { target: m.url }); break;
      case "errorAction":
        if (m.action === "login") call("chat.terminal", { action: "login" });
        else if (m.action === "settings") openChatSettings();
        else if (m.action === "retry") call("chat.retry");
        break;
    }
  };

  // What the user asks for here and now takes the transcript to its end; a message that waited its turn leaves them
  // where they read.
  const ask = (method: string, params: Record<string, unknown>) => {
    if (method === "chat.sendNow" || !stateRef.current?.isRunning) transcript.current?.scrollToBottom();
    call(method, params);
  };

  handleRef.current = {
    ask: (selection) => { addQuote(selection); setTimeout(() => box.current?.focus(), 0); },
    // Alone and at once (after the answer being written), leaving what is being typed and the selections waiting with it
    // as they are.
    explain: (selection) => {
      if (!stateRef.current) { addQuote(selection); return; }
      ask("chat.send", { text: t("请解释这段内容：它在说什么，为什么重要，与上下文有什么关系。"), quotes: [{ ...selection, item: itemId }] });
    },
    focus: () => box.current?.focus(),
  };

  // (While an answer is being written, what is sent waits for it.)
  const send = (text = draft, withQuotes = quotes) => {
    if (!state) return;
    const clean = text.trim();
    if (!clean && withQuotes.length === 0) return;
    ask("chat.send", { text: clean || t("请解释这段内容。"), quotes: withQuotes });
    edit({ draft: "", quotes: [] });
  };

  const asked = trigger(draft, caret);

  // The "/" and "@" list: closed for one of them by Esc, open again for the next; its chosen row stays in view.
  useEffect(() => { setListIndex(0); setDismissed((at) => (at === (asked?.index ?? null) ? at : null)); }, [draft]);
  useEffect(() => { listBox.current?.children[listIndex]?.scrollIntoView({ block: "nearest" }); }, [listIndex]);

  if (!state || !agents) return <div className="chat-panel"><div className="chat-loading"><span className="spinner" /></div></div>;
  if (agents.length === 0) return <NoAgents onRetry={() => call<{ agents: AgentInfo[] }>("chat.agents", { refresh: true }).then((r) => setAgents(r.agents))} />;

  const agent = agents.find((a) => a.id === state.conversation.agent) ?? { id: state.conversation.agent, serviceId: state.conversation.agent, name: state.conversation.agent, effortLevels: [] };
  const option = (category: "model" | "effort"): Option | null => {
    const reported = state.options.find((o) => o.category === category && o.choices.length > 0);
    if (reported) return reported;
    if (category === "effort" && agent.effortLevels.length)
      return { id: "folio.effort", name: "Effort", category, current: state.conversation.effort, choices: agent.effortLevels.map((v) => ({ value: v, name: v })) };
    const listed = models.agent === agent.id ? models.list : null;
    if (category === "model" && listed?.length)
      return { id: "folio.model", name: "Model", category, current: state.conversation.model, choices: listed };
    return null;
  };
  const list = !asked || asked.index === dismissed ? null : popupList(asked.text, state, items);
  const selected = list ? Math.min(listIndex, list.length - 1) : 0;

  const pick = (entry: ListEntry) => {
    setListIndex(0);
    if (entry.kind === "action") { setDraft(""); ask("chat.run", { skill: entry.id }); }
    else if (entry.kind === "command") setDraft("/" + entry.name + " ");
    else {
      if (asked) {
        caretNext.current = asked.index;
        setDraft(draft.slice(0, asked.index) + draft.slice(asked.index + asked.text.length));
      }
      call("chat.addContext", { items: [{ kind: "item", ref: entry.item.id, label: entry.item.title }] });
    }
    box.current?.focus();
  };

  const onKeyDown = (e: React.KeyboardEvent<HTMLTextAreaElement>) => {
    keepTyping(e);
    if (e.nativeEvent.isComposing) return;
    if (list?.length && (e.key === "ArrowDown" || e.key === "ArrowUp")) {
      e.preventDefault();
      setListIndex((i) => e.key === "ArrowDown" ? Math.min(list.length - 1, i + 1) : Math.max(0, Math.min(i, list.length - 1) - 1));
      return;
    }
    if (e.key === "Escape") {
      if (list?.length) { e.preventDefault(); setDismissed(asked!.index); }
      else if (state.isRunning) { e.preventDefault(); call("chat.cancel"); }
      return;
    }
    if (e.key === "Enter" && !e.shiftKey && !e.altKey) {
      e.preventDefault();
      if (list?.length) pick(list[selected]);
      else send();
    }
  };

  const choose = (category: "model" | "effort", value: string) => call("chat.choose", { category, value });
  // Who answers and how, chosen left to right as on macOS: an agent, then one of its models, then a thinking level.
  const select = (a: AgentInfo, model: string | null, effort: string | null) => {
    if (a.id !== agent.id || state.pending) {
      // Another agent at any time (CHAT-16): it is told what was said before it joined; chosen while an answer is being
      // written, it takes over when that answer ends.
      setSetting("chatAgent", a.id);
      call("chat.chooseAgent", { agent: a.id, model, effort });
      if (a.id !== agent.id) return;
    }
    if (model && model !== state.conversation.model) choose("model", model);
    if (effort) choose("effort", effort);
  };
  const reportedModel = option("model"), reportedEffort = option("effort");
  // Each model with the thinking levels its agent states for it, as on macOS: what the chat's session reported, else
  // what Folio read of the agent (a probe of it, DeepSeek Harness's list, its configuration).
  const modelsOf = (a: AgentInfo): Choice[] => a.id === agent.id && reportedModel?.choices.length ? reportedModel.choices : allModels[a.id] ?? [];
  const levelsOf = (a: AgentInfo, model: string | null): Choice[] => {
    if (effortInModelName(model)) return [];
    // The agent's default model is a model too: its own levels.
    const resolved = model ?? (a.id === agent.id ? reportedModel?.current ?? null : a.id === "deepseek" ? "deepseek-v4-flash" : null);
    const same = (c: Choice) => c.value === resolved || (!!resolved && c.value.endsWith("/" + resolved));
    const stated = resolved ? (modelsOf(a).find(same) ?? (allModels[a.id] ?? []).find(same))?.levels : null;
    if (stated) return stated.map((v) => ({ value: v, name: v }));
    if (a.id === agent.id && reportedEffort && (!model || model === (reportedModel?.current ?? state.conversation.model))) return reportedEffort.choices;
    if (a.id === "deepseek") return ((allModels[a.id] ?? []).find((c) => c.value === resolved)?.levels ?? []).map((v) => ({ value: v, name: v }));
    return a.effortLevels.map((v) => ({ value: v, name: v }));
  };
  // From the library: a reader with one of the chat's papers, and the chat beside it.
  const papersHere = state.context.filter((c) => c.kind === "item");
  const continueIn = (ref: string) => {
    setSetting("readerRightTab", "chat");
    call("item.open", { id: ref });
  };
  const moreMenu = (el: Element) => openMenuAt(el, [
    ...(itemId === null && papersHere.length === 1 ? [{ label: t("在阅读器中继续"), action: () => continueIn(papersHere[0].ref) }] : []),
    ...(itemId === null && papersHere.length > 1
      ? [{ label: t("在阅读器中继续"), submenu: papersHere.map((p) => ({ label: p.label.length > 48 ? p.label.slice(0, 47) + "…" : p.label, action: () => continueIn(p.ref) })) }] : []),
    { label: t("在终端中继续"), disabled: !state.canContinue, action: () => call("chat.terminal", { action: "continue" }) },
    // Other agents answered too: the agent's own session has only its part.
    ...(state.canContinue && (state.agents ?? []).some((x) => x !== agent.id)
      ? [{ label: t("终端里只有 %@ 参与的部分", agent.name), disabled: true }] : []),
    { label: t("在资源管理器中显示工作文件夹"), disabled: !state.isStarted, action: () => call("chat.reveal") },
    { kind: "separator" },
    { label: t("对话设置…"), action: openChatSettings },
  ]);
  const addMenu = (el: Element) => openMenuAt(el, [
    { label: t("文献库中的论文…"), action: async () => {
      const chosen = await openSheet<Item[]>((close) => <PaperPicker exclude={new Set(state.context.filter((c) => c.kind === "item").map((c) => c.ref))} close={close} />);
      if (chosen?.length) call("chat.addContext", { items: chosen.map((i) => ({ kind: "item", ref: i.id, label: i.title })) });
    } },
    ...(!itemId || state.context.some((c) => c.kind === "item" && c.ref === itemId) ? [] : [{ label: t("当前论文"), action: () => {
      const item = getState().items.get(itemId);
      if (item) call("chat.addContext", { items: [{ kind: "item", ref: item.id, label: item.title }] });
    } } as MenuEntry]),
    { kind: "separator" },
    { label: t("本地文件…"), action: async () => {
      const paths = await call<string[]>("pick.file", { multiple: true });
      if (paths?.length) call("chat.addContext", { items: paths.map((p) => ({ kind: "file", ref: p, label: p.split(/[\\/]/).pop() ?? p })) });
    } },
    { label: t("网页链接…"), action: async () => {
      const text = (await askText(t("添加网页链接"), "https://"))?.trim();
      if (text && /^https?:\/\//i.test(text)) call("chat.addContext", { items: [{ kind: "url", ref: text, label: new URL(text).host }] });
    } },
  ]);
  /** The chat is about papers (those added to it), not the library as a whole. */
  const aboutPapers = state.context.some((c) => c.kind !== "selection");
  const model = option("model"), effort = option("effort");
  const modelCurrent = model?.current ?? state.conversation.model ?? "";
  const modelName = model?.choices.find((c) => c.value === modelCurrent)?.name ?? (modelCurrent || t("默认模型"));
  const effortCurrent = effort?.current ?? "";
  const loadingModels = !model && (state.isConnecting || (models.agent === agent.id && models.list === null) || models.agent !== agent.id);
  const empty = !draft.trim() && quotes.length === 0;
  // An agent chosen while this one answers shows already: the next message goes to it.
  const pendingAgent = state.pending ? agents.find((a) => a.id === state.pending!.agent) : undefined;
  const shownAgent = pendingAgent ?? agent;
  const shownModel = state.pending ? state.pending.model ?? "" : modelCurrent;
  const shownModelName = state.pending ? ((allModels[shownAgent.id] ?? []).find((c) => c.value === shownModel)?.name ?? (shownModel || t("默认模型"))) : modelName;
  const shownEffort = state.pending ? state.pending.effort ?? "" : effortCurrent;

  const header = (
    <div className="chat-strip">
      <span className="chat-strip-title" title={state.conversation.title}>{state.isStarted ? state.conversation.title : t("新对话")}</span>
      <button title={t("历史对话")} className={popover?.kind === "history" ? "on" : ""}
        onClick={(e) => setPopover(popover?.kind === "history" ? null : { kind: "history", anchor: e.currentTarget.getBoundingClientRect() })}><Clock size={15} strokeWidth={1.8} /></button>
      <button title={t("新对话")} disabled={!state.isStarted} onClick={() => call("chat.new")}><SquarePen size={15} strokeWidth={1.8} /></button>
      <button title={t("更多")} onClick={(e) => moreMenu(e.currentTarget)}><Ellipsis size={15} strokeWidth={1.8} /></button>
    </div>
  );

  const dragged = (e: React.DragEvent) => e.dataTransfer.types.includes(ITEMS_MIME) || e.dataTransfer.types.includes(GROUP_MIME);
  const dropIn = (e: React.DragEvent) => {
    setDropping(false);
    if (!dragged(e)) return;
    e.preventDefault();
    const present = new Set(state.context.map((c) => `${c.kind}:${c.ref}`));
    const items = [
      ...(e.dataTransfer.getData(ITEMS_MIME) || "").split("\n").filter(Boolean).map((id) => itemMap.get(id))
        .filter((i): i is Item => !!i && !i.trashed).map((i) => ({ kind: "item", ref: i.id, label: i.title })),
      ...[e.dataTransfer.getData(GROUP_MIME)].filter(Boolean).map((id) => groupMap.get(id)).filter((g): g is NonNullable<typeof g> => !!g)
        .map((g) => ({ kind: "group", ref: g.id, label: g.name })),
    ].filter((x) => !present.has(`${x.kind}:${x.ref}`));
    if (items.length) call("chat.addContext", { items });
    box.current?.focus();
  };

  return (
    <div className={`chat-panel${dropping ? " dropping" : ""}`}
      onDragEnter={(e) => { if (dragged(e)) { e.preventDefault(); setDropping(true); } }}
      onDragOver={(e) => { if (dragged(e)) { e.preventDefault(); e.dataTransfer.dropEffect = "copy"; } }}
      onDragLeave={(e) => { if (!e.currentTarget.contains(e.relatedTarget as Node)) setDropping(false); }}
      onDrop={dropIn}>
      {dropping && <div className="chat-drop"><span><Plus size={13} strokeWidth={2.6} />{t("松手加入对话")}</span></div>}
      {header}
      {popover?.kind === "history" && (
        <Popover anchor={popover.anchor} place="below" width={360} onClose={() => setPopover(null)}>
          <History itemId={itemId} current={state.conversation.id} agents={agents} close={(id) => {
            setPopover(null);
            if (id) call("chat.load", { id });
          }} />
        </Popover>
      )}
      {popover?.kind === "picker" && (
        <Popover anchor={popover.anchor} place="above" width={580} onClose={() => setPopover(null)}>
          <RunPicker agents={agents} started={state.isStarted} running={state.isRunning} modelsOf={modelsOf} levelsOf={levelsOf}
            current={state.pending ? { agent: state.pending.agent, model: state.pending.model ?? null, effort: state.pending.effort ?? null }
              : { agent: agent.id, model: reportedModel?.current ?? state.conversation.model ?? null, effort: reportedEffort?.current ?? state.conversation.effort ?? null }}
            answering={agent.id}
            loading={(a) => allModels[a.id] === undefined || (a.id === agent.id && state.isConnecting)}
            onPick={(a, model, effort) => { setPopover(null); select(a, model, effort); }}
            onSettings={() => { setPopover(null); openChatSettings(); }} />
        </Popover>
      )}
      <div className="chat-body">
        <div ref={transcriptHost} onMouseDownCapture={(e) => { pointer.current = { x: e.clientX, y: e.clientY }; }}
          onContextMenu={(e) => {
            const text = String(document.getSelection()).trim();
            if (text) { e.preventDefault(); openMenu([{ label: t("拷贝"), action: () => call("shell.copy", { text }) }], e.clientX, e.clientY); }
          }} className="chat-transcript" style={{ visibility: state.messages.length ? "visible" : "hidden" }} />
        {state.messages.length === 0 && (
          <div className="chat-empty">
            <div className="chat-empty-head">
              <span className="chat-empty-logo"><ServiceLogo id={agent.serviceId} size={22} /></span>
              <div>
                <div className="chat-empty-title">{aboutPapers ? t("与 %@ 讨论论文", agent.name) : t("与 %@ 讨论文献库", agent.name)}</div>
                <div className="chat-empty-hint">{aboutPapers ? t("回答会标注页码，点击即可跳到原文") : t("可以检索、比较和综述你的论文，也可以整理分组和标签")}</div>
              </div>
            </div>
            <div className="chat-actions-title">{t("快捷动作")}</div>
            <div className="chat-actions">
              {state.actions.map((a) => {
                const Icon = ACTION_ICONS[a.id] ?? MessageSquareText;
                return (
                  <button key={a.id} className="chat-action" onClick={() => call("chat.run", { skill: a.id })}>
                    <Icon size={15} strokeWidth={1.8} />
                    <span><span className="name">{a.name}</span>{ACTION_HINTS[a.id] && <span className="hint">{t(ACTION_HINTS[a.id])}</span>}</span>
                  </button>
                );
              })}
            </div>
          </div>
        )}
      </div>
      {!state.isRunning && state.status && <div className="chat-status"><AlertCircle size={12} />{state.status}</div>}
      <div className="chat-bottom">
        {list && list.length > 0 && (
          <div className="chat-list" role="listbox" ref={listBox}>
            {list.map((entry, i) => (
              <button key={entryKey(entry)} className={i === selected ? "on" : ""} onMouseDown={(e) => { e.preventDefault(); pick(entry); }}>
                {entry.kind === "action" && <span>{entry.name}</span>}
                {entry.kind === "command" && <><code>/{entry.name}</code><span className="dim">{entry.description}</span></>}
                {entry.kind === "paper" && <><FileText size={13} /><span>{entry.item.title}</span></>}
              </button>
            ))}
          </div>
        )}
        {state.pending && state.isRunning && pendingAgent && (
          <div className="chat-pending">
            <ServiceLogo id={pendingAgent.serviceId} size={13} />
            <span className="ellipsis">{t("这条回答结束后，由 %@ 接着回答", pendingAgent.name)}</span>
            <button className="link" onClick={() => call("chat.chooseAgent", { agent: agent.id })}>{t("撤销")}</button>
          </div>
        )}
        {!!state.queue?.length && (
          <div className="chat-queue">
            {state.queue.map((q) => (
              <div key={q.id}>
                <span className="mark" title={state.isRunning ? t("回答结束后发送") : t("已暂停，点“立即发送”继续")}>{state.isRunning ? <Clock size={12} /> : <Pause size={12} />}</span>
                <span className="text">{q.text}</span>
                <button title={t("立即发送")} onClick={() => ask("chat.sendNow", { id: q.id })}><ArrowUp size={13} strokeWidth={2.2} /></button>
                {q.editable && <button title={t("编辑")} onClick={() => { call("chat.unqueue", { id: q.id, edit: true }); box.current?.focus(); }}><Pencil size={12} /></button>}
                <button title={t("移除")} onClick={() => call("chat.unqueue", { id: q.id })}><X size={13} strokeWidth={2.2} /></button>
              </div>
            ))}
          </div>
        )}
        <div className="chat-composer" onMouseDown={(e) => { if (e.target === e.currentTarget) { e.preventDefault(); box.current?.focus(); } }}>
          {(suggestion || aboutPapers) && (
            <div className="chat-chips">
              {suggestion && (
                <button className="chat-suggestion" title={t("加入对话：%@", suggestion.items.map((i) => i.label).join("、"))}
                  onClick={() => call("chat.addContext", { items: suggestion.items })}>
                  <Plus size={10} strokeWidth={2.8} />{suggestion.icon}<span>{suggestion.label}</span>
                </button>
              )}
              {state.context.filter((c) => c.kind !== "selection").map((c) => (
                <span key={c.id} className="chat-chip" title={c.label}>
                  {c.kind === "url" ? <Link2 size={11} /> : c.kind === "group" ? <Folder size={11} /> : c.kind === "tag" ? <Tag size={11} /> : <FileText size={11} />}
                  <span className="label">{c.label}</span>
                  {!state.isStarted && <button title={t("不带这项上下文")} onClick={() => call("chat.removeContext", { id: c.id })}><X size={10} strokeWidth={2.6} /></button>}
                </span>
              ))}
            </div>
          )}
          {quotes.map((q, i) => (
            <div key={i} className="chat-quote">
              <Quote size={12} />
              <div><div className="text">{q.text}</div><div className="page">{t("第 %lld 页", q.page)}</div></div>
              <button title={t("移除")} onClick={() => edit({ quotes: quotes.filter((_, j) => j !== i) })}><X size={11} strokeWidth={2.4} /></button>
            </div>
          ))}
          <textarea ref={box} rows={3} value={draft} placeholder={state.isStarted ? t("继续提问…") : aboutPapers ? t("问问论文，/ 快捷动作，@ 添加论文") : t("问问文献库，/ 快捷动作，@ 添加论文")}
            onChange={(e) => { setCaret(e.target.selectionEnd); setDraft(e.target.value); }} onSelect={(e) => setCaret(e.currentTarget.selectionEnd)} onKeyDown={onKeyDown} />
          <div className="chat-tools">
            <button className="chat-pill icon" title={t("添加论文或资料")} onClick={(e) => addMenu(e.currentTarget)}><Plus size={15} strokeWidth={2} /></button>
            <button className="chat-pill run" title={[shownAgent.name, shownModel || t("默认模型"), shownEffort && effortName(shownEffort)].filter(Boolean).join(" · ")}
              onClick={(e) => setPopover(popover?.kind === "picker" ? null : { kind: "picker", anchor: e.currentTarget.getBoundingClientRect() })}>
              <ServiceLogo id={shownAgent.serviceId} size={15} />
              <span>{[loadingModels && !state.pending ? t("正在读取模型…") : short(modelShortName(shownModelName), 24), shownEffort && effortName(shownEffort)].filter(Boolean).join(" · ")}</span>
              <ChevronDown size={11} />
            </button>
            <span className="chat-spacer" />
            {state.contextUsage && <ContextRing {...state.contextUsage} />}
            {/* While an answer is being written, stop keeps its place and what is written next can be sent beside it. */}
            {(!state.isRunning || !empty) && <button className="chat-send" title={state.isRunning ? t("回答结束后发送 (↩)") : t("发送 (↩)")} disabled={empty} onClick={() => send()}><ArrowUp size={15} strokeWidth={2.4} /></button>}
            {state.isRunning && <button className="chat-send stop" title={t("停止 (Esc)")} onClick={() => call("chat.cancel")}><Square size={10} fill="currentColor" /></button>}
          </div>
        </div>
      </div>
    </div>
  );
}

/** How full the agent's context is: a small ring by the send button, orange when little is left. */
function ContextRing({ used, size }: { used: number; size: number }) {
  const share = Math.min(1, used / size);
  const words = t("上下文已用 %@（%@ / %@）", ...contextWords({ used, size }));
  return (
    <span className={`chat-context${share > 0.8 ? " full" : ""}`} title={words} aria-label={words} role="img">
      <svg width="14" height="14" viewBox="0 0 14 14"><circle cx="7" cy="7" r="5.5" /><circle cx="7" cy="7" r="5.5" pathLength={100} strokeDasharray={`${Math.max(2, share * 100)} 100`} /></svg>
    </span>
  );
}

function upsert(messages: Message[], message: Message): Message[] {
  const index = messages.findIndex((m) => m.id === message.id);
  if (index < 0) return [...messages, message];
  const copy = messages.slice();
  copy[index] = message;
  return copy;
}

function autosize(area: HTMLTextAreaElement) {
  area.style.height = "auto";
  area.style.height = `${Math.min(Math.max(area.scrollHeight, 66), 220)}px`;
}

type ListEntry =
  | { kind: "action"; id: string; name: string }
  | { kind: "command"; name: string; description: string }
  | { kind: "paper"; item: Item };
const entryKey = (e: ListEntry) => (e.kind === "action" ? "a:" + e.id : e.kind === "command" ? "c:" + e.name : "p:" + e.item.id);

/** What the draft asks for: "/…" lists quick actions and the agent's commands, "@…" lists papers. */
function popupList(asked: string, state: ChatState, items: Item[]): ListEntry[] {
  const query = asked.slice(1).toLowerCase();
  if (asked.startsWith("/")) {
    const actions = state.actions.filter((a) => !query || a.name.toLowerCase().includes(query) || a.id.includes(query)).map((a): ListEntry => ({ kind: "action", ...a }));
    const commands = state.commands.filter((c) => !query || c.name.toLowerCase().startsWith(query)).slice(0, 30).map((c): ListEntry => ({ kind: "command", name: c.name, description: c.description }));
    return [...actions, ...commands];
  }
  return items.filter((i) => !i.trashed && (!query || i.title.toLowerCase().includes(query))).sort((a, b) => b.dateModified - a.dateModified).slice(0, 8)
    .map((item): ListEntry => ({ kind: "paper", item }));
}

function openChatSettings() {
  call("window.settings", { page: "ai" }).catch(() => {});
}

function NoAgents({ onRetry }: { onRetry: () => void }) {
  return (
    <div className="chat-panel">
      <div className="chat-none">
        <div className="title">{t("这台电脑上没有找到智能体")}</div>
        <div className="hint">{t("安装 Claude Code、Codex、Gemini CLI 等任一命令行智能体并登录后，即可在这里与它讨论论文。")}</div>
        <div className="buttons">
          <button className="btn" onClick={onRetry}>{t("重新检测")}</button>
          <button className="btn" onClick={openChatSettings}>{t("AI 设置…")}</button>
        </div>
      </div>
    </div>
  );
}

interface Summary { id: string; title: string; agent: string; model?: string | null; modified: number; papers: string[]; agents?: string[]; answering?: boolean }

/** A panel over the chat (the picker, the history): closed by a click elsewhere or Escape. */
function Popover({ anchor, place, width, onClose, children }: { anchor: DOMRect; place: "above" | "below"; width: number; onClose: () => void; children: React.ReactNode }) {
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    // A menu the panel opened (the history's agent filter) is drawn outside it, but belongs to it.
    const down = (e: MouseEvent) => { if (!ref.current?.contains(e.target as Node) && !(e.target as Element).closest?.(".menu")) onClose(); };
    const key = (e: KeyboardEvent) => { if (e.key === "Escape") { e.stopPropagation(); onClose(); } };
    window.addEventListener("mousedown", down, true);
    window.addEventListener("keydown", key, true);
    return () => { window.removeEventListener("mousedown", down, true); window.removeEventListener("keydown", key, true); };
  }, []);
  const left = Math.max(8, Math.min(anchor.left + anchor.width / 2 - width / 2, window.innerWidth - width - 8));
  const style: React.CSSProperties = place === "above" ? { left, width, bottom: window.innerHeight - anchor.top + 6 } : { left, width, top: anchor.bottom + 6 };
  // Drawn at the window's level: a panel with backdrop-filter or a transform (the floating right panel) would otherwise
  // be what "fixed" is relative to, and the popover would land beside it, off the window.
  return createPortal(<div ref={ref} className="chat-popover" style={style}>{children}</div>, document.body);
}

/** 历史 (CHAT-06): all chats, or (in a reader) this paper's, by day, with the agent's logo; rename and delete under the pointer. */
function History({ itemId, current, agents, close }: { itemId: string | null; current: string; agents: AgentInfo[]; close: (id?: string) => void }) {
  const [scope, setScope] = useState<"paper" | "all">("all");
  const [query, setQuery] = useState("");
  const [lists, setLists] = useState<{ paper: Summary[]; all: Summary[] }>({ paper: [], all: [] });
  const [renaming, setRenaming] = useState<string | null>(null);
  const [title, setTitle] = useState("");
  /** The search field is out (the magnifier opens it, Esc or ✕ puts it away). */
  const [searching, setSearching] = useState(false);
  const reload = () => call<{ paper: Summary[]; all: Summary[] }>("chat.history", { item: itemId, query }).then(setLists);
  useEffect(() => { reload(); }, [query]);
  const scoped = scope === "paper" ? lists.paper.filter((s) => !query || lists.all.some((a) => a.id === s.id) || s.title.toLowerCase().includes(query.toLowerCase())) : lists.all;
  const shown = scoped.slice().sort((a, b) => b.modified - a.modified);
  const closeSearch = () => { setSearching(false); setQuery(""); };
  const day = (ms: number) => {
    const start = (d: Date) => new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();
    const days = Math.round((start(new Date()) - start(new Date(ms))) / 86_400_000);
    return days <= 0 ? t("今天") : days === 1 ? t("昨天") : days < 7 ? t("过去 7 天") : t("更早");
  };
  const ago = (ms: number) => {
    const minutes = Math.round((Date.now() - ms) / 60_000);
    if (minutes < 1) return t("刚刚");
    if (minutes < 60) return t("%lld 分钟前", minutes);
    if (minutes < 60 * 24) return t("%lld 小时前", Math.round(minutes / 60));
    return new Date(ms).toLocaleDateString();
  };
  const sections: { title: string; items: Summary[] }[] = [];
  for (const s of shown) { const key = day(s.modified); const hit = sections.find((x) => x.title === key); if (hit) hit.items.push(s); else sections.push({ title: key, items: [s] }); }
  const remove = async (s: Summary) => {
    if (!(await confirm(t("删除这个对话？"), t("对话记录和它的工作文件夹会被删除，无法恢复。"), t("删除"), true))) return;
    await call("chat.delete", { id: s.id });
    reload();
  };
  const commit = async (s: Summary, save: boolean) => {
    if (save && title.trim()) await call("chat.rename", { id: s.id, title: title.trim() });
    setRenaming(null);
    reload();
  };
  return (
    <div className="chat-history-panel">
      <div className="head">
        {searching ? (
          <label className="search">
            <Search size={13} />
            <input ref={(el) => { if (el && !el.dataset.focused) { el.dataset.focused = "1"; el.focus({ preventScroll: true }); } }} placeholder={t("搜索标题和内容")} value={query}
              onChange={(e) => setQuery(e.target.value)} onKeyDown={(e) => { keepTyping(e); if (e.key === "Escape") closeSearch(); }} />
            <button title={t("关闭搜索")} onClick={(e) => { e.preventDefault(); closeSearch(); }}><X size={12} strokeWidth={2.4} /></button>
          </label>
        ) : (
          <>
            {itemId ? (
              <div className="scope-tabs">
                <button className={scope === "all" ? "on" : ""} onClick={() => setScope("all")}>{t("全部对话")}</button>
                <button className={scope === "paper" ? "on" : ""} onClick={() => setScope("paper")}>{t("这篇论文")}</button>
              </div>
            ) : <span className="scope-title">{t("全部对话")}</span>}
            <span style={{ flex: 1 }} />
            <button className="head-icon" title={t("搜索")} onClick={() => setSearching(true)}><Search size={14} /></button>
          </>
        )}
      </div>
      <div className="list">
        {shown.length === 0 && (
          <div className="empty"><MessagesSquare size={26} /><span>{query ? t("没有找到匹配的对话") : scope === "paper" ? t("这篇论文还没有对话") : t("还没有对话")}</span></div>
        )}
        {sections.map((section) => (
          <div key={section.title}>
            <div className="section">{section.title}</div>
            {section.items.map((s) => {
              return (
                <div key={s.id} className={`row${s.id === current ? " current" : ""}`} onClick={() => renaming !== s.id && close(s.id)}>
                  <span className="text">
                    {renaming === s.id
                      ? <input className="field" ref={(el) => { if (el && !el.dataset.focused) { el.dataset.focused = "1"; el.focus({ preventScroll: true }); } }} value={title} onChange={(e) => setTitle(e.target.value)} onClick={(e) => e.stopPropagation()}
                          onKeyDown={(e) => { e.stopPropagation(); if (e.key === "Enter") commit(s, true); if (e.key === "Escape") commit(s, false); }} onBlur={() => commit(s, true)} />
                      : <span className="title">{s.title || t("未命名对话")}</span>}
                    <span className="meta">{[ago(s.modified), s.model ? modelShortName(s.model) : null, (scope === "all" || !itemId) && s.papers.length ? (s.papers.length > 1 ? t("%@ 等 %lld 篇", s.papers[0], s.papers.length) : s.papers[0]) : null].filter(Boolean).join(" · ")}</span>
                  </span>
                  {s.id === current ? <span className="badge">{t("当前")}</span>
                    : s.answering ? <span className="answering" title={t("这个对话还在回答，打开即可接着看")}><span className="spinner" /> {t("回答中")}</span> : null}
                  <span className="tools">
                    <button title={t("重命名")} onClick={(e) => { e.stopPropagation(); setTitle(s.title); setRenaming(s.id); }}><Pencil size={13} /></button>
                    <button title={t("删除")} onClick={(e) => { e.stopPropagation(); remove(s); }}><Trash2 size={13} /></button>
                  </span>
                </div>
              );
            })}
          </div>
        ))}
      </div>
    </div>
  );
}

/** Who answers and how, chosen left to right as on macOS: an agent, one of its models, a thinking level. */
function RunPicker({ agents, current, answering, started, running, modelsOf, levelsOf, loading, onPick, onSettings }: {
  agents: AgentInfo[]; current: { agent: string; model: string | null; effort: string | null }; answering: string; started: boolean; running: boolean;
  modelsOf: (a: AgentInfo) => Choice[]; levelsOf: (a: AgentInfo, model: string | null) => Choice[]; loading: (a: AgentInfo) => boolean;
  onPick: (a: AgentInfo, model: string | null, effort: string | null) => void; onSettings: () => void;
}) {
  const [agentId, setAgentId] = useState(current.agent);
  const agent = agents.find((a) => a.id === agentId) ?? agents[0];
  const [model, setModel] = useState<string | null>(current.model);
  const all = agent ? modelsOf(agent) : [];
  const groups = groupModels(all);
  const levels = agent ? levelsOf(agent, model) : [];
  const isCurrent = (a: AgentInfo) => a.id === current.agent;
  const currentLevel = agent && isCurrent(agent) && model === current.model ? current.effort : null;
  const pickModel = (value: string | null) => {
    setModel(value);
    if (agent && !levelsOf(agent, value).length) onPick(agent, value, null);
  };
  return (
    <div className="run-picker">
      <div className="columns">
        <div className="column agents">
          <div className="column-title">{t("智能体")}</div>
          <div className="rows">
            {agents.map((a) => {
              return (
                <button key={a.id} className={`row${a.id === agentId ? " on" : ""}`}
                  onClick={() => { setAgentId(a.id); setModel(isCurrent(a) ? current.model : null); }}>
                  <ServiceLogo id={a.serviceId} size={18} /><span className="name">{a.name}</span>
                  {isCurrent(a) && <Check size={13} className="check" />}<ChevronRight size={12} className="more" />
                </button>
              );
            })}
          </div>
        </div>
        <div className="column models">
          <div className="column-title">{t("模型")}</div>
          <div className="rows">
            {all.length === 0 && (
              <>
                {agent && loading(agent) && <div className="note"><span className="spinner small" />{t("正在读取模型…")}</div>}
                <button className={`row${model === null ? " on" : ""}`} onClick={() => pickModel(null)}>
                  <Box size={15} /><span className="name">{t("默认模型")}</span>
                  {agent && isCurrent(agent) && !current.model && <Check size={13} className="check" />}
                  {agent && levelsOf(agent, null).length > 0 && <ChevronRight size={12} className="more" />}
                </button>
              </>
            )}
            {groups.map((g) => (
              <div key={g.name || "other"}>
                {groups.length > 1 && <div className="group">{g.name ? t(g.name) : t("其他")}</div>}
                {g.choices.map((c) => (
                  <button key={c.value} className={`row${c.value === model ? " on" : ""}`} title={c.value} onClick={() => pickModel(c.value)}>
                    <ProviderIcon model={c.value} size={15} /><span className="name">{modelShortName(c.name)}</span>
                    {agent && isCurrent(agent) && c.value === current.model && <Check size={13} className="check" />}
                    {agent && levelsOf(agent, c.value).length > 0 && <ChevronRight size={12} className="more" />}
                  </button>
                ))}
              </div>
            ))}
          </div>
        </div>
        <div className="column levels">
          <div className="column-title">{t("思考强度")}</div>
          <div className="rows">
            {levels.length === 0 && <div className="note">{effortInModelName(model) ? t("模型名已含思考强度") : t("这个模型没有可选的思考强度")}</div>}
            {levels.map((l) => (
              <button key={l.value} className={`row${l.value === currentLevel ? " on" : ""}`} onClick={() => agent && onPick(agent, model, l.value)}>
                <Gauge size={14} /><span className="name">{effortName(l.name)}</span>{l.value === currentLevel && <Check size={13} className="check" />}
              </button>
            ))}
          </div>
        </div>
      </div>
      <div className="foot">
        {running && agent && agent.id !== answering ? <span className="dim ellipsis"><Clock size={11} /> {t("当前回答结束后由 %@ 接着回答", agent.name)}</span>
          : started && agent && agent.id !== answering ? <span className="dim ellipsis"><ArrowLeftRight size={11} /> {t("之前的对话会一并交给 %@", agent.name)}</span> : null}
        <span style={{ flex: 1 }} />
        <button className="gear" title={t("对话设置")} onClick={onSettings}><Settings size={14} /></button>
      </div>
    </div>
  );
}

/** Picks papers from the library to add to a chat (CHAT-05). */
type Source = { kind: "all" } | { kind: "unfiled" } | { kind: "group"; id: string } | { kind: "tag"; id: string };
const sameSource = (a: Source, b: Source) => a.kind === b.kind && (a as { id?: string }).id === (b as { id?: string }).id;

/** 添加论文: the library as its sidebar shows it (all, unfiled, groups and subgroups, tags) beside its papers. */
function PaperPicker({ exclude, close }: { exclude: Set<string>; close: (items?: Item[]) => void }) {
  const state = useStore((x) => x);
  const [query, setQuery] = useState("");
  const [chosen, setChosen] = useState<Set<string>>(new Set());
  const [source, setSource] = useState<Source>({ kind: "all" });
  // Papers with their metadata, and PDFs without (standalone): both can be read.
  const papers = useMemo(() => [...state.items.values()].filter((i) => !i.trashed), [state.items]);
  const inSource = (src: Source): Item[] => {
    if (src.kind === "all") return papers;
    if (src.kind === "unfiled") return papers.filter((i) => !(state.itemGroups[i.id]?.length));
    if (src.kind === "tag") return papers.filter((i) => (state.itemTags[i.id] ?? []).includes(src.id));
    const ids = new Set<string>();
    const stack = [src.id];
    while (stack.length) { const g = stack.pop()!; ids.add(g); stack.push(...(state.childGroups[g] ?? [])); }
    return papers.filter((i) => (state.itemGroups[i.id] ?? []).some((g) => ids.has(g)));
  };
  const words = query.toLowerCase().split(/\s+/).filter(Boolean);
  const results = inSource(source)
    .filter((i) => words.every((w) => `${i.title} ${i.authorsList ?? ""} ${i.year ?? ""}`.toLowerCase().includes(w)))
    .sort((a, b) => b.dateModified - a.dateModified);
  const toggle = (id: string) => setChosen((s) => { const n = new Set(s); n.has(id) ? n.delete(id) : n.add(id); return n; });
  const row = (src: Source, label: string, icon: React.ReactNode, depth = 0) => (
    <button key={label + ((src as { id?: string }).id ?? src.kind)} className={sameSource(src, source) ? "on" : ""} style={{ paddingLeft: 8 + depth * 14 }} onClick={() => setSource(src)}>
      {icon}<span className="name">{label}</span><span className="count">{inSource(src).length}</span>
    </button>
  );
  return (
    <Sheet title={t("添加论文到对话")} width={780} className="paper-picker" onEscape={() => close()} actions={<>
      <span className="dim">{chosen.size ? t("已选 %lld 篇", chosen.size) : t("勾选要交给智能体阅读的论文")}</span>
      <button className="btn" onClick={() => close()}>{t("取消")}</button>
      <button className="btn primary" disabled={!chosen.size} onClick={() => close(papers.filter((i) => chosen.has(i.id)))}>{t("添加到对话")}</button>
    </>}>
      <div className="paper-picker-body">
        <nav className="paper-picker-sources">
          <div className="section">{t("文献库")}</div>
          {row({ kind: "all" }, t("所有文献"), <Library size={14} />)}
          {row({ kind: "unfiled" }, t("未分组"), <Inbox size={14} />)}
          {state.topGroups.length > 0 && <div className="section">{t("分组")}</div>}
          {groupsForMenus(state).map(({ group, depth }) => row({ kind: "group", id: group.id }, group.name, <Folder size={14} style={group.color ? { color: group.color } : undefined} />, depth))}
          {state.tags.length > 0 && <div className="section">{t("标签")}</div>}
          {state.tags.map((tag) => row({ kind: "tag", id: tag.id }, tag.name, <span className="tag-dot" style={{ background: tag.color }} />))}
        </nav>
        <div className="paper-picker-main">
          <input className="field" autoFocus placeholder={t("搜索标题、作者、年份")} value={query} onChange={(e) => setQuery(e.target.value)} onKeyDown={(e) => e.stopPropagation()} />
          <div className="paper-picker-list">
            {results.length === 0 && <div className="empty">{query ? t("没有找到匹配的论文") : t("这里没有论文")}</div>}
            {results.map((i) => {
              const attached = exclude.has(i.id);
              const on = attached || chosen.has(i.id);
              return (
                <button key={i.id} className={`paper${on ? " on" : ""}${attached ? " attached" : ""}`} disabled={attached} onClick={() => toggle(i.id)}>
                  {on ? <CheckCircle2 size={16} /> : <Circle size={16} />}
                  <span>
                    <span className="title">{i.title}</span>
                    <span className="meta">{[i.authorsList, i.year].filter(Boolean).join(" · ")}</span>
                    {attached && <span className="meta">{t("已在对话中")}</span>}
                  </span>
                </button>
              );
            })}
          </div>
        </div>
      </div>
    </Sheet>
  );
}
