import "katex/dist/katex.min.css";
import "./styles.css";
import { makeRenderer } from "./markdown";
import { messageHTML } from "./render";
import { clipboardText, noteMarkdown } from "./noteText";
import type { Labels, Message, Outgoing, Paper } from "./types";

export type { Author, Block, Labels, Message, Outgoing, Paper, PermissionAnswer, ToolCall } from "./types";
export { citationPattern } from "./markdown";
export { groupModels, modelProvider, modelShortName, type ModelProvider } from "./providers";
export { answerText, clipboardText, latexToUnicode, mathToText, noteMarkdown } from "./noteText";

export const defaultLabels: Labels = {
  thinking: "正在思考…",
  thoughtFor: "思考了 %@ 秒",
  allowOnce: "允许一次",
  allowForChat: "本对话内允许",
  reject: "拒绝",
  allowed: "已允许",
  rejected: "已拒绝",
  cancelled: "已取消",
  wantsTo: "智能体想要",
  copy: "复制",
  copied: "已复制",
  insertNote: "插入笔记",
  inserted: "已插入笔记",
  askAbout: "追问",
  newMessages: "新消息",
  added: "已添加",
  plan: "计划",
  page: "第 %@ 页",
  input: "输入",
  output: "输出",
  steps: "%@ 个步骤",
  answeredBy: "以下由 %@ 回答",
  errorActions: { login: "在终端中登录", settings: "打开设置", retry: "重试" },
};

export interface Transcript {
  /** Replaces every message. */
  setMessages(messages: Message[]): void;
  /** Adds a message or replaces the one with its id (streaming updates). */
  update(message: Message): void;
  setPapers(papers: Paper[]): void;
  setLabels(labels: Partial<Labels>): void;
  /** What the agent is doing while it works ("正在启动 Codex…", "正在压缩上下文"); null: the usual 正在思考…. */
  setStatus(status: string | null): void;
  /** Marks an answer as put into a note, or not (the app asked where, and the user chose nothing). */
  setInserted(messageId: string, inserted: boolean): void;
  /** Shows a short note below the last message ("已复制"). */
  flash(messageId: string, text: string): void;
  scrollToBottom(): void;
  destroy(): void;
}

/** Renders the chat's messages into `root` and reports what the user does through `post`. */
export function mountTranscript(root: HTMLElement, post: (message: Outgoing) => void, options: { labels?: Partial<Labels> } = {}): Transcript {
  let labels: Labels = { ...defaultLabels, ...options.labels, errorActions: { ...defaultLabels.errorActions, ...options.labels?.errorActions } };
  let papers: Paper[] = [];
  let messages: Message[] = [];
  /// Answers already put into the note: their button shows that, and a second click adds nothing.
  const inserted = new Set<string>();
  let status: string | null = null;
  const md = makeRenderer(() => papers, () => labels.page);

  root.classList.add("folio-chat");
  root.innerHTML = `<div class="scroller" tabindex="-1"><div class="messages" role="log" aria-live="polite"></div></div>` +
    `<button type="button" class="jump" hidden></button><div class="ask-about" hidden><button type="button" class="button"></button></div>`;
  const scroller = root.querySelector<HTMLElement>(".scroller")!;
  const list = root.querySelector<HTMLElement>(".messages")!;
  const jump = root.querySelector<HTMLButtonElement>(".jump")!;
  const askAbout = root.querySelector<HTMLElement>(".ask-about")!;
  const askButton = askAbout.querySelector("button")!;

  // Following the end while the user stays there; reading further up, new text does not pull them down.
  let following = true;
  const nearBottom = () => scroller.scrollHeight - scroller.scrollTop - scroller.clientHeight < 48;
  scroller.addEventListener("scroll", () => {
    following = nearBottom();
    if (following) jump.hidden = true;
    hideAskAbout();
  }, { passive: true });
  jump.addEventListener("click", () => scrollToBottom(true));

  const dirty = new Set<string>();
  let frame = 0;
  let timer = 0;
  // Several updates per frame (streamed tokens) are drawn once. WebKit pauses animation frames in a hidden or covered
  // window, so a timer draws them too.
  function flush() {
    cancelAnimationFrame(frame);
    clearTimeout(timer);
    frame = 0;
    timer = 0;
    for (const id of dirty) draw(id);
    dirty.clear();
    if (following) scroller.scrollTop = scroller.scrollHeight;
    else jump.hidden = false;
  }
  function schedule() {
    if (frame || timer) return;
    frame = requestAnimationFrame(flush);
    timer = window.setTimeout(flush, 100);
  }

  function draw(id: string) {
    const message = messages.find((m) => m.id === id);
    const existing = list.querySelector<HTMLElement>(`[data-id="${CSS.escape(id)}"]`);
    if (!message) { existing?.remove(); return; }
    // Keep open what the user opened (thinking, tool details) across redraws.
    const open = new Set<number>();
    existing?.querySelectorAll("details").forEach((d, i) => { if (d.open) open.add(i); });
    const template = document.createElement("template");
    const last = messages[messages.length - 1];
    // The answer before this one, to mark where another agent took over.
    let previous: Message | undefined;
    for (let i = messages.indexOf(message) - 1; i >= 0 && !previous; i--) if (messages[i].role === "assistant") previous = messages[i];
    template.innerHTML = messageHTML(message, md, labels, inserted.has(message.id), message === last && message.streaming ? status : null, previous?.author ?? null);
    const element = template.content.firstElementChild as HTMLElement;
    element.querySelectorAll("details").forEach((d, i) => { if (open.has(i)) d.open = true; });
    if (existing) {
      existing.replaceWith(element);
    } else {
      if (animateNew) element.classList.add("arriving");
      list.appendChild(element);
    }
  }

  // Messages already there when the chat opens (or the theme changes) do not move in.
  let animateNew = false;
  function redrawAll() {
    list.innerHTML = "";
    animateNew = false;
    for (const message of messages) draw(message.id);
    animateNew = true;
  }

  function scrollToBottom(smooth = false) {
    following = true;
    jump.hidden = true;
    scroller.scrollTo({ top: scroller.scrollHeight, behavior: smooth ? "smooth" : "auto" });
  }

  // Clicks: citations, permission answers, message actions, links, error buttons.
  root.addEventListener("click", (event) => {
    const target = event.target as HTMLElement;
    const cite = target.closest<HTMLElement>("a.cite");
    if (cite) {
      event.preventDefault();
      post({ type: "cite", itemId: cite.dataset.item || null, label: cite.dataset.label || null,
             page: Number(cite.dataset.page), quote: cite.dataset.quote || null });
      return;
    }
    const link = target.closest<HTMLAnchorElement>("a[href]");
    if (link) {
      event.preventDefault();
      if (/^(https?:|mailto:)/i.test(link.getAttribute("href") ?? "")) post({ type: "openLink", url: link.href });
      return;
    }
    const answer = target.closest<HTMLElement>("[data-answer]");
    if (answer) {
      const card = answer.closest<HTMLElement>("[data-permission]");
      if (card?.dataset.permission) {
        card.querySelectorAll("button").forEach((b) => (b.disabled = true));
        post({ type: "permission", id: card.dataset.permission, answer: answer.dataset.answer as "allow_once" });
      }
      return;
    }
    const action = target.closest<HTMLElement>("[data-action]");
    if (action) {
      const id = action.closest<HTMLElement>("[data-id]")?.dataset.id;
      const message = messages.find((m) => m.id === id);
      if (message) {
        if (action.dataset.action === "copy") {
          post({ type: "copy", messageId: message.id, text: clipboardText(message) });
        } else if (!inserted.has(message.id)) {
          inserted.add(message.id);
          post({ type: "insertNote", messageId: message.id, text: noteMarkdown(message, papers) });
          dirty.add(message.id);
          schedule();
        }
      }
      return;
    }
    const errorAction = target.closest<HTMLElement>("[data-error-action]");
    if (errorAction?.dataset.errorAction) post({ type: "errorAction", action: errorAction.dataset.errorAction });
  });

  // Selecting words in an answer offers 追问.
  function hideAskAbout() { askAbout.hidden = true; }
  document.addEventListener("selectionchange", () => {
    const selection = document.getSelection();
    const text = selection?.toString().trim() ?? "";
    if (!selection || !text || selection.rangeCount === 0) { hideAskAbout(); return; }
    const anchor = selection.anchorNode?.parentElement?.closest(".message.assistant");
    if (!anchor || !root.contains(anchor)) { hideAskAbout(); return; }
    const rect = selection.getRangeAt(0).getBoundingClientRect();
    const box = root.getBoundingClientRect();
    askAbout.hidden = false;
    askAbout.style.left = `${Math.max(8, Math.min(rect.left - box.left + rect.width / 2 - 30, box.width - 80))}px`;
    askAbout.style.top = `${Math.max(4, rect.top - box.top - 34)}px`;
    askButton.onclick = () => { post({ type: "askAbout", text }); selection.removeAllRanges(); hideAskAbout(); };
  });

  function applyLabels() {
    jump.innerHTML = `<span>${labels.newMessages}</span>`;
    askButton.textContent = labels.askAbout;
  }
  applyLabels();

  const transcript: Transcript = {
    setMessages(next) {
      messages = [...next];
      redrawAll();
      scrollToBottom();
      requestAnimationFrame(() => scrollToBottom());
    },
    update(message) {
      const index = messages.findIndex((m) => m.id === message.id);
      if (index >= 0) messages[index] = message; else messages.push(message);
      dirty.add(message.id);
      schedule();
    },
    setPapers(next) {
      papers = next;
      redrawAll();
    },
    setStatus(next) {
      if (next === status) return;
      status = next;
      const last = messages[messages.length - 1];
      if (last?.streaming) { dirty.add(last.id); schedule(); }
    },
    setLabels(next) {
      labels = { ...labels, ...next, errorActions: { ...labels.errorActions, ...next.errorActions } };
      applyLabels();
      redrawAll();
    },
    setInserted(messageId, on) {
      if (on === inserted.has(messageId)) return;
      if (on) inserted.add(messageId); else inserted.delete(messageId);
      dirty.add(messageId);
      schedule();
    },
    flash(messageId, text) {
      const element = list.querySelector<HTMLElement>(`[data-id="${CSS.escape(messageId)}"] .actions`);
      if (!element) return;
      const note = document.createElement("span");
      note.className = "flash";
      note.textContent = text;
      element.appendChild(note);
      setTimeout(() => note.remove(), 1400);
    },
    scrollToBottom: () => scrollToBottom(),
    destroy() {
      cancelAnimationFrame(frame);
      clearTimeout(timer);
      root.innerHTML = "";
    },
  };
  post({ type: "ready" });
  return transcript;
}
