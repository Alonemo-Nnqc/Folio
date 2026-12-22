// Development in a plain browser: the reading chat with a made-up agent that streams an answer, reads a file and asks
// before writing one. Never part of what the app runs through its host.
import { emitLocal } from "../rpc";

const agents = [
  { id: "codex", serviceId: "codex", name: "Codex", effortLevels: ["minimal", "low", "medium", "high", "xhigh", "max"] },
  { id: "claude", serviceId: "claudecode", name: "Claude Code", effortLevels: ["low", "medium", "high", "xhigh", "max"] },
  { id: "pi", serviceId: "picli", name: "pi", effortLevels: ["off", "low", "high", "max"] },
  { id: "deepseek", serviceId: "deepseek", name: "DeepSeek Harness", effortLevels: [] },
];

interface MockState { [key: string]: any }
// The host sends JSON, never its own objects.
const copy = (s: MockState) => JSON.parse(JSON.stringify(s));
/** Its messages only with another chat, as the host does. */
const emitState = (s: MockState, messages = false) => { const { messages: all, ...rest } = copy(s); emitLocal("chat.state", { state: messages ? { ...rest, messages: all } : rest }); };
/** One chat for every panel, as the host keeps it. */
let chat: MockState | null = null;
let written: { draft: string; quotes: any[] } = { draft: "", quotes: [] };

const libraryActions = [{ id: "organize-library", name: "按主题整理分组" }, { id: "find-related", name: "找出相关但未读的论文" }, { id: "reading-list", name: "生成阅读清单" }];

function fresh(item: string | null) {
  // The library's chat (CHAT-17): no paper until the user adds one.
  if (!item) return { ...freshPaper("x"), context: [], papers: [], actions: libraryActions };
  return freshPaper(item);
}

function freshPaper(item: string) {
  return {
    conversation: { id: crypto.randomUUID(), title: "", agent: "codex", model: "gpt-6.2-astra", effort: "low" },
    context: [{ id: `item:${item}`, kind: "item", ref: item, label: "UNet++: A Nested U-Net Architecture" }],
    messages: [] as any[],
    options: [
      { id: "folio.model", name: "Model", category: "model", current: "gpt-6.2-astra", choices: [{ value: "gpt-6.2-astra", name: "gpt-6.2-astra" }, { value: "gpt-6.2-sol", name: "gpt-6.2-sol" }] },
      { id: "folio.effort", name: "Effort", category: "effort", current: "low", choices: ["low", "medium", "high", "xhigh"].map((v) => ({ value: v, name: v })) },
    ],
    commands: [{ name: "compact", description: "Compact the conversation" }, { name: "review", description: "Review changes" }],
    papers: [{ label: "P1", itemId: item, title: "UNet++: A Nested U-Net Architecture" }],
    queue: [] as any[], contextUsage: null as any,
    isRunning: false, isConnecting: false, status: "", isStarted: false, canContinue: false,
    actions: [{ id: "explain-paper", name: "精读讲解" }, { id: "figure-table", name: "解读图表" }, { id: "math-derivation", name: "推导公式" },
              { id: "critical-review", name: "审稿视角" }, { id: "glossary", name: "术语表" }, { id: "reading-notes", name: "生成笔记" }],
  };
}

const answer = "UNet++ redesigns the skip pathways: instead of copying encoder features straight to the decoder, it passes them through **nested dense convolution blocks** [p.2 \"the feature maps of the encoder and decoder networks are semantically similar\"].\n\nFor node $X^{i,j}$:\n\n$$X^{i,j} = \\mathcal{H}\\left(\\left[\\left[X^{i,k}\\right]_{k=0}^{j-1}, \\mathcal{U}(X^{i+1,j-1})\\right]\\right)$$\n\n| Model | IoU (nuclei) |\n| --- | --- |\n| U-Net | 90.77 [p.6] |\n| UNet++ | 92.52 [p.6] |\n";

/** Sent now, or after the answer being written. ("空回答": an agent that says nothing; `?fast`: at once.) */
function send(text: string, editable = true) {
  if (chat!.isRunning) { chat!.queue.push({ id: crypto.randomUUID(), text, editable }); emitState(chat!); } else stream(text);
}

function stream(text: string, again = false) {
  const s = chat!;
  s.isRunning = true;
  s.isStarted = true;
  if (!s.conversation.title) s.conversation.title = text.slice(0, 40);
  const push = (message: any) => emitLocal("chat.message", { message: structuredClone(message) });
  if (!again) {
    const user = { id: crypto.randomUUID(), role: "user", blocks: [{ type: "text", text }] };
    s.messages.push(user);
    push(user);
  }
  const last = s.messages[s.messages.length - 1];
  const reply: any = { id: crypto.randomUUID(), role: "assistant", streaming: true, since: Date.now(), blocks: [],
    author: { agent: s.conversation.agent, model: s.conversation.model, effort: s.conversation.effort } };
  // The answer without words is written again in its place.
  if (last.role === "assistant" && !last.blocks.some((b: any) => b.type === "text" && b.text.trim())) { reply.id = last.id; s.messages.pop(); }
  s.messages.push(reply);
  push(reply);
  s.agents = [...new Set([...(s.agents ?? []), s.conversation.agent])];
  s.canContinue = true;
  emitState(s);
  const later = (run: () => void, ms: number) => setTimeout(() => { if (reply.streaming) { run(); push(reply); } }, ms);
  s.finish = (stopped = false) => {
    if (!reply.streaming) return;
    if (stopped) reply.blocks.push({ type: "stopped" });
    reply.streaming = false;
    delete reply.since;
    s.isRunning = false;
    s.contextUsage = { used: Math.min(190_000, (s.contextUsage?.used ?? 0) + 42_000), size: 200_000 };
    push(reply);
    emitState(s);
    const next = (!stopped || s.interrupted) && s.queue.shift();
    s.interrupted = false;
    if (next) stream(next.text);
  };
  later(() => reply.blocks.push({ type: "thought", text: "Reading the paper first.", seconds: null }), 200);
  if (text.includes("空回答")) {
    later(() => { reply.blocks = again ? [{ type: "text", text: "这次有了。" }] : [{ type: "error", kind: "empty", message: "智能体没有给出回答", action: "retry" }]; s.finish(); }, 1500);
    return;
  }
  later(() => {
    reply.blocks[0].seconds = 1.2;
    reply.blocks.push({ type: "tool", call: { id: "t1", title: "Read P1 - UNet++.md", kind: "read", status: "completed", input: "context/P1 - UNet++.md", output: "<!-- page 1 -->…" } });
    reply.blocks.push({ type: "text", text: "" });
  }, 900);
  const words = answer.split(/(?<=\s)/);
  words.forEach((word, i) => later(() => { reply.blocks[2].text += word; }, 1000 + i * 25));
  later(() => reply.blocks.push({ type: "permission", id: "perm-1", call: { id: "t2", title: "Write notes.md", kind: "edit", status: "pending", input: "notes.md" }, answer: null }), 1100 + words.length * 25);
}

const figureEdits = new Map<string, unknown>();

export function mockChat(method: string, params: any): any {
  switch (method) {
    case "chat.agents": return { agents, defaultAgent: "codex" };
    case "chat.open": chat ??= fresh(null); return { state: copy(chat), agents, ...copy(written) };
    case "chat.box": written = { draft: params.draft, quotes: params.quotes }; emitLocal("chat.box", { from: params.from, ...copy(written) }); return null;
    case "chat.new": chat = fresh(null); emitState(chat, true); return null;
    // Boxes adjusted on a figure's canvas, kept for the page's life.
    case "chat.figureEdits": {
      const id = String(params?.id ?? "");
      if (params && "manual" in params) { figureEdits.set(id, params.manual); return null; }
      return { manual: figureEdits.get(id) ?? null };
    }
    case "chat.history": {
      const now = Date.now();
      const sample = [
        { id: "h1", title: "精读讲解", agent: "codex", model: "gpt-6.2-astra", modified: now - 12 * 60_000, papers: ["UNet++"], agents: ["codex", "claude"] },
        { id: "h0", title: "对比三个分割网络", agent: "pi", model: "deepseek/deepseek-v4-pro", modified: now - 40 * 60_000, papers: ["UNet++"], agents: ["claude", "codex", "pi"] },
        { id: "h2", title: "What changes in the skip pathways?", agent: "pi", model: "deepseek/deepseek-flash", modified: now - 26 * 3600_000, papers: ["UNet++"] },
        { id: "h3", title: "生成笔记", agent: "claude", model: "sonnet", modified: now - 4 * 86_400_000, papers: ["UNet++", "SDSFusion"] },
      ];
      const q = String(params.query ?? "").toLowerCase();
      return { paper: params.item ? sample : [], all: sample.filter((x) => !q || x.title.toLowerCase().includes(q)) };
    }
    case "chat.send": send(params.text); return null;
    case "chat.run": send([...chat!.actions].find((a: any) => a.id === params.skill)?.name ?? "精读讲解", false); return null;
    case "chat.retry": stream(chat!.messages.findLast((m: any) => m.role === "user").blocks.find((b: any) => b.type === "text").text, true); return null;
    case "chat.sendNow": {
      const s = chat!, one = s.queue.find((q: any) => q.id === params.id);
      if (!one) return null;
      s.queue = [one, ...s.queue.filter((q: any) => q !== one)];
      if (s.isRunning) { s.interrupted = true; s.finish(true); } else stream(s.queue.shift().text);
      return null;
    }
    case "chat.unqueue": {
      const s = chat!, one = s.queue.find((q: any) => q.id === params.id);
      s.queue = s.queue.filter((q: any) => q !== one);
      emitState(s);
      if (one && params.edit) { written = { ...written, draft: written.draft.trim() ? written.draft + "\n" + one.text : one.text }; emitLocal("chat.box", { from: null, ...copy(written) }); }
      return null;
    }
    case "chat.answer": {
      const s = chat!;
      const reply = s.messages[s.messages.length - 1];
      const card = reply.blocks.find((b: any) => b.type === "permission" && b.id === params.id);
      if (card) card.answer = params.answer;
      s.finish?.();
      return null;
    }
    case "chat.cancel": chat?.finish?.(true); return null;
    case "chat.choose": {
      const option = chat!.options.find((o: any) => o.category === params.category);
      if (option) option.current = params.value;
      if (params.category === "model") chat!.conversation.model = params.value; else chat!.conversation.effort = params.value;
      emitState(chat!);
      return null;
    }
    case "chat.chooseAgent": chat!.conversation.agent = params.agent; chat!.conversation.model = params.model ?? null;
      chat!.conversation.effort = params.effort ?? null; chat!.options = []; emitState(chat!); return null;
    case "chat.addContext": {
      const s = chat!;
      s.context.push(...params.items.map((i: any) => ({ id: `${i.kind}:${i.ref}`, ...i })));
      s.papers = s.context.filter((c: any) => c.kind === "item").map((c: any, i: number) => ({ label: `P${i + 1}`, itemId: c.ref, title: c.label }));
      if (!s.isStarted && s.papers.length > 1 && s.actions === libraryActions) s.actions = [{ id: "literature-review", name: "综述所选论文" }, { id: "compare-papers", name: "对比论文" }, ...libraryActions];
      emitState(s);
      return null;
    }
    case "chat.removeContext": chat!.context = chat!.context.filter((c: any) => c.id !== params.id); emitState(chat!); return null;
    case "chat.connect": return null;
    case "chat.models": {
      const m = (value: string, levels?: string[]) => ({ value, name: value, levels: levels ?? null });
      const list = params.agent === "pi"
        ? [m("deepseek/deepseek-flash", ["off", "low", "high", "max"]), m("deepseek/deepseek-v4-pro", ["off", "high", "max"]), m("anthropic/claude-sonnet-5-5", ["off", "minimal", "low", "medium", "high", "xhigh"]),
           m("openai/gpt-6.2", ["off", "minimal", "low", "medium", "high", "xhigh"]), m("zhipu/glm-5", ["off", "minimal", "low", "medium", "high"]), m("qwen/qwen3-max", []), m("moonshot/kimi-k3", ["off", "minimal", "low", "medium", "high"])]
        : params.agent === "claude" ? [m("haiku", []), m("sonnet", ["low", "medium", "high", "max"]), m("opus", ["low", "medium", "high", "xhigh", "max"])]
        : params.agent === "deepseek" ? [m("deepseek-v4-flash", ["off", "high", "max"]), m("deepseek-v4-pro", ["off", "high", "max"])] : [];
      return new Promise((r) => setTimeout(() => r(list), 800));
    }
    case "chat.adapter": return { installed: false, name: "amp-acp", version: "0.13.0", repository: "https://github.com/tao12345666333/amp-acp", license: "Apache-2.0" };
    default: return null;
  }
}
