import MarkdownIt from "markdown-it";
import type StateCore from "markdown-it/lib/rules_core/state_core.mjs";
import katexModule from "@vscode/markdown-it-katex";
import hljs from "highlight.js/lib/common";
import type { Paper } from "./types";

// The plugin is CommonJS: depending on the bundler its default import is the function or { default: function }.
const katex = ((katexModule as unknown as { default?: typeof katexModule }).default ?? katexModule) as typeof katexModule;

/** `[p.5]`, `[p.5 "quote"]`, `[P2 p.5 "quote"]`, `[pp. 5–6]`, `[page 5]` — as ChatCitation.pattern in Swift. */
export const citationPattern = /\[(?:(P\d+)\s+)?(?:p\.|pp?\.\s?|page\s)(\d+)(?:[–-]\d+)?(?:[,;]?\s*["“]([^"”\]]{1,300})["”])?\]/gi;

export function escapeHTML(text: string): string {
  return text.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]!);
}

/** Markdown as agents write it: no raw HTML (escaped), math with KaTeX, highlighted code, page citations as links. */
export function makeRenderer(papers: () => Paper[], pageLabel: () => string): MarkdownIt {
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
  md.use(katex, { throwOnError: false, enableMathBlockInHtml: false, enableMathInlineInHtml: false, enableFencedBlocks: true });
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
          html.content = citationHTML(match[1] ?? null, Number(match[2]), match[3] ?? null, papers(), pageLabel());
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

function citationHTML(label: string | null, page: number, quote: string | null, papers: Paper[], pageLabel: string): string {
  const paper = label ? papers.find((p) => p.label.toUpperCase() === label.toUpperCase()) : papers.length === 1 ? papers[0] : undefined;
  const shown = (label && papers.length > 1 ? `${label.toUpperCase()} ` : "") + `p.${page}`;
  const title = [paper?.title, pageLabel.replace("%@", String(page)), quote ? `“${quote}”` : null].filter(Boolean).join(" · ");
  return `<a class="cite" href="#" data-page="${page}" data-label="${escapeHTML(label ?? "")}" data-item="${escapeHTML(paper?.itemId ?? "")}"` +
    ` data-quote="${escapeHTML(quote ?? "")}" title="${escapeHTML(title)}">${escapeHTML(shown)}</a>`;
}
