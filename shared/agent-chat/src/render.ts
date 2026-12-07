import type MarkdownIt from "markdown-it";
import { escapeHTML } from "./markdown";
import { icons, toolIcon } from "./icons";
import { modelShortName } from "./providers";
import { splitFigureSections } from "./figure";
import type { Author, Block, Labels, Message, ToolCall } from "./types";

/** HTML of one message. `md` renders Markdown; `labels` are the app's words; `previous` wrote the answer before. */
export function messageHTML(message: Message, md: MarkdownIt, labels: Labels, inserted = false, status: string | null = null,
                            previous: Author | null = null): string {
  const parts: string[] = [];
  const author = message.role === "assistant" ? message.author : undefined;
  // Another agent answers from here on: a thin line says who.
  if (author && previous && previous.agent !== author.agent) {
    parts.push(`<div class="handoff" role="separator"><span>${authorLogo(author)}${escapeHTML(labels.answeredBy.replace("%@", authorName(author)))}</span></div>`);
  }
  // A long answer with sections: their list, folded at its top, to go to one.
  if (message.role === "assistant" && !message.streaming) {
    const sections = headings(message);
    if (sections.length >= 3 && plainText(message).length >= 1200) {
      parts.push(`<details class="toc" data-key="toc"><summary>${icons.chevron}<span>${escapeHTML((labels.contents ?? "目录") + " · " + sections.length)}</span></summary>` +
        `<ol>${sections.map((h, i) => `<li class="level-${h.level}"><button type="button" data-toc="${i}">${escapeHTML(h.text)}</button></li>`).join("")}</ol></details>`);
    }
  }
  const blocks = message.blocks;
  const isStep = (b: Block) => b.type === "thought" || b.type === "tool" || (b.type === "text" && b.text.trim() === "");
  for (let index = 0; index < blocks.length; index++) {
    // The agent's process (its thinking and tool steps, however they alternate) is one line that opens on a click,
    // so the answer reads without a list of steps above it. While the agent works, the step under way shows below
    // that line.
    if (isStep(blocks[index]) && blocks[index].type !== "text") {
      let end = index;
      while (end < blocks.length && isStep(blocks[end])) end++;
      const trailing = message.streaming && end === blocks.length;
      // Still going: its last step stays out of the fold while it runs.
      let foldEnd = end;
      if (trailing) {
        let last = end - 1;
        while (last > index && blocks[last].type === "text") last--;
        const b = blocks[last];
        const running = (b.type === "tool" && b.call.status !== "completed" && b.call.status !== "failed")
          || (b.type === "thought" && (b.seconds === null || b.seconds === undefined));
        if (running) foldEnd = last;
      }
      const steps = blocks.slice(index, foldEnd).filter((b) => b.type !== "text");
      if (steps.length >= 2) {
        const seconds = steps.reduce((sum, b) => sum + (b.type === "thought" ? b.seconds ?? 0 : 0), 0);
        const failed = steps.some((b) => b.type === "tool" && b.call.status === "failed");
        const summary = [stepsSummary(steps, labels), seconds >= 1 ? labels.thoughtFor.replace("%@", formatSeconds(seconds)) : ""].filter(Boolean).join(" · ");
        parts.push(`<details class="tools folded process" data-key="proc-${index}"><summary>${icons.chevron}<span>${escapeHTML(summary)}</span>` +
          `<span class="status${failed ? " failed" : ""}">${failed ? icons.cross : icons.check}</span></summary>` +
          `<div class="tools-body">${blocksHTML(blocks, index, foldEnd, message, md, labels, false)}</div></details>`);
        if (foldEnd < end) parts.push(blocksHTML(blocks, foldEnd, end, message, md, labels));
        index = end - 1;
        continue;
      }
    }
    parts.push(blocksHTML(blocks, index, index + 1, message, md, labels));
    if (blocks[index].type === "tool") while (index + 1 < blocks.length && blocks[index + 1].type === "tool") index++;
  }
  // One line where the answer will appear, while the agent starts, thinks or works between steps: a breathing dot and
  // the agent's status (or 正在思考…) in a passing shimmer.
  if (message.role === "assistant" && message.streaming && (!hasVisibleOutput(message) || isBetweenSteps(message) || status)) {
    parts.push(`<div class="working" role="status"><span class="orb" aria-hidden="true"></span><span class="label">${escapeHTML(status || labels.thinking)}</span></div>`);
  }
  const body = parts.join("");
  if (message.role === "user") {
    return `<article class="message user" data-id="${escapeHTML(message.id)}"><div class="bubble">${body}</div></article>`;
  }
  const footer = message.streaming || !plainText(message)
    ? ""
    : `<footer class="actions">
         <button type="button" class="icon-button" data-action="copy" data-tip="${escapeHTML(labels.copy)}" aria-label="${escapeHTML(labels.copy)}">${icons.copy}</button>
         ${inserted
           ? `<button type="button" class="icon-button done" data-action="insertNote" data-tip="${escapeHTML(labels.inserted)}" aria-label="${escapeHTML(labels.inserted)}" disabled>${icons.check}</button>`
           : `<button type="button" class="icon-button" data-action="insertNote" data-tip="${escapeHTML(labels.insertNote)}" aria-label="${escapeHTML(labels.insertNote)}">${icons.note}</button>`}
         ${author ? authorHTML(author) : ""}
       </footer>`;
  return `<article class="message assistant${message.streaming ? " streaming" : ""}" data-id="${escapeHTML(message.id)}">${body}${footer}</article>`;
}

/** "Claude Code · opus" */
function authorName(author: Author): string {
  return [author.name || author.agent, author.model ? modelShortName(author.model) : null].filter(Boolean).join(" · ");
}

function authorLogo(author: Author): string {
  if (!author.icon) return "";
  const url = escapeHTML(author.icon);
  return author.template
    ? `<span class="logo template" style="-webkit-mask-image:url('${url}');mask-image:url('${url}')" aria-hidden="true"></span>`
    : `<img class="logo" src="${url}" alt="" aria-hidden="true">`;
}

/** Who wrote the answer, at the end of its actions; the full model and level on hover. */
function authorHTML(author: Author): string {
  const full = [author.name || author.agent, author.model, author.effort].filter(Boolean).join(" · ");
  return `<span class="author" data-tip="${escapeHTML(full)}">${authorLogo(author)}<span>${escapeHTML(authorName(author))}</span></span>`;
}

const defaultStepKinds = { read: "读取 %@ 处", search: "搜索 %@ 次", execute: "运行 %@ 条命令", edit: "修改 %@ 个文件", fetch: "查看 %@ 个网页", other: "%@ 个其他步骤" };

/** What a run of steps did, by kind ("读取 8 处 · 运行 3 条命令"), the most frequent first; "N 个步骤" when it only
 *  thought. */
function stepsSummary(steps: Block[], labels: Labels): string {
  const counts = new Map<keyof typeof defaultStepKinds, number>();
  for (const step of steps) {
    if (step.type !== "tool") continue;
    const kind = step.call.kind;
    const group = kind === "read" || kind === "search" || kind === "execute" || kind === "fetch" ? kind
      : kind === "edit" || kind === "delete" || kind === "move" ? "edit" : "other";
    counts.set(group, (counts.get(group) ?? 0) + 1);
  }
  if (counts.size === 0) return labels.steps.replace("%@", String(steps.length));
  const words = { ...defaultStepKinds, ...labels.stepKinds };
  const parts = [...counts].filter(([group]) => group !== "other").sort((a, b) => b[1] - a[1])
    .map(([group, n]) => words[group].replace("%@", String(n)));
  const other = counts.get("other");
  if (other) parts.push(words.other.replace("%@", String(other)));
  return parts.join(" · ");
}

/** Blocks `from` up to `to` (not included): consecutive tool calls form one group, so a long run of reads stays
 *  compact; at a tool, the group runs on past `to` to the end of its run of tools. */
function blocksHTML(blocks: Block[], from: number, to: number, message: Message, md: MarkdownIt, labels: Labels, fold = true): string {
  const parts: string[] = [];
  for (let index = from; index < to; index++) {
    const block = blocks[index];
    if (block.type === "tool") {
      const group: ToolCall[] = [];
      while (index < blocks.length && blocks[index].type === "tool") {
        group.push((blocks[index] as Extract<Block, { type: "tool" }>).call);
        index++;
      }
      index--;
      // The finished steps at the head of a run fold into one line once there are a few; the running ones stay below
      // it, open to watch. The fold only grows, so the list does not open and close as steps start and end.
      let finished = 0;
      while (finished < group.length && (group[finished].status === "completed" || group[finished].status === "failed")) finished++;
      const head = group.slice(0, finished);
      const rows = (calls: ToolCall[]) => calls.map((call) => toolHTML(call, labels, !!message.streaming)).join("");
      let html = "";
      if (fold && head.length >= 3) {
        const failed = head.some((call) => call.status === "failed");
        html += `<details class="tools folded" data-key="fold"><summary>${icons.chevron}<span>${escapeHTML(labels.steps.replace("%@", String(head.length)))}</span>` +
          `<span class="status${failed ? " failed" : ""}">${failed ? icons.cross : icons.check}</span></summary><div class="tools-body">${rows(head)}</div></details>`;
        html += rows(group.slice(finished));
      } else {
        html += rows(group);
      }
      parts.push(`<div class="tools">${html}</div>`);
      continue;
    }
    parts.push(blockHTML(block, md, labels, message, index === blocks.length - 1));
  }
  return parts.join("");
}

/** The agent finished a step (a tool ran, a thought ended, a card was answered) and nothing new shows yet. */
function isBetweenSteps(message: Message): boolean {
  const last = message.blocks[message.blocks.length - 1];
  if (!last) return false;
  switch (last.type) {
    case "tool": return last.call.status === "completed" || last.call.status === "failed";
    case "thought": return last.seconds !== null && last.seconds !== undefined;
    case "permission": return last.answer !== null;
    case "plan": return true;
    case "text": return last.text.trim() === "";
    default: return false;
  }
}

function hasVisibleOutput(message: Message): boolean {
  return message.blocks.some((b) => (b.type === "text" && b.text.trim() !== "") || b.type !== "text");
}

/** The headings of an answer's text (levels 1–3), in the order the page shows them: not those in code, nor a figure
 *  tour's part sections (they are shown in the figure's card). The transcript finds them by this order. */
export function headings(message: Message): { level: number; text: string }[] {
  const found: { level: number; text: string }[] = [];
  for (const block of message.blocks) {
    if (block.type !== "text") continue;
    const text = block.text.includes("```folio-figure") ? splitFigureSections(block.text).text : block.text;
    let fence = false;
    for (const line of text.split("\n")) {
      if (/^\s*(```|~~~)/.test(line)) { fence = !fence; continue; }
      if (fence) continue;
      const heading = /^(#{1,3})\s+(.+?)\s*#*\s*$/.exec(line);
      if (heading) found.push({ level: heading[1].length, text: heading[2].replace(/\*\*|__|`|\$/g, "").trim() });
    }
  }
  return found;
}

/** The message's own words, for copying and notes. */
export function plainText(message: Message): string {
  return message.blocks
    .map((b) => (b.type === "text" ? b.text : b.type === "quote" ? "> " + b.text.replace(/\n/g, "\n> ") : ""))
    .filter((t) => t.trim() !== "")
    .join("\n\n");
}

function blockHTML(block: Block, md: MarkdownIt, labels: Labels, message: Message, isLast: boolean): string {
  switch (block.type) {
    case "text":
      return message.role === "user"
        ? `<div class="text plain">${escapeHTML(block.text).replace(/\n/g, "<br>")}</div>`
        : block.text.includes("```folio-figure")
          // A figure tour: the sections on its parts go beside the figure, not after it.
          ? (() => { const { text, sections } = splitFigureSections(block.text); return `<div class="text markdown">${md.render(text, { figureSections: sections })}</div>`; })()
          : `<div class="text markdown">${md.render(block.text)}</div>`;
    case "thought": {
      const running = block.seconds === null && message.streaming && isLast;
      const summary = running ? labels.thinking : labels.thoughtFor.replace("%@", formatSeconds(block.seconds ?? 0));
      return `<details class="thought${running ? " running" : ""}"><summary>${icons.chevron}<span>${escapeHTML(summary)}</span></summary>` +
        `<div class="thought-body markdown">${md.render(block.text)}</div></details>`;
    }
    case "plan":
      return `<div class="plan"><div class="plan-title">${escapeHTML(labels.plan)}</div><ul>${block.entries
        .map((e) => `<li class="${e.status}">${e.status === "completed" ? icons.check : "<span class=\"dot\"></span>"}<span>${escapeHTML(e.content)}</span></li>`)
        .join("")}</ul></div>`;
    case "permission":
      return permissionHTML(block, labels);
    case "quote":
      return `<blockquote class="quote">${escapeHTML(block.text).replace(/\n/g, "<br>")}` +
        (block.page ? `<cite>${escapeHTML(labels.page.replace("%@", String(block.page)))}${block.label ? " · " + escapeHTML(block.label) : ""}</cite>` : "") +
        `</blockquote>`;
    case "context":
      return `<div class="context-added">${icons.plus}<span>${escapeHTML(labels.added)}</span>${block.labels
        .map((l) => `<span class="chip">${escapeHTML(l)}</span>`).join("")}</div>`;
    case "error": {
      const action = block.action && labels.errorActions[block.action]
        ? `<button type="button" class="button" data-error-action="${escapeHTML(block.action)}">${escapeHTML(labels.errorActions[block.action])}</button>`
        : "";
      return `<div class="error" role="alert">${icons.warning}<div class="error-body"><p>${escapeHTML(block.message)}</p>${action}</div></div>`;
    }
    case "tool":
      return toolHTML(block.call, labels, !!message.streaming);
  }
}

function formatSeconds(seconds: number): string {
  return seconds < 10 ? seconds.toFixed(1).replace(/\.0$/, "") : String(Math.round(seconds));
}

function toolHTML(call: ToolCall, labels: Labels, live = true): string {
  // A step left unfinished by an answer that stopped (Folio quit while it was written) does not spin for ever.
  const status = call.status === "completed" ? icons.check
    : call.status === "failed" ? icons.cross
    : live ? `<span class="spinner" aria-hidden="true"></span>` : "";
  const details = [
    call.input && call.input !== call.title ? `<div class="detail-label">${escapeHTML(labels.input)}</div><pre>${escapeHTML(call.input)}</pre>` : "",
    call.output ? `<div class="detail-label">${escapeHTML(labels.output)}</div><pre>${escapeHTML(call.output)}</pre>` : "",
  ].join("");
  const title = escapeHTML(friendlyTitle(call.title || call.kind));
  if (!details) {
    return `<div class="tool ${call.status}" data-key="${escapeHTML(call.id)}" data-kind="${call.kind}"><span class="kind">${toolIcon(call.kind)}</span><span class="title">${title}</span><span class="status">${status}</span></div>`;
  }
  return `<details class="tool ${call.status}" data-key="${escapeHTML(call.id)}" data-kind="${call.kind}"><summary><span class="kind">${toolIcon(call.kind)}</span>` +
    `<span class="title">${title}</span><span class="status">${status}</span></summary><div class="tool-details">${details}</div></details>`;
}

function permissionHTML(block: Extract<Block, { type: "permission" }>, labels: Labels): string {
  const call = block.call;
  const what = `<div class="permission-what">${toolIcon(call.kind)}<code>${escapeHTML(call.title || call.input || call.kind)}</code></div>` +
    (call.input && call.input !== call.title ? `<pre class="permission-input">${escapeHTML(call.input)}</pre>` : "");
  if (block.answer) {
    const text = block.answer === "reject" ? labels.rejected : block.answer === "cancelled" ? labels.cancelled : labels.allowed;
    return `<div class="permission answered ${block.answer}">${icons.shield}<div class="permission-body"><div class="permission-head">${escapeHTML(labels.wantsTo)}</div>${what}` +
      `<div class="permission-result">${escapeHTML(text)}</div></div></div>`;
  }
  return `<div class="permission waiting" data-permission="${escapeHTML(block.id)}">${icons.shield}<div class="permission-body">` +
    `<div class="permission-head">${escapeHTML(labels.wantsTo)}</div>${what}<div class="permission-buttons">` +
    `<button type="button" class="button primary" data-answer="allow_once">${escapeHTML(labels.allowOnce)}</button>` +
    `<button type="button" class="button" data-answer="allow_for_chat">${escapeHTML(labels.allowForChat)}</button>` +
    `<button type="button" class="button" data-answer="reject">${escapeHTML(labels.reject)}</button>` +
    `</div></div></div>`;
}

/** A step's title without the chat's own folder in front of its paths ("read …/Chats/<id>/context/P1 - x.md" → "read P1 - x.md"). */
export function friendlyTitle(title: string): string {
  const workspace = /(?:[A-Za-z]:)?[\\/][^"'`\n]*?[\\/]Chats[\\/][0-9A-Fa-f-]{36}(?:[\\/]context)?[\\/]?/g;
  const short = title.replace(workspace, "").replace(/\s{2,}/g, " ").trim();
  return short || title;
}
