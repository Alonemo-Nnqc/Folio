import MarkdownIt from "markdown-it";
import type StateBlock from "markdown-it/lib/rules_block/state_block.mjs";
import type StateCore from "markdown-it/lib/rules_core/state_core.mjs";
import type StateInline from "markdown-it/lib/rules_inline/state_inline.mjs";
import katexModule from "@vscode/markdown-it-katex";
import hljs from "highlight.js/lib/common";
import cjkFriendly from "markdown-it-cjk-friendly";
import { icons } from "./icons";
import type { Paper } from "./types";

// The plugin is CommonJS: depending on the bundler its default import is the function or { default: function }.
const katex = ((katexModule as unknown as { default?: typeof katexModule }).default ?? katexModule) as typeof katexModule;

// One cited place: `p.5`, `pp. 5–6`, `page 5`, `P2 p.5`, each with the words it rests on or not.
const citeItem = String.raw`(?:P\d+\s+)?(?:pp?\.\s?|page\s)\d+(?:\s*[–-]\s*\d+)?(?:[,;]?\s*["“][^"”]{1,300}["”])?`;
// A further place in the same brackets may be a bare page number: `[p.1, 5, 6]`.
const citeMore = String.raw`(?:P\d+\s+)?(?:(?:pp?\.\s?|page\s)?\d+)(?:\s*[–-]\s*\d+)?(?:[,;]?\s*["“][^"”]{1,300}["”])?`;

/** `[p.5]`, `[p.5 "quote"]`, `[P2 p.5 "quote"]`, `[pp. 5–6]`, `[page 5]`, and several in one pair of brackets
 *  (`[p.1, p.5, p.6]`, `[P1 p.2; P2 p.7]`) — as ChatCitation.pattern in Swift and C#. */
export const citationPattern = new RegExp(String.raw`\[${citeItem}(?:\s*[,;，；、]\s*${citeMore})*\]`, "gi");

/** One place a citation points to. */
export interface CitedPlace { label: string | null; page: number; quote: string | null }

/** The places of one bracketed citation (`[P2 p.3, p.5 "…"]`); a place without a label takes the one before it. */
export function citedPlaces(citation: string): CitedPlace[] {
  const inner = citation.replace(/^\[|\]$/g, "");
  // Split at separators outside quotation marks.
  const parts: string[] = [];
  let current = "";
  let quoted = false;
  for (const c of inner) {
    if (c === '"' || c === "“" || c === "”") quoted = c === "“" ? true : c === "”" ? false : !quoted;
    if (!quoted && /[,;，；、]/.test(c)) { parts.push(current); current = ""; continue; }
    current += c;
  }
  parts.push(current);
  const places: CitedPlace[] = [];
  let label: string | null = null;
  for (const raw of parts) {
    const part = raw.trim();
    if (!part) continue;
    const quoteOnly = /^["“]([^"”]{1,300})["”]$/.exec(part);
    if (quoteOnly && places.length) { places[places.length - 1].quote ??= quoteOnly[1]; continue; }
    const match = /^(?:(P\d+)\s+)?(?:pp?\.\s?|page\s)?(\d+)(?:\s*[–-]\s*\d+)?(?:\s*["“]([^"”]{1,300})["”])?$/i.exec(part);
    if (!match) continue;
    if (match[1]) label = match[1].toUpperCase();
    places.push({ label, page: Number(match[2]), quote: match[3] ?? null });
  }
  return places;
}

export function escapeHTML(text: string): string {
  return text.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]!);
}

/** What is under way, as a line whose light moves shows it: the light says that it goes on, not three dots. */
export const atWork = (text: string): string => text.replace(/\s*(?:…|\.{3})$/, "");

/** Remembers what `make` gave for a key: a streamed answer is drawn many times a second, its formulas and code the same. */
function remembered(make: (key: string) => string): (key: string) => string {
  const known = new Map<string, string>();
  return (key) => {
    let value = known.get(key);
    if (value === undefined) {
      if (known.size > 2000) known.clear();
      known.set(key, value = make(key));
    }
    return value;
  };
}

const highlighted = remembered((key) => {
  const split = key.indexOf("\n"), language = key.slice(0, split), code = key.slice(split + 1);
  try {
    return language && hljs.getLanguage(language) ? hljs.highlight(code, { language, ignoreIllegals: true }).value : hljs.highlightAuto(code).value;
  } catch {
    return escapeHTML(code);
  }
});

/** A web address in running text ends at a space, a quotation mark or Chinese punctuation (`见 https://a.org/b。`), and
 *  before punctuation that ends the sentence or a bracket it did not open. As URL in windows/web/src/notes/inline.ts. */
export function webAddressLength(text: string): number {
  let address = /^[^\s<>"'`|“”‘’，。、；：！？（）《》「」『』【】…]+/.exec(text)?.[0] ?? "";
  for (;;) {
    const last = address.slice(-1);
    if (/[.,;:!?*_~]/.test(last)) address = address.slice(0, -1);
    else if (last === ")" && address.split(")").length > address.split("(").length) address = address.slice(0, -1);
    else if (last === "]" && address.split("]").length > address.split("[").length) address = address.slice(0, -1);
    else return address.length;
  }
}

/** `\[ … \]` is also how Markdown writes plain brackets: only what looks like a formula is one. */
const looksLikeMath = (tex: string) => tex.trim() !== "" && (/[\\^_=]/.test(tex) || !/[\u3400-\u9fff]/.test(tex) && !/^[\s\d,;–-]*$/.test(tex));

/** `\(…\)` and `\[…\]` in a line, as many models write math. */
function bracketMath(state: StateInline, silent: boolean): boolean {
  if (state.src[state.pos] !== "\\") return false;
  const open = state.src[state.pos + 1];
  if (open !== "(" && open !== "[") return false;
  const end = state.src.indexOf(open === "(" ? "\\)" : "\\]", state.pos + 2);
  if (end < 0) return false;
  const tex = state.src.slice(state.pos + 2, end);
  if (!looksLikeMath(tex)) return false;
  if (!silent) {
    const token = state.push(open === "(" ? "math_inline" : "math_block", "math", 0);
    token.content = tex.trim();
    token.markup = open === "(" ? "\\(" : "\\[";
  }
  state.pos = end + 2;
  return true;
}

/** `\[` at the start of a line up to the line that ends with `\]`. */
function bracketMathBlock(state: StateBlock, start: number, end: number, silent: boolean): boolean {
  const from = state.bMarks[start] + state.tShift[start];
  if (state.src.slice(from, from + 2) !== "\\[") return false;
  for (let line = start; line < end; line++) {
    if (line > start && state.sCount[line] < state.blkIndent && !state.isEmpty(line)) return false;
    const text = state.src.slice(line === start ? from + 2 : state.bMarks[line] + state.tShift[line], state.eMarks[line]);
    const close = text.indexOf("\\]");
    if (close < 0) continue;
    if (text.slice(close + 2).trim() !== "") return false;
    const tex = line === start ? text.slice(0, close)
      : state.getLines(start, line, state.blkIndent, true).trimStart().slice(2) + text.slice(0, close);
    if (!looksLikeMath(tex)) return false;
    if (silent) return true;
    const token = state.push("math_block", "math", 0);
    token.block = true;
    token.content = tex.trim();
    token.map = [start, line + 1];
    token.markup = "\\[";
    state.line = line + 1;
    return true;
  }
  return false;
}

/** The few HTML tags agents use in Markdown (`<br>` in a table's cell, `H<sub>2</sub>O`), only in pairs and without
 *  attributes; every other tag shows as it is written. */
function smallTags(state: StateInline, silent: boolean): boolean {
  if (state.src[state.pos] !== "<") return false;
  const match = /^<(?:br\s*\/?|(\/)?(sub|sup|u|kbd|mark))>/i.exec(state.src.slice(state.pos, state.pos + 12));
  if (!match) return false;
  const [text, closing, name] = match;
  if (name) {
    const tag = name.toLowerCase();
    const open = state.tokens.reduce((n, t) => n + (t.type !== "html_inline" ? 0 : t.content === `<${tag}>` ? 1 : t.content === `</${tag}>` ? -1 : 0), 0);
    if (closing ? open <= 0 : !state.src.toLowerCase().includes(`</${tag}>`, state.pos)) return false;
  }
  if (!silent) state.push("html_inline", "", 0).content = name ? `<${closing ?? ""}${name.toLowerCase()}>` : "<br>";
  state.pos += text.length;
  return true;
}

/** `- [ ]` and `- [x]`: a box, ticked or not. */
function taskItems(state: StateCore): void {
  state.tokens.forEach((token, index) => {
    if (token.type !== "inline" || state.tokens[index - 1]?.type !== "paragraph_open" || state.tokens[index - 2]?.type !== "list_item_open") return;
    const first = token.children?.[0];
    const box = first?.type === "text" ? /^\[([ xX])\]\s+/.exec(first.content) : null;
    if (!box) return;
    first!.content = first!.content.slice(box[0].length);
    const html = new state.Token("html_inline", "", 0);
    html.content = `<span class="task${box[1] === " " ? "" : " done"}" role="img" aria-label="${box[1] === " " ? "☐" : "☑"}"></span>`;
    token.children!.unshift(html);
    state.tokens[index - 2].attrJoin("class", "task-item");
  });
}

/** The parts of a text at its top level (a paragraph, a list, a table …), each as HTML, so that a redraw touches only
 *  those that changed. */
export function markdownParts(md: MarkdownIt, text: string, env: Record<string, unknown> = {}): string[] {
  const parts: string[] = [];
  const tokens = md.parse(text, env);
  let start = 0, depth = 0;
  tokens.forEach((token, index) => {
    depth += token.nesting;
    if (depth > 0) return;
    const html = md.renderer.render(tokens.slice(start, index + 1), md.options, env).trim();
    if (html) parts.push(html);
    start = index + 1;
  });
  return parts;
}

/** The headings (levels 1–3) of a text's top level, in the order the page shows them, as plain words. */
export function markdownHeadings(md: MarkdownIt, text: string): { level: number; text: string }[] {
  const tokens = md.parse(text, {});
  return tokens.flatMap((token, index) => {
    if (token.type !== "heading_open" || token.level > 0 || !/^h[1-3]$/.test(token.tag)) return [];
    const words = (tokens[index + 1].children ?? []).map((t) => t.type === "softbreak" ? " " : t.type === "html_inline" ? "" : t.content).join("");
    return [{ level: Number(token.tag[1]), text: words.trim() }];
  });
}

/** Markdown as agents write it: no raw HTML (escaped), math with KaTeX, highlighted code, page citations as links.
 *  `copyLabel`: code gets a button that copies it (a click on `[data-copy-code]` is the caller's to answer). */
export function makeRenderer(papers: () => Paper[], pageLabel: () => string,
                             fence: (info: string, content: string, md: MarkdownIt, env: Record<string, unknown>) => string | null = () => null,
                             copyLabel?: () => string): MarkdownIt {
  const md: MarkdownIt = new MarkdownIt({
    html: false,
    linkify: true,
    breaks: false,
    highlight: (code: string, language: string) => `<pre class="hljs"><code>${highlighted(language + "\n" + code)}</code></pre>`,
  });
  // Addresses only where one is written out: "README.md", "train.py" and "e.g." are no websites.
  md.linkify.set({ fuzzyLink: false });
  md.linkify.add("http:", { validate: (text, pos) => {
    const rest = text.slice(pos);
    return /^\/\/[^\s/]/.test(rest) ? webAddressLength(rest) : 0;
  } });
  // A line of text over "---" is text and a rule: agents rarely mean a heading by it.
  md.disable("lheading");
  // Bold and italics next to Chinese punctuation (`**“为什么”**，`), which plain CommonMark leaves as asterisks.
  md.use(cjkFriendly);
  const before = new Set(md.block.ruler.getRules(""));
  md.use(katex, { throwOnError: false, enableMathBlockInHtml: false, enableMathInlineInHtml: false, enableFencedBlocks: true });
  // The plugin takes `$$x$$ and words after it` for a block without an end, and the words for math.
  const dollarBlock = md.block.ruler.getRules("").find((rule) => !before.has(rule))!;
  const interrupts = { alt: ["paragraph", "reference", "blockquote", "list"] };
  md.block.ruler.at("math_block", (state, start, end, silent) =>
    !/^\$\$.+?\$\$\s*\S/.test(state.src.slice(state.bMarks[start] + state.tShift[start], state.eMarks[start])) && dollarBlock(state, start, end, silent), interrupts);
  md.block.ruler.before("math_block", "bracket_math_block", bracketMathBlock, interrupts);
  md.inline.ruler.before("escape", "bracket_math", bracketMath);
  md.inline.ruler.before("html_inline", "small_tags", smallTags);
  for (const kind of ["math_inline", "math_block"] as const) {
    const draw = md.renderer.rules[kind]!;
    const drawn = remembered((tex) => draw([{ content: tex } as never], 0, md.options, {}, md.renderer) as string);
    md.renderer.rules[kind] = (tokens, index) => drawn(tokens[index].content);
  }
  // Blocks the transcript draws itself (a figure tour); every other fence as usual.
  const code = (rule: NonNullable<typeof md.renderer.rules.fence>): typeof rule => (...of) => {
    const html = rule(...of);
    if (!copyLabel || !html.startsWith("<pre")) return html;
    const label = escapeHTML(copyLabel());
    return `<div class="code">${html.trim()}<button type="button" class="icon-button" data-copy-code title="${label}" aria-label="${label}">${icons.copy}</button></div>\n`;
  };
  const plainFence = code(md.renderer.rules.fence!);
  md.renderer.rules.code_block = code(md.renderer.rules.code_block!);
  md.renderer.rules.fence = (tokens, index, options, env, self) =>
    fence(tokens[index].info.trim(), tokens[index].content, md, env ?? {}) ?? plainFence(tokens, index, options, env, self);
  // Web links and Folio's own (folio://open?item=…, which Folio's tools give agents for each paper); agents also write
  // file:// links to the working folder, which mean nothing to the reader.
  md.validateLink = (url: string) => /^(https?:|mailto:|folio:)/i.test(url.trim());
  md.core.ruler.push("folio_tasks", taskItems);
  // Display math in the middle of a paragraph stays in it (the plugin would put a paragraph in the paragraph).
  md.core.ruler.push("folio_display_math", (state: StateCore) => {
    for (const block of state.tokens) for (const token of block.children ?? []) if (token.type === "math_block") token.type = "math_display";
  });
  md.renderer.rules.math_display = (tokens, index) =>
    md.renderer.rules.math_block!(tokens, index, md.options, {}, md.renderer).trim().replace(/^<p/, "<span").replace(/<\/p>$/, "</span>");

  md.core.ruler.push("folio_citations", (state: StateCore) => {
    for (const block of state.tokens) {
      if (block.type !== "inline" || !block.children) continue;
      const children = [];
      let insideLink = 0;
      for (const token of block.children) {
        if (token.type === "link_open") insideLink++;
        if (token.type === "link_close") insideLink--;
        citationPattern.lastIndex = 0;
        if (token.type !== "text" || insideLink > 0 || !citationPattern.test(token.content)) {
          children.push(token);
          continue;
        }
        citationPattern.lastIndex = 0;
        let last = 0;
        for (const match of token.content.matchAll(citationPattern)) {
          const at = match.index ?? 0;
          if (at > last) {
            const text = new state.Token("text", "", 0);
            text.content = token.content.slice(last, at);
            children.push(text);
          }
          const html = new state.Token("html_inline", "", 0);
          html.content = citedPlaces(match[0]).map((place) => citationHTML(place, papers(), pageLabel())).join("");
          children.push(html);
          last = at + match[0].length;
        }
        if (last < token.content.length) {
          const text = new state.Token("text", "", 0);
          text.content = token.content.slice(last);
          children.push(text);
        }
      }
      block.children = children;
    }
    return true;
  });
  return md;
}

function citationHTML(place: CitedPlace, papers: Paper[], pageLabel: string): string {
  const { label, page, quote } = place;
  const paper = label ? papers.find((p) => p.label.toUpperCase() === label.toUpperCase()) : papers.length === 1 ? papers[0] : undefined;
  const shown = (label && papers.length > 1 ? `${label.toUpperCase()} ` : "") + `p.${page}`;
  const title = [paper?.title, pageLabel.replace("%@", String(page)), quote ? `“${quote}”` : null].filter(Boolean).join(" · ");
  // A citation is drawn as a chip of its own; `data-key` keeps a redraw from reusing it for another place.
  return `<a class="cite" href="#" data-key="${escapeHTML(`${label ?? ""}|${page}|${quote ?? ""}`)}" data-page="${page}" data-label="${escapeHTML(label ?? "")}"` +
    ` data-item="${escapeHTML(paper?.itemId ?? "")}" data-quote="${escapeHTML(quote ?? "")}" title="${escapeHTML(title)}">${escapeHTML(shown)}</a>`;
}
