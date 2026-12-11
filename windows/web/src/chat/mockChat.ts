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
    isRunning: false, isConnecting: false, status: "", isStarted: false, canContinue: false,
    actions: [{ id: "explain-paper", name: "精读讲解" }, { id: "figure-table", name: "解读图表" }, { id: "math-derivation", name: "推导公式" },
              { id: "critical-review", name: "审稿视角" }, { id: "glossary", name: "术语表" }, { id: "reading-notes", name: "生成笔记" }],
  };
}

const answer = "UNet++ redesigns the skip pathways: instead of copying encoder features straight to the decoder, it passes them through **nested dense convolution blocks** [p.2 \"the feature maps of the encoder and decoder networks are semantically similar\"].\n\nFor node $X^{i,j}$:\n\n$$X^{i,j} = \\mathcal{H}\\left(\\left[\\left[X^{i,k}\\right]_{k=0}^{j-1}, \\mathcal{U}(X^{i+1,j-1})\\right]\\right)$$\n\n| Model | IoU (nuclei) |\n| --- | --- |\n| U-Net | 90.77 [p.6] |\n| UNet++ | 92.52 [p.6] |\n";

function stream(text: string) {
  const s = chat!;
  s.isRunning = true;
  s.isStarted = true;
  if (!s.conversation.title) s.conversation.title = text.slice(0, 40);
  const user = { id: crypto.randomUUID(), role: "user", blocks: [{ type: "text", text }] };
  const reply: any = { id: crypto.randomUUID(), role: "assistant", streaming: true, blocks: [],
    author: { agent: s.conversation.agent, model: s.conversation.model, effort: s.conversation.effort } };
  s.messages.push(user, reply);
  s.agents = [...new Set([...(s.agents ?? []), s.conversation.agent])];
  s.canContinue = true;
  emitLocal("chat.state", { state: copy(s) });
  const push = () => emitLocal("chat.message", { message: structuredClone(reply) });
  setTimeout(() => { reply.blocks.push({ type: "thought", text: "Reading the paper first.", seconds: null }); push(); }, 200);
  setTimeout(() => {
    reply.blocks[0].seconds = 1.2;
    reply.blocks.push({ type: "tool", call: { id: "t1", title: "Read P1 - UNet++.md", kind: "read", status: "completed", input: "context/P1 - UNet++.md", output: "<!-- page 1 -->…" } });
    reply.blocks.push({ type: "text", text: "" });
    push();
  }, 900);
  const words = answer.split(/(?<=\s)/);
  words.forEach((word, i) => setTimeout(() => { reply.blocks[2].text += word; push(); }, 1000 + i * 25));
  setTimeout(() => {
    reply.blocks.push({ type: "permission", id: "perm-1", call: { id: "t2", title: "Write notes.md", kind: "edit", status: "pending", input: "notes.md" }, answer: null });
    push();
  }, 1100 + words.length * 25);
  s.finish = () => {
    reply.streaming = false;
    s.isRunning = false;
    push();
    emitLocal("chat.state", { state: copy(s) });
  };
}

const figureEdits = new Map<string, unknown>();

export function mockChat(method: string, params: any): any {
  switch (method) {
    case "chat.agents": return { agents, defaultAgent: "codex" };
    case "chat.open": chat ??= fresh(null); return { state: copy(chat), agents, ...copy(written) };
    case "chat.box": written = { draft: params.draft, quotes: params.quotes }; emitLocal("chat.box", { from: params.from, ...copy(written) }); return null;
    case "chat.new": chat = fresh(null); emitLocal("chat.state", { state: copy(chat) }); return null;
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
    case "chat.send": stream(params.text); return null;
    case "chat.run": stream("精读讲解"); return null;
    case "chat.answer": {
      const s = chat!;
      const reply = s.messages[s.messages.length - 1];
      const card = reply.blocks.find((b: any) => b.type === "permission" && b.id === params.id);
      if (card) card.answer = params.answer;
      s.finish?.();
      return null;
    }
    case "chat.cancel": chat?.finish?.(); return null;
    case "chat.choose": {
      const option = chat!.options.find((o: any) => o.category === params.category);
      if (option) option.current = params.value;
      if (params.category === "model") chat!.conversation.model = params.value; else chat!.conversation.effort = params.value;
      emitLocal("chat.state", { state: copy(chat!) });
      return null;
    }
    case "chat.chooseAgent": chat!.conversation.agent = params.agent; chat!.conversation.model = params.model ?? null;
      chat!.conversation.effort = params.effort ?? null; chat!.options = []; emitLocal("chat.state", { state: copy(chat!) }); return null;
    case "chat.addContext": {
      const s = chat!;
      s.context.push(...params.items.map((i: any) => ({ id: `${i.kind}:${i.ref}`, ...i })));
      s.papers = s.context.filter((c: any) => c.kind === "item").map((c: any, i: number) => ({ label: `P${i + 1}`, itemId: c.ref, title: c.label }));
      if (!s.isStarted && s.papers.length > 1 && s.actions === libraryActions) s.actions = [{ id: "literature-review", name: "综述所选论文" }, { id: "compare-papers", name: "对比论文" }, ...libraryActions];
      emitLocal("chat.state", { state: copy(s) });
      return null;
    }
    case "chat.removeContext": chat!.context = chat!.context.filter((c: any) => c.id !== params.id); emitLocal("chat.state", { state: copy(chat!) }); return null;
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
