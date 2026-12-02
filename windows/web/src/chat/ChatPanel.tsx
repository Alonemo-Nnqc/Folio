// The reader's 对话 tab on Windows (CHAT-01…CHAT-11), the same as on macOS: the transcript (shared/agent-chat, the same
// renderer as the Mac's), then the message box with what goes with the next message and the agent, model and level
// under it. The window's own buttons take the title bar row's end, so history, new chat and more are in a strip with the
// chat's title over the transcript (on macOS they are in the toolbar).
import { useEffect, useMemo, useRef, useState } from "react";
import { AlertCircle, ArrowUp, BookOpenText, ChartColumn, ChevronDown, Clock, Cpu, Ellipsis, FileText, Link2, ListChecks, NotebookPen, Plus, Quote,
  Sigma, Sparkles, Square, SquarePen, X, BookA, CheckCircle2, Circle, Folder, Inbox, Library } from "lucide-react";
import { groupModels, modelProvider, modelShortName, mountTranscript, type Message, type Outgoing, type Transcript } from "@folio/agent-chat";
import { call, on } from "../rpc";
import { t } from "../i18n";
import { getState, groupsForMenus, setSetting, useStore, type Item } from "../store";
import { openMenuAt, type MenuEntry } from "../ui/menu";
import { askText, openSheet, Sheet } from "../ui/sheet";
import { ServiceLogo } from "../ui/serviceLogo";
import "./chat.css";

export interface AgentInfo { id: string; serviceId: string; name: string; effortLevels: string[] }
interface Choice { value: string; name: string; description?: string | null }
interface Option { id: string; name: string; category: "model" | "effort" | "mode" | "other"; current?: string | null; choices: Choice[] }
interface ContextItem { id: string; kind: string; ref: string; label: string; page?: number | null }
export interface Selection { text: string; page: number; label: string }
interface ChatState {
  conversation: { id: string; title: string; agent: string; model?: string | null; effort?: string | null; sessionId?: string | null };
  context: ContextItem[];
  messages: Message[];
  options: Option[];
  commands: { name: string; description: string; hint?: string | null }[];
  papers: { label: string; itemId: string; title: string }[];
  isRunning: boolean;
  isConnecting: boolean;
  status: string;
  isStarted: boolean;
  canContinue: boolean;
  actions: { id: string; name: string }[];
}

export interface ChatHandle {
  /** "问智能体": the selection waits in the message box. */
  ask(selection: Selection): void;
  /** "解释": sent at once. */
  explain(selection: Selection): void;
  focus(): void;
}

const LABELS = () => ({
  thinking: t("正在思考…"), thoughtFor: t("思考了 %@ 秒"), allowOnce: t("允许一次"), allowForChat: t("本对话内允许"), reject: t("拒绝"),
  allowed: t("已允许"), rejected: t("已拒绝"), cancelled: t("已取消"), wantsTo: t("智能体想要"), copy: t("拷贝"), copied: t("已拷贝"),
  insertNote: t("插入笔记"), inserted: t("已插入笔记"), askAbout: t("追问"), newMessages: t("新消息"), added: t("已添加"), plan: t("计划"),
  page: t("第 %@ 页"), input: t("输入"), output: t("输出"), steps: t("%@ 个步骤"),
  errorActions: { login: t("在终端中登录"), settings: t("打开设置"), retry: t("重试") },
});

/** Thinking levels in the agent's own words (low, medium, high, xhigh …). */
const effortName = (level: string) => level;
/** A model whose name carries its level (Antigravity's "…-high"): no separate level to choose. */
const effortInModelName = (model?: string | null) => !!model && /(?:[-:](low|medium|high|xhigh|thinking)|:(off|minimal|max))$/i.test(model.trim());

let nextKey = 1;

/** What each quick action does, under its name in an empty chat (as on macOS). */
const ACTION_HINTS: Record<string, string> = {
  "explain-paper": "讲清问题、方法、证据和局限", "figure-table": "看懂图表的数据和它支撑的结论", "math-derivation": "补全推导步骤，解释每个符号",
  "critical-review": "优点、不足和该问作者的问题", "compare-papers": "并排比较几篇论文", "glossary": "列出术语和缩写及其含义", "reading-notes": "整理成可插入笔记的阅读笔记",
};
const ACTION_ICONS: Record<string, typeof Sparkles> = {
  "explain-paper": BookOpenText, "figure-table": ChartColumn, "math-derivation": Sigma, "critical-review": ListChecks, "compare-papers": FileText,
  "glossary": BookA, "reading-notes": NotebookPen,
};

/** The models each agent lists itself (read once per agent), for before its session reports them. */
const listedModels = new Map<string, Promise<string[]>>();

/** At most `limit` characters, the middle left out. */
const short = (text: string, limit: number) => text.length <= limit ? text : text.slice(0, (limit - 1) >> 1) + "…" + text.slice(text.length - (limit - 1 - ((limit - 1) >> 1)));

function ProviderIcon({ model, size = 14 }: { model: string; size?: number }) {
  const icon = modelProvider(model)?.icon;
  return icon ? <ServiceLogo id={icon} size={size} /> : <Cpu size={size - 1} strokeWidth={1.8} />;
}

export function ChatPanel({ itemId, reader, handleRef, onCite, visible }: {
  itemId: string;
  reader: string;
  visible: boolean;
  handleRef: React.MutableRefObject<ChatHandle | null>;
  onCite: (target: { itemId: string | null; page: number; quote: string | null }) => void;
}) {
  const key = useMemo(() => `chat-${nextKey++}-${Math.random().toString(36).slice(2, 8)}`, []);
  const [state, setChatState] = useState<ChatState | null>(null);
  const [agents, setAgents] = useState<AgentInfo[] | null>(null);
  const [draft, setDraft] = useState("");
  const [quotes, setQuotes] = useState<Selection[]>([]);
  const [listIndex, setListIndex] = useState(0);
  const transcriptHost = useRef<HTMLDivElement>(null);
  const transcript = useRef<Transcript | null>(null);
  const box = useRef<HTMLTextAreaElement>(null);
  const stateRef = useRef(state); stateRef.current = state;
  const itemMap = useStore((s) => s.items);
  const items = useMemo(() => [...itemMap.values()], [itemMap]);
  const theme = useStore((s) => s.settings.appearance);

  // The session behind this panel: the latest chat about the paper, else a new one.
  useEffect(() => {
    let alive = true;
    call<{ state: ChatState; agents: AgentInfo[] }>("chat.open", { key, item: itemId, reader }).then((r) => {
      if (!alive) return;
      setChatState(r.state);
      setAgents(r.agents);
    }).catch((e) => call("toast.show", { message: String(e?.message ?? e), icon: "warning" }));
    return () => { alive = false; };
  }, [itemId]);
  useEffect(() => () => { call("chat.close", { key }).catch(() => {}); }, []);
  useEffect(() => on("chat.state", (d) => { if (d.key === key) setChatState(d.state); }), []);
  useEffect(() => on("chat.message", (d) => {
    if (d.key !== key) return;
    shownMessages.current.add(d.message.id);
    transcript.current?.update(d.message);
    setChatState((s) => s && { ...s, messages: upsert(s.messages, d.message) });
  }), []);

  // While the tab shows, the agent starts ahead of the first message, so the pickers list its own models.
  const agentId = state?.conversation.agent;
  const [models, setModels] = useState<{ agent: string; list: string[] | null }>({ agent: "", list: null });
  useEffect(() => {
    if (!visible || !agentId) return;
    call("chat.connect", { key }).catch(() => {});
    if (!listedModels.has(agentId)) listedModels.set(agentId, call<string[]>("chat.models", { agent: agentId }).catch(() => []));
    setModels({ agent: agentId, list: null });
    let alive = true;
    listedModels.get(agentId)!.then((list) => { if (alive) setModels({ agent: agentId, list }); });
    return () => { alive = false; };
  }, [visible, agentId, state?.conversation.id]);
  // Every agent's models, for the picker's submenus (agent ▸ model ▸ level).
  const [allModels, setAllModels] = useState<Record<string, string[]>>({});
  useEffect(() => {
    if (!visible || !agents) return;
    let alive = true;
    for (const a of agents) {
      if (!listedModels.has(a.id)) listedModels.set(a.id, call<string[]>("chat.models", { agent: a.id }).catch(() => []));
      listedModels.get(a.id)!.then((list) => { if (alive) setAllModels((m) => ({ ...m, [a.id]: list })); });
    }
    return () => { alive = false; };
  }, [visible, agents]);

  // The transcript, drawn by the renderer shared with macOS. Its host exists once the session has loaded.
  const loaded = state != null;
  const shownConversation = useRef<string | null>(null);
  const shownMessages = useRef(new Set<string>());
  useEffect(() => {
    if (!loaded || !transcriptHost.current) return;
    transcript.current = mountTranscript(transcriptHost.current, (m) => handleOutgoing(m), { labels: LABELS() });
    transcriptHost.current.setAttribute("data-theme", document.documentElement.dataset.theme === "dark" ? "dark" : "light");
    return () => { transcript.current?.destroy(); transcript.current = null; shownConversation.current = null; };
  }, [loaded]);
  // A state redraws the transcript when the conversation changes or brings messages it has not shown (the user's own,
  // in the state's order); streamed ones arrive as "chat.message".
  useEffect(() => {
    if (!state || !transcript.current) return;
    transcript.current.setPapers(state.papers);
    if (shownConversation.current !== state.conversation.id) {
      shownConversation.current = state.conversation.id;
      shownMessages.current = new Set(state.messages.map((m) => m.id));
      transcript.current.setMessages(state.messages);
    } else if (state.messages.some((m) => !shownMessages.current.has(m.id))) {
      shownMessages.current = new Set(state.messages.map((m) => m.id));
      transcript.current.setMessages(state.messages);
    }
  }, [loaded, state?.conversation.id, state?.papers, state?.messages]);
  useEffect(() => {
    const dark = document.documentElement.dataset.theme === "dark";
    transcriptHost.current?.setAttribute("data-theme", dark ? "dark" : "light");
  }, [theme]);

  const handleOutgoing = (m: Outgoing) => {
    switch (m.type) {
      case "cite": onCite({ itemId: m.itemId ?? stateRef.current?.papers.find((p) => p.label === m.label)?.itemId ?? null, page: m.page, quote: m.quote }); break;
      case "permission": call("chat.answer", { key, id: m.id, answer: m.answer }); break;
      case "copy": call("shell.copy", { text: m.text }); transcript.current?.flash(m.messageId, t("已拷贝")); break;
      case "insertNote": call<{ added: boolean } | null>("chat.insertNote", { key, text: m.text })
        .then((r) => transcript.current?.flash(m.messageId, r?.added === false ? t("笔记中已有这段回答") : t("已插入笔记"))); break;
      case "askAbout": setDraft(t("关于「%@」：", m.text)); box.current?.focus(); break;
      case "openLink": call("shell.open", { target: m.url }); break;
      case "errorAction":
        if (m.action === "login") call("chat.terminal", { key, action: "login" });
        else if (m.action === "settings") openChatSettings();
        else if (m.action === "retry") retry();
        break;
    }
  };

  handleRef.current = {
    ask: (selection) => { setQuotes((q) => [...q, selection]); setTimeout(() => box.current?.focus(), 0); },
    explain: (selection) => send(t("请解释这段内容：它在说什么，为什么重要，与上下文有什么关系。"), [selection]),
    focus: () => box.current?.focus(),
  };

  const send = (text = draft, withQuotes = quotes) => {
    if (!state || state.isRunning) return;
    const clean = text.trim();
    if (!clean && withQuotes.length === 0) return;
    call("chat.send", { key, text: clean || t("请解释这段内容。"), quotes: withQuotes });
    setDraft("");
    setQuotes([]);
  };
  const retry = () => {
    const last = [...(stateRef.current?.messages ?? [])].reverse().find((m) => m.role === "user");
    const text = last?.blocks.filter((b) => b.type === "text").map((b) => (b as { text: string }).text).join("\n");
    if (text) call("chat.send", { key, text, quotes: [] });
  };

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
      return { id: "folio.model", name: "Model", category, current: state.conversation.model, choices: listed.map((v) => ({ value: v, name: v })) };
    return null;
  };
  const list = popupList(draft, state, items);
  const selected = list ? Math.min(listIndex, list.length - 1) : 0;

  const pick = (entry: ListEntry) => {
    setListIndex(0);
    if (entry.kind === "action") { setDraft(""); call("chat.run", { key, skill: entry.id }); }
    else if (entry.kind === "command") setDraft("/" + entry.name + " ");
    else {
      setDraft((d) => d.replace(/@([^\s@]*)$/, ""));
      call("chat.addContext", { key, items: [{ kind: "item", ref: entry.item.id, label: entry.item.title }] });
    }
    box.current?.focus();
  };

  const onKeyDown = (e: React.KeyboardEvent<HTMLTextAreaElement>) => {
    e.stopPropagation();
    if (e.nativeEvent.isComposing) return;
    if (list?.length && (e.key === "ArrowDown" || e.key === "ArrowUp")) {
      e.preventDefault();
      setListIndex((i) => e.key === "ArrowDown" ? Math.min(list.length - 1, i + 1) : Math.max(0, Math.min(i, list.length - 1) - 1));
      return;
    }
    if (e.key === "Escape") {
      if (list) { e.preventDefault(); setDraft(""); }
      else if (state.isRunning) { e.preventDefault(); call("chat.cancel", { key }); }
      return;
    }
    if (e.key === "Enter" && !e.shiftKey && !e.altKey) {
      e.preventDefault();
      if (list?.length) pick(list[selected]);
      else send();
    }
  };

  const choose = (category: "model" | "effort", value: string) => call("chat.choose", { key, category, value });
  // Who answers and how, chosen left to right as on macOS: an agent, then one of its models, then a thinking level.
  const select = (a: AgentInfo, model: string | null, effort: string | null) => {
    if (a.id !== agent.id) {
      if (state.isStarted) return;
      setSetting("chatAgent", a.id);
      call("chat.chooseAgent", { key, agent: a.id, model, effort });
      return;
    }
    if (model && model !== state.conversation.model) choose("model", model);
    if (effort) choose("effort", effort);
  };
  const runMenu = (el: Element) => {
    const reportedModel = option("model"), reportedEffort = option("effort");
    const modelsOf = (a: AgentInfo): Choice[] => a.id === agent.id && reportedModel ? reportedModel.choices : (allModels[a.id] ?? []).map((v) => ({ value: v, name: v }));
    const levelsOf = (a: AgentInfo, model: string | null): Choice[] => {
      if (effortInModelName(model)) return [];
      if (a.id === agent.id && reportedEffort && (!model || model === (reportedModel?.current ?? state.conversation.model))) return reportedEffort.choices;
      return a.effortLevels.map((v) => ({ value: v, name: v }));
    };
    const currentModel = reportedModel?.current ?? state.conversation.model ?? null;
    const modelEntry = (a: AgentInfo, c: Choice | null): MenuEntry => {
      const value = c?.value ?? null;
      const current = a.id === agent.id && value === currentModel;
      const levels = levelsOf(a, value);
      const base = { label: c ? modelShortName(c.name) : t("默认模型"), icon: c ? <ProviderIcon model={c.value} /> : <Cpu size={13} />, checked: current };
      if (!levels.length) return { ...base, action: () => select(a, value, null) };
      const currentLevel = current ? (reportedEffort?.current ?? state.conversation.effort) : null;
      return { ...base, submenu: [{ kind: "title", label: t("思考强度") } as MenuEntry,
        ...levels.map((l): MenuEntry => ({ label: effortName(l.name), checked: l.value === currentLevel, action: () => select(a, value, l.value) }))] };
    };
    const modelEntries = (a: AgentInfo): MenuEntry[] => {
      const list = modelsOf(a);
      if (!list.length) return [...(allModels[a.id] === undefined ? [{ kind: "title", label: t("正在读取模型…") } as MenuEntry] : []), modelEntry(a, null)];
      const groups = groupModels(list);
      return groups.flatMap((g, i) => [
        ...(i > 0 ? [{ kind: "separator" } as MenuEntry] : []),
        ...(groups.length > 1 ? [{ kind: "title", label: g.name ? t(g.name) : t("其他") } as MenuEntry] : []),
        ...g.choices.map((c) => modelEntry(a, c)),
      ]);
    };
    openMenuAt(el, [
      ...(state.isStarted ? [{ kind: "title", label: t("对话开始后不能更换智能体") } as MenuEntry] : []),
      ...agents.map((a): MenuEntry => ({ label: a.name, icon: <ServiceLogo id={a.serviceId} size={16} />, checked: a.id === agent.id,
        disabled: state.isStarted && a.id !== agent.id, submenu: modelEntries(a) })),
      { kind: "separator" },
      { label: t("重新检测智能体"), action: () => call<{ agents: AgentInfo[] }>("chat.agents", { refresh: true }).then((r) => setAgents(r.agents)) },
    ]);
  };
  const moreMenu = (el: Element) => openMenuAt(el, [
    { label: t("在终端中继续"), disabled: !state.canContinue, action: () => call("chat.terminal", { key, action: "continue" }) },
    { label: t("在资源管理器中显示工作文件夹"), disabled: !state.isStarted, action: () => call("chat.reveal", { key }) },
    { kind: "separator" },
    { label: t("对话设置…"), action: openChatSettings },
  ]);
  const addMenu = (el: Element) => openMenuAt(el, [
    { label: t("文献库中的论文…"), action: async () => {
      const chosen = await openSheet<Item[]>((close) => <PaperPicker exclude={new Set(state.context.filter((c) => c.kind === "item").map((c) => c.ref))} close={close} />);
      if (chosen?.length) call("chat.addContext", { key, items: chosen.map((i) => ({ kind: "item", ref: i.id, label: i.title })) });
    } },
    ...(state.context.some((c) => c.kind === "item" && c.ref === itemId) ? [] : [{ label: t("当前论文"), action: () => {
      const item = getState().items.get(itemId);
      if (item) call("chat.addContext", { key, items: [{ kind: "item", ref: item.id, label: item.title }] });
    } } as MenuEntry]),
    { kind: "separator" },
    { label: t("本地文件…"), action: async () => {
      const paths = await call<string[]>("pick.file", { multiple: true });
      if (paths?.length) call("chat.addContext", { key, items: paths.map((p) => ({ kind: "file", ref: p, label: p.split(/[\\/]/).pop() ?? p })) });
    } },
    { label: t("网页链接…"), action: async () => {
      const text = (await askText(t("添加网页链接"), "https://"))?.trim();
      if (text && /^https?:\/\//i.test(text)) call("chat.addContext", { key, items: [{ kind: "url", ref: text, label: new URL(text).host }] });
    } },
  ]);
  const model = option("model"), effort = option("effort");
  const modelCurrent = model?.current ?? state.conversation.model ?? "";
  const modelName = model?.choices.find((c) => c.value === modelCurrent)?.name ?? (modelCurrent || t("默认模型"));
  const effortCurrent = effort?.current ?? "";
  const loadingModels = !model && (state.isConnecting || (models.agent === agent.id && models.list === null) || models.agent !== agent.id);
  const empty = !draft.trim() && quotes.length === 0;

  const header = (
    <div className="chat-strip">
      <span className="chat-strip-title" title={state.conversation.title}>{state.isStarted ? state.conversation.title : t("新对话")}</span>
      <button title={t("历史对话")} onClick={async () => {
        const id = await openSheet<string>((close) => <History chatKey={key} itemId={itemId} current={state.conversation.id} close={close} />);
        if (id) setChatState(await call("chat.load", { key, id }));
      }}><Clock size={15} strokeWidth={1.8} /></button>
      <button title={t("新对话")} disabled={!state.isStarted} onClick={async () => setChatState(await call("chat.new", { key, item: itemId, reader }))}><SquarePen size={15} strokeWidth={1.8} /></button>
      <button title={t("更多")} onClick={(e) => moreMenu(e.currentTarget)}><Ellipsis size={15} strokeWidth={1.8} /></button>
    </div>
  );

  return (
    <div className="chat-panel">
      {header}
      <div className="chat-body">
        <div ref={transcriptHost} className="chat-transcript" style={{ visibility: state.messages.length ? "visible" : "hidden" }} />
        {state.messages.length === 0 && (
          <div className="chat-empty">
            <div className="chat-empty-head">
              <span className="chat-empty-logo"><ServiceLogo id={agent.serviceId} size={22} /></span>
              <div>
                <div className="chat-empty-title">{t("与 %@ 讨论这篇论文", agent.name)}</div>
                <div className="chat-empty-hint">{t("回答会标注页码，点击即可跳到原文")}</div>
              </div>
            </div>
            <div className="chat-actions-title">{t("快捷动作")}</div>
            <div className="chat-actions">
              {state.actions.map((a) => {
                const Icon = ACTION_ICONS[a.id] ?? Sparkles;
                return (
                  <button key={a.id} className="chat-action" onClick={() => call("chat.run", { key, skill: a.id })}>
                    <Icon size={15} strokeWidth={1.8} />
                    <span><span className="name">{a.name}</span>{ACTION_HINTS[a.id] && <span className="hint">{t(ACTION_HINTS[a.id])}</span>}</span>
                  </button>
                );
              })}
            </div>
          </div>
        )}
      </div>
      {state.isRunning && (state.isConnecting || state.status) && (
        <div className="chat-status"><span className="spinner small" />{state.isConnecting ? t("正在启动 %@…", agent.name) : state.status}</div>
      )}
      {!state.isRunning && state.status && <div className="chat-status"><AlertCircle size={12} />{state.status}</div>}
      <div className="chat-bottom">
        {list && list.length > 0 && (
          <div className="chat-list" role="listbox">
            {list.map((entry, i) => (
              <button key={entryKey(entry)} className={i === selected ? "on" : ""} onMouseDown={(e) => { e.preventDefault(); pick(entry); }}>
                {entry.kind === "action" && <span>{entry.name}</span>}
                {entry.kind === "command" && <><code>/{entry.name}</code><span className="dim">{entry.description}</span></>}
                {entry.kind === "paper" && <><FileText size={13} /><span>{entry.item.title}</span></>}
              </button>
            ))}
          </div>
        )}
        <div className="chat-composer" onMouseDown={(e) => { if (e.target === e.currentTarget) { e.preventDefault(); box.current?.focus(); } }}>
          {state.context.some((c) => c.kind !== "selection") && (
            <div className="chat-chips">
              {state.context.filter((c) => c.kind !== "selection").map((c) => (
                <span key={c.id} className="chat-chip" title={c.label}>
                  {c.kind === "url" ? <Link2 size={11} /> : <FileText size={11} />}
                  <span className="label">{c.label}</span>
                  {!state.isStarted && <button title={t("不带这项上下文")} onClick={() => call("chat.removeContext", { key, id: c.id })}><X size={10} strokeWidth={2.6} /></button>}
                </span>
              ))}
            </div>
          )}
          {quotes.map((q, i) => (
            <div key={i} className="chat-quote">
              <Quote size={12} />
              <div><div className="text">{q.text}</div><div className="page">{t("第 %lld 页", q.page)}</div></div>
              <button title={t("移除")} onClick={() => setQuotes((all) => all.filter((_, j) => j !== i))}><X size={11} strokeWidth={2.4} /></button>
            </div>
          ))}
          <textarea ref={box} rows={3} value={draft} placeholder={state.isStarted ? t("继续提问…") : t("问问这篇论文，/ 快捷动作，@ 添加论文")}
            onChange={(e) => { setDraft(e.target.value); setListIndex(0); autosize(e.target); }} onKeyDown={onKeyDown} />
          <div className="chat-tools">
            <button className="chat-pill icon" title={t("添加论文或资料")} onClick={(e) => addMenu(e.currentTarget)}><Plus size={15} strokeWidth={2} /></button>
            <button className="chat-pill run" title={[agent.name, modelCurrent || t("默认模型"), effortCurrent && effortName(effortCurrent)].filter(Boolean).join(" · ")}
              onClick={(e) => runMenu(e.currentTarget)}>
              <ServiceLogo id={agent.serviceId} size={15} />
              <span>{[loadingModels ? t("正在读取模型…") : short(modelShortName(modelName), 24), effortCurrent && effortName(effortCurrent)].filter(Boolean).join(" · ")}</span>
              <ChevronDown size={11} />
            </button>
            <span className="chat-spacer" />
            {state.isRunning
              ? <button className="chat-send stop" title={t("停止 (Esc)")} onClick={() => call("chat.cancel", { key })}><Square size={10} fill="currentColor" /></button>
              : <button className="chat-send" title={t("发送 (↩)")} disabled={empty} onClick={() => send()}><ArrowUp size={15} strokeWidth={2.4} /></button>}
          </div>
        </div>
      </div>
    </div>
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

/** What the draft asks for: "/…" lists quick actions and the agent's commands, a trailing "@…" lists papers. */
function popupList(draft: string, state: ChatState, items: Item[]): ListEntry[] | null {
  if (draft.startsWith("/") && !/\s/.test(draft)) {
    const query = draft.slice(1).toLowerCase();
    const actions = state.actions.filter((a) => !query || a.name.toLowerCase().includes(query) || a.id.includes(query)).map((a): ListEntry => ({ kind: "action", ...a }));
    const commands = state.commands.filter((c) => !query || c.name.toLowerCase().startsWith(query)).slice(0, 30).map((c): ListEntry => ({ kind: "command", name: c.name, description: c.description }));
    return [...actions, ...commands];
  }
  const mention = draft.match(/@([^\s@]*)$/);
  if (mention) {
    const query = mention[1].toLowerCase();
    return items.filter((i) => !i.trashed && (!query || i.title.toLowerCase().includes(query))).slice(0, 8).map((item): ListEntry => ({ kind: "paper", item }));
  }
  return null;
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

interface Summary { id: string; title: string; agent: string; modified: number; papers: string[] }

/** 历史 (CHAT-06): this paper's chats, or all, with search; rename and delete. */
function History({ chatKey, itemId, current, close }: { chatKey: string; itemId: string; current: string; close: (id?: string) => void }) {
  const [scope, setScope] = useState<"paper" | "all">("paper");
  const [query, setQuery] = useState("");
  const [lists, setLists] = useState<{ paper: Summary[]; all: Summary[] }>({ paper: [], all: [] });
  const reload = () => call("chat.history", { key: chatKey, item: itemId, query }).then(setLists);
  useEffect(() => { reload(); }, [query]);
  const shown = scope === "paper" ? lists.paper.filter((s) => !query || lists.all.some((a) => a.id === s.id) || s.title.toLowerCase().includes(query.toLowerCase())) : lists.all;
  return (
    <Sheet title={t("历史对话")} width={380} onEscape={() => close()} actions={<button className="btn" onClick={() => close()}>{t("关闭")}</button>}>
      <div className="segmented chat-history-scope">
        <button className={scope === "paper" ? "on" : ""} onClick={() => setScope("paper")}>{t("本文")}</button>
        <button className={scope === "all" ? "on" : ""} onClick={() => setScope("all")}>{t("全部")}</button>
      </div>
      <input className="field" placeholder={t("搜索对话")} value={query} onChange={(e) => setQuery(e.target.value)} onKeyDown={(e) => e.stopPropagation()} />
      <div className="chat-history">
        {shown.length === 0 && <div className="dim">{query ? t("没有找到") : t("还没有对话")}</div>}
        {shown.map((s) => (
          <div key={s.id} className={`row${s.id === current ? " current" : ""}`} onClick={() => close(s.id)}
            onContextMenu={(e) => {
              e.preventDefault();
              openMenuAt(e.currentTarget, [
                { label: t("重命名…"), action: async () => { const title = await askText(t("重命名对话"), t("名称"), s.title); if (title?.trim()) { await call("chat.rename", { id: s.id, title }); reload(); } } },
                { label: t("删除"), action: async () => { await call("chat.delete", { id: s.id }); reload(); } },
              ]);
            }}>
            <div className="title">{s.title || t("未命名对话")}</div>
            <div className="meta">{new Date(s.modified).toLocaleString()}{scope === "all" && s.papers.length ? " · " + (s.papers.length > 1 ? t("%@ 等 %lld 篇", s.papers[0], s.papers.length) : s.papers[0]) : ""}</div>
          </div>
        ))}
      </div>
    </Sheet>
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
