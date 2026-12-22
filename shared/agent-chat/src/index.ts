import "katex/dist/katex.min.css";
import "./styles.css";
import { atWork, makeRenderer } from "./markdown";
import { elapsedText, messageHTML } from "./render";
import { fill, morph } from "./morph";
import { icons } from "./icons";
import { revealStep, revealed, textLength } from "./reveal";
import { figureData, figureHTML, parseFigure, type FigureData, type FigureRect, type FigureResult } from "./figure";
import { findBoxes } from "./figureBoxes";
import { clipboardText, noteMarkdown } from "./noteText";
import type { Labels, Message, Outgoing, Paper } from "./types";

export type { Author, Block, Labels, Message, Outgoing, Paper, PermissionAnswer, ToolCall } from "./types";
export { citationPattern, citedPlaces, makeRenderer, markdownHeadings, markdownParts, type CitedPlace } from "./markdown";
export { cleanCut, revealed } from "./reveal";
export { elapsedText, messageHTML } from "./render";
export { figureMarkdown, parseFigure, type FigureData, type FigureRect, type FigureResult, type FigureSpec, type ManualRect } from "./figure";
export { mountFigureCanvas, type FigureCanvas } from "./figureCanvas";
export { groupModels, modelProvider, modelShortName, type ModelProvider } from "./providers";
export { answerText, clipboardText, latexToUnicode, mathToText, noteMarkdown, withoutOffers } from "./noteText";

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
  figureLoading: "正在取出 %@…",
  figureOpen: "在阅读器中打开这一页",
  figureExpand: "在画布中展开",
  figureWhole: "整张图",
  stopped: "已停止",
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
  /** The figure a figure tour asked for (CHAT-20), or why there is none. */
  setFigure(id: string, result: FigureResult): void;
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
  // Figure tours: what the app answered, and what was asked already (each figure once).
  const figures = new Map<string, FigureResult>();
  const asked = new Set<string>();
  const figurePage = (id: string) => figures.get(id)?.page;
  // Per figure: the part chosen, the parts' boxes once found, and what was drawn last (for ⤢).
  const chosen = new Map<string, number>();
  const boxes = new Map<string, (FigureRect | null)[]>();
  const drawn = new Map<string, FigureData>();
  const md = makeRenderer(() => papers, () => labels.page, (info, content, renderer, env) => {
    if (info !== "folio-figure") return null;
    const spec = parseFigure(content);
    // Still being written: a quiet line instead of JSON growing.
    if (!spec) return `<div class="figure-loading pending"><span class="live">${atWork(labels.figureLoading.replace("%@", ""))}</span></div>`;
    if (!asked.has(spec.id)) {
      asked.add(spec.id);
      const paper = spec.paper ? papers.find((p) => p.label.toUpperCase() === spec.paper) : papers.length === 1 ? papers[0] : undefined;
      // After this draw: the app may answer at once.
      queueMicrotask(() => post({ type: "figure", id: spec.id, itemId: paper?.itemId ?? null, label: spec.paper, page: spec.page, figure: spec.figure,
                                  anchors: spec.parts.map((p) => p.anchor) }));
    }
    const sections = (env.figureSections as Map<number, string> | undefined) ?? new Map<number, string>();
    const data = figureData(spec, figures.get(spec.id), boxes.get(spec.id), sections, papers);
    drawn.set(spec.id, data);
    return figureHTML(data, { selected: chosen.get(spec.id) ?? 0 }, renderer, labels);
  }, () => labels.copy);

  root.classList.add("folio-chat");
  root.innerHTML = `<div class="scroller" tabindex="-1"><div class="messages" role="log" aria-live="polite"></div></div>` +
    `<button type="button" class="jump" hidden></button><div class="ask-about" hidden><button type="button" class="button"></button></div>`;
  const scroller = root.querySelector<HTMLElement>(".scroller")!;
  const list = root.querySelector<HTMLElement>(".messages")!;
  const jump = root.querySelector<HTMLButtonElement>(".jump")!;
  const askAbout = root.querySelector<HTMLElement>(".ask-about")!;
  const askButton = askAbout.querySelector("button")!;

  // Following the end while the user stays there; reading further up, or with words of an answer selected, new text does
  // not pull them down.
  let following = true;
  const nearBottom = () => scroller.scrollHeight - scroller.scrollTop - scroller.clientHeight < 48;
  let top = 0;
  scroller.addEventListener("scroll", () => {
    // Only going up leaves the end: the view also gets smaller by itself (a message that waits takes a line).
    if (nearBottom()) following = true;
    else if (scroller.scrollTop < top - 1) following = false;
    top = scroller.scrollTop;
    if (following) jump.hidden = true;
    placeAskAbout();
    clearPinned();
  }, { passive: true });

  // A figure tour's picture stays at the top while its explanations are read. They are read below it, never behind it
  // (nor beside a narrow one): what has gone up under the picture is not drawn.
  const PINNED_GAP = 8;
  function clearPinned() {
    for (const focus of list.querySelectorAll<HTMLElement>(".folio-figure > .figure-focus")) {
      const picture = focus.parentElement!.querySelector<HTMLElement>(":scope > .figure-canvas");
      const under = picture ? picture.getBoundingClientRect().bottom + PINNED_GAP - focus.getBoundingClientRect().top : 0;
      const clip = under > PINNED_GAP ? `inset(${Math.round(under)}px -24px -24px)` : "";
      if (focus.style.clipPath !== clip) focus.style.clipPath = clip;
    }
  }
  const viewSize = new ResizeObserver((entries) => {
    if (entries.some((e) => e.target === scroller)) {
      if (following) scroller.scrollTop = scroller.scrollHeight;
      else if (nearBottom()) jump.hidden = true;
    }
    clearPinned();
  });
  viewSize.observe(scroller);
  viewSize.observe(list);
  jump.addEventListener("click", () => scrollToBottom(true));

  const dirty = new Set<string>();
  // Answers being shown at a steady pace: how many characters of their text are on screen. An answer that is
  // complete when it first arrives (history) is not in here and shows at once.
  const shown = new Map<string, number>();
  let frame = 0;
  let timer = 0;
  let lastTick = 0;
  // Several updates per frame (streamed tokens) are drawn once. WebKit pauses animation frames in a hidden or covered
  // window, so a timer draws them too.
  function flush() {
    cancelAnimationFrame(frame);
    clearTimeout(timer);
    frame = 0;
    timer = 0;
    const now = performance.now();
    const elapsed = lastTick ? (now - lastTick) / 1000 : 1 / 60;
    lastTick = now;
    let pending = false;
    for (const [id, count] of shown) {
      const message = messages.find((m) => m.id === id);
      if (!message) { shown.delete(id); continue; }
      const total = textLength(message);
      if (count < total) {
        shown.set(id, count + revealStep(total - count, elapsed));
        dirty.add(id);
        pending = true;
      } else if (!message.streaming) {
        // Shown in full and finished: from now on drawn as it is (its footer appears).
        shown.delete(id);
        dirty.add(id);
      } else if (count > total) {
        shown.set(id, total);
      }
    }
    for (const id of dirty) draw(id);
    dirty.clear();
    if (following) scroller.scrollTop = scroller.scrollHeight;
    else if (!nearBottom()) jump.hidden = false;
    clearPinned();
    if (pending) schedule(); else lastTick = 0;
  }
  function schedule() {
    if (frame || timer) return;
    frame = requestAnimationFrame(flush);
    timer = window.setTimeout(flush, 64);
  }

  function draw(id: string) {
    const stored = messages.find((m) => m.id === id);
    const existing = list.querySelector<HTMLElement>(`[data-id="${CSS.escape(id)}"]`);
    if (!stored) { existing?.remove(); return; }
    const count = shown.get(id);
    const message = count === undefined ? stored : revealed(stored, count);
    const template = document.createElement("template");
    const last = messages[messages.length - 1];
    // The answer before this one, to mark where another agent took over.
    let previous: Message | undefined;
    for (let i = messages.indexOf(stored) - 1; i >= 0 && !previous; i--) if (messages[i].role === "assistant") previous = messages[i];
    const texts: string[][] = [];
    template.innerHTML = messageHTML(message, md, labels, texts, { inserted: inserted.has(stored.id), isLast: stored === last,
                                                                 status: stored === last && message.streaming ? status : null, previous: previous?.author });
    const element = template.content.firstElementChild as HTMLElement;
    if (existing) {
      // In place: only what changed is touched (no flicker, the selection and the pointer stay); new parts fade in.
      morph(existing, element, texts, true);
    } else {
      fill(element, texts);
      if (animateNew) element.classList.add("arriving");
      list.appendChild(element);
    }
  }
  // How long the answer has been under way.
  const clock = window.setInterval(() => {
    for (const element of list.querySelectorAll<HTMLElement>(".elapsed")) {
      const text = elapsedText(Number(element.dataset.since), labels);
      if (element.textContent !== text) element.textContent = text;
    }
  }, 1000);
  // A part that faded in loses the class, so a later redraw does not start it again.
  list.addEventListener("animationend", (event) => {
    const target = event.target as HTMLElement;
    if (event.animationName === "chat-fresh") target.classList.remove("fresh");
    if (event.animationName === "chat-in") target.classList.remove("arriving");
  });

  // Messages already there when the chat opens (or the theme changes) do not move in.
  let animateNew = false;
  function redrawAll() {
    list.innerHTML = "";
    animateNew = false;
    for (const message of messages) draw(message.id);
    animateNew = true;
    clearPinned();
  }

  function scrollToBottom(smooth = false) {
    following = true;
    jump.hidden = true;
    scroller.scrollTo({ top: scroller.scrollHeight, behavior: smooth ? "smooth" : "auto" });
  }

  // Clicks: citations, permission answers, message actions, links, error buttons.
  root.addEventListener("click", (event) => {
    const target = event.target as HTMLElement;
    // The table of contents of an answer: to that heading (in the answer's own text, in order).
    const toc = target.closest<HTMLElement>("[data-toc]");
    if (toc) {
      const article = toc.closest("article");
      const all = [...(article?.querySelectorAll<HTMLElement>(".markdown > h1, .markdown > h2, .markdown > h3") ?? [])]
        .filter((h) => !h.closest(".folio-figure, .tools, .thought-body, .toc"));
      const heading = all[Number(toc.dataset.toc)];
      if (heading) {
        following = false;
        heading.scrollIntoView({ block: "start", behavior: "smooth" });
        heading.classList.remove("toc-target");
        void heading.offsetWidth;
        heading.classList.add("toc-target");
      }
      return;
    }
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
      if (/^(https?:|mailto:|folio:)/i.test(link.getAttribute("href") ?? "")) post({ type: "openLink", url: link.href });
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
    // The code of one block; its button says so for a moment.
    const copyCode = target.closest<HTMLElement>("[data-copy-code]");
    if (copyCode) {
      const code = copyCode.parentElement!.querySelector("pre")!.textContent!.replace(/\n$/, "");
      post({ type: "copy", messageId: copyCode.closest<HTMLElement>("[data-id]")?.dataset.id ?? "", text: code, code: true });
      copyCode.classList.add("done");
      copyCode.innerHTML = icons.check;
      setTimeout(() => { copyCode.classList.remove("done"); copyCode.innerHTML = icons.copy; }, 1400);
      return;
    }
    const action = target.closest<HTMLElement>("[data-action]");
    if (action) {
      const id = action.closest<HTMLElement>("[data-id]")?.dataset.id;
      const message = messages.find((m) => m.id === id);
      if (message) {
        if (action.dataset.action === "copy") {
          post({ type: "copy", messageId: message.id, text: clipboardText(message, figurePage) });
        } else if (!inserted.has(message.id)) {
          inserted.add(message.id);
          post({ type: "insertNote", messageId: message.id, text: noteMarkdown(message, papers, { figurePage }) });
          dirty.add(message.id);
          schedule();
        }
      }
      return;
    }
    const errorAction = target.closest<HTMLElement>("[data-error-action]");
    if (errorAction?.dataset.errorAction) post({ type: "errorAction", action: errorAction.dataset.errorAction });
  });

  // A figure tour: a box or a number chooses the part shown beside the figure; ⤢ opens the canvas.
  const choosePart = (figure: HTMLElement, index: number) => {
    const id = figure.dataset.figure!;
    const count = drawn.get(id)?.spec.parts.length ?? 0;
    if (index < 0 || index >= count) return;
    chosen.set(id, index);
    const message = figure.closest<HTMLElement>("[data-id]")?.dataset.id;
    if (!message) return;
    // Its explanation is read from its start, wherever the one before was left.
    const jumpWasHidden = jump.hidden;
    following = false;
    dirty.add(message);
    flush();
    const picture = figure.querySelector<HTMLElement>(":scope > .figure-canvas"), focus = figure.querySelector<HTMLElement>(":scope > .figure-focus");
    if (picture && focus) {
      // Where the picture's bottom is once it is pinned (not where it is now: a tour read to its end has pushed it up).
      const style = getComputedStyle(picture), top = scroller.getBoundingClientRect().top;
      const below = style.position === "sticky" ? top + parseFloat(style.top) + picture.offsetHeight + PINNED_GAP : top + PINNED_GAP;
      const start = focus.getBoundingClientRect().top;
      if (start < below) scroller.scrollTop -= below - start;
    }
    following = nearBottom();
    jump.hidden = following || jumpWasHidden;
    clearPinned();
  };
  root.addEventListener("click", (event) => {
    const target = event.target as Element;
    const figure = target.closest<HTMLElement>(".folio-figure");
    if (!figure) return;
    const expand = target.closest<HTMLElement>("[data-figure-expand]");
    if (expand) {
      event.stopPropagation();
      const data = drawn.get(figure.dataset.figure!);
      if (data) post({ type: "figureCanvas", data, index: chosen.get(data.spec.id) ?? 0 });
      return;
    }
    const part = target.closest<SVGGElement>("g.part");
    const step = target.closest<HTMLElement>("[data-figure-part]");
    if (part || step) {
      event.stopPropagation();
      choosePart(figure, part ? Number(part.dataset.n) - 1 : Number(step!.dataset.figurePart));
    }
  }, true);

  // A click that selects nothing clears the selection, wherever it lands (WebKit keeps it when the click is beside the
  // text, in the margin or between messages).
  let pressAt: { x: number; y: number } | null = null;
  root.addEventListener("mousedown", (event) => {
    pressAt = event.button === 0 && !event.shiftKey ? { x: event.clientX, y: event.clientY } : null;
  });
  root.addEventListener("mouseup", (event) => {
    const start = pressAt;
    pressAt = null;
    if (!start || Math.hypot(event.clientX - start.x, event.clientY - start.y) > 3 || event.detail > 1) return;
    if ((event.target as HTMLElement).closest(".ask-about, button, a, summary")) return;
    const selection = document.getSelection();
    if (!selection || selection.isCollapsed || selection.rangeCount === 0) return;
    // A click on the selected words themselves is left to WebKit (it collapses the selection there).
    const range = selection.getRangeAt(0);
    const inside = Array.from(range.getClientRects()).some((r) => event.clientX >= r.left && event.clientX <= r.right && event.clientY >= r.top && event.clientY <= r.bottom);
    if (!inside) { selection.removeAllRanges(); hideAskAbout(); }
  });

  // Selecting words in an answer offers 追问.
  let askable = "";
  function hideAskAbout() {
    askAbout.hidden = true;
    if (askable) following = nearBottom();
    askable = "";
  }
  /** Over the selected words, and with them wherever they move: an answer being written scrolls by itself. */
  function placeAskAbout() {
    const selection = document.getSelection();
    if (!askable || !selection?.rangeCount) return;
    const rect = selection.getRangeAt(0).getBoundingClientRect();
    const box = root.getBoundingClientRect(), view = scroller.getBoundingClientRect();
    askAbout.hidden = rect.bottom < Math.max(0, view.top) || rect.top > Math.min(window.innerHeight, view.bottom);
    askAbout.style.left = `${Math.max(8, Math.min(rect.left - box.left + rect.width / 2 - 30, box.width - 80))}px`;
    askAbout.style.top = `${Math.max(4, rect.top - box.top - 34)}px`;
  }
  const listening = new AbortController();
  document.addEventListener("selectionchange", () => {
    const selection = document.getSelection();
    const text = selection?.toString().trim() ?? "";
    if (!selection || !text || selection.rangeCount === 0) { hideAskAbout(); return; }
    const anchor = selection.anchorNode?.parentElement?.closest(".message.assistant");
    if (!anchor || !root.contains(anchor)) { hideAskAbout(); return; }
    askable = text;
    following = false;
    placeAskAbout();
    askButton.onclick = () => { post({ type: "askAbout", text }); selection.removeAllRanges(); hideAskAbout(); };
  }, { signal: listening.signal });

  function applyLabels() {
    jump.innerHTML = `<span>${labels.newMessages}</span>`;
    askButton.textContent = labels.askAbout;
  }
  applyLabels();

  const transcript: Transcript = {
    setMessages(next) {
      messages = [...next];
      shown.clear();
      redrawAll();
      scrollToBottom();
      requestAnimationFrame(() => scrollToBottom());
    },
    update(message) {
      const index = messages.findIndex((m) => m.id === message.id);
      if (message.role === "assistant" && message.streaming && !shown.has(message.id)) {
        // A new answer starts empty; one already on screen (the chat reopened while it runs) goes on from there.
        shown.set(message.id, index >= 0 ? textLength(messages[index]) : 0);
      }
      if (index >= 0) messages[index] = message;
      else {
        // The one before is not the last any more: its question is not asked again from there.
        if (messages.length) dirty.add(messages[messages.length - 1].id);
        messages.push(message);
      }
      dirty.add(message.id);
      schedule();
    },
    setPapers(next) {
      // The same again (Windows sends them with every change of the chat): nothing to draw.
      if (JSON.stringify(next) === JSON.stringify(papers)) return;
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
    setFigure(id, result) {
      const before = figures.get(id);
      figures.set(id, result);
      // Each part's box, found in the picture once it has loaded (again only for another picture: an update may only
      // bring boxes adjusted by hand).
      if (result.src && result.labels?.some(Boolean) && !(before?.src === result.src && boxes.has(id))) {
        const image = new Image();
        image.onload = () => {
          boxes.set(id, findBoxes(image, result.labels ?? []));
          for (const message of messages) if (message.blocks.some((b) => b.type === "text" && b.text.includes("folio-figure"))) dirty.add(message.id);
          schedule();
        };
        image.src = result.src;
      }
      for (const message of messages) {
        if (message.blocks.some((b) => b.type === "text" && b.text.includes("folio-figure"))) dirty.add(message.id);
      }
      schedule();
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
      shown.clear();
      cancelAnimationFrame(frame);
      clearTimeout(timer);
      clearInterval(clock);
      viewSize.disconnect();
      listening.abort();
      root.innerHTML = "";
    },
  };
  post({ type: "ready" });
  return transcript;
}
