import MarkdownIt from "markdown-it";
import type StateCore from "markdown-it/lib/rules_core/state_core.mjs";
import katexModule from "@vscode/markdown-it-katex";
import hljs from "highlight.js/lib/common";
import cjkFriendly from "markdown-it-cjk-friendly";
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

/** Markdown as agents write it: no raw HTML (escaped), math with KaTeX, highlighted code, page citations as links. */
export function makeRenderer(papers: () => Paper[], pageLabel: () => string,
                             fence: (info: string, content: string, md: MarkdownIt, env: Record<string, unknown>) => string | null = () => null): MarkdownIt {
  const md: MarkdownIt = new MarkdownIt({
    html: false,
    linkify: true,
    breaks: false,
    highlight(code: string, language: string): string {
      try {
        const highlighted = language && hljs.getLanguage(language)
          ? hljs.highlight(code, { language, ignoreIllegals: true }).value
          : hljs.highlightAuto(code).value;
        return `<pre class="hljs"><code>${highlighted}</code></pre>`;
      } catch {
        return `<pre class="hljs"><code>${escapeHTML(code)}</code></pre>`;
      }
    },
  });
  // Bold and italics next to Chinese punctuation (`**“为什么”**，`), which plain CommonMark leaves as asterisks.
  md.use(cjkFriendly);
  md.use(katex, { throwOnError: false, enableMathBlockInHtml: false, enableMathInlineInHtml: false, enableFencedBlocks: true });
  // Blocks the transcript draws itself (a figure tour); every other fence as usual.
  const plainFence = md.renderer.rules.fence!;
  md.renderer.rules.fence = (tokens, index, options, env, self) =>
    fence(tokens[index].info.trim(), tokens[index].content, md, env ?? {}) ?? plainFence(tokens, index, options, env, self);
  // Only web links; agents also write file:// links to the working folder, which mean nothing to the reader.
  md.validateLink = (url: string) => /^(https?:|mailto:)/i.test(url.trim());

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
