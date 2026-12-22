import { inlineSpans } from "./inline.ts";

// What is copied from a web page, Word or Excel, as Markdown: headings, lists, tables, links, emphasis, code and formulas
// stay what they are. The same as on the Mac (HTMLMarkdown.swift); both run shared/markdown/html-cases.json.

interface Element { tag: string; attributes: Record<string, string>; children: (Element | string)[] }

const VOID = new Set(["area", "base", "br", "col", "hr", "img", "input", "link", "meta", "source", "wbr"]);
const SKIPPED = new Set(["script", "style", "head", "title", "noscript", "svg", "template", "button", "select", "iframe", "object", "audio", "video"]);
const BLOCKS = new Set(["address", "article", "aside", "blockquote", "body", "center", "dd", "details", "dialog", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6",
  "header", "hr", "html", "li", "main", "nav", "ol", "p", "pre", "section", "summary", "table", "tbody", "td", "tfoot", "th", "thead", "tr", "ul"]);
/** What a tag that begins ends, if it is open: `<li>` the `<li>` before it, up to the list. */
const ENDS: Record<string, [string[], string[]]> = {
  li: [["li"], ["ul", "ol"]], tr: [["tr", "td", "th"], ["table"]], td: [["td", "th"], ["tr", "table"]], th: [["td", "th"], ["tr", "table"]], dt: [["dt", "dd"], ["dl"]], dd: [["dt", "dd"], ["dl"]],
};
const NAMED: Record<string, string> = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: "\u00a0", copy: "©", reg: "®", mdash: "—", ndash: "–", hellip: "…", lsquo: "‘", rsquo: "’", ldquo: "“", rdquo: "”", middot: "·", times: "×", bull: "•", deg: "°", plusmn: "±", minus: "−", le: "≤", ge: "≥", ne: "≠", alpha: "α", beta: "β", gamma: "γ", lambda: "λ", mu: "μ", sigma: "σ", rarr: "→", larr: "←", ensp: " ", emsp: " ", thinsp: " ", zwnj: "", zwj: "" };

const decoded = (text: string) => text.replace(/&(?:#(\d+)|#[xX]([0-9a-fA-F]+)|([a-zA-Z]+));/g, (all, dec, hex, name) => {
  if (name) return NAMED[name] ?? all;
  const code = dec ? parseInt(dec, 10) : parseInt(hex, 16);
  return code > 0 && code <= 0x10ffff && !(code >= 0xd800 && code <= 0xdfff) ? String.fromCodePoint(code) : all;
});

const lastOf = <T,>(list: T[], test: (x: T) => boolean) => { for (let k = list.length - 1; k >= 0; k--) if (test(list[k])) return k; return -1; };

function parse(html: string): Element {
  const root: Element = { tag: "body", attributes: {}, children: [] }, open = [root];
  let skipping = "";
  for (const m of html.matchAll(/<!--[\s\S]*?-->|<![^>]*>|<\?[^>]*>|<(\/?)([a-zA-Z][\w:-]*)((?:[^>"']|"[^"]*"|'[^']*')*)>|[^<]+|</g)) {
    const tag = m[2]?.toLowerCase();
    if (skipping) { if (tag === skipping && m[1]) skipping = ""; continue; }
    const top = open[open.length - 1];
    if (!tag) { if (!m[0].startsWith("<!") && !m[0].startsWith("<?")) top.children.push(decoded(m[0])); continue; }
    if (m[1]) {
      const at = lastOf(open, (e) => e.tag === tag);
      if (at > 0) open.length = at;
      continue;
    }
    if (SKIPPED.has(tag)) { if (!m[3].endsWith("/")) skipping = tag; continue; }
    if (ENDS[tag]) {
      const [ended, within] = ENDS[tag], from = lastOf(open, (e) => within.includes(e.tag)), at = open.findIndex((e, k) => k > from && ended.includes(e.tag));
      if (at > 0) open.length = at;
    } else if (BLOCKS.has(tag) && open[open.length - 1].tag === "p") open.length -= 1;
    const attributes: Record<string, string> = {};
    for (const a of m[3].matchAll(/([^\s=/"'>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+)))?/g)) attributes[a[1].toLowerCase()] = decoded(a[2] ?? a[3] ?? a[4] ?? "");
    const element: Element = { tag, attributes, children: [] };
    open[open.length - 1].children.push(element);
    if (!VOID.has(tag) && !m[3].endsWith("/")) open.push(element);
  }
  return root;
}

const elements = (e: Element) => e.children.filter((c): c is Element => typeof c !== "string");
const raw = (e: Element): string => e.children.map((c) => (typeof c === "string" ? c : c.tag === "br" ? "\n" : raw(c))).join("");
const has = (e: Element, name: string) => (e.attributes.class ?? "").split(/\s+/).includes(name);
const style = (e: Element, name: string) => new RegExp(`(?:^|;)\\s*${name}\\s*:\\s*([^;]+)`, "i").exec(e.attributes.style ?? "")?.[1].trim().toLowerCase() ?? "";
function find(e: Element, test: (e: Element) => boolean): Element | null {
  for (const c of elements(e)) { const found = test(c) ? c : find(c, test); if (found) return found; }
  return null;
}

interface Look { bold: boolean; italic: boolean; strike: boolean }
/** A piece of a document. `line`: one of several lines that follow each other, not a paragraph. */
interface Piece { text: string; line: boolean }

class Writer {
  /** Something in it is more than text. */
  structured = false;
  private look: Look = { bold: false, italic: false, strike: false };

  /** The formula an element is, however it was typeset. */
  private formula(e: Element): { tex: string; display: boolean } | null {
    if (has(e, "katex") || has(e, "katex-display") || e.tag === "math" || has(e, "MathJax")) {
      const note = find(e, (x) => x.tag === "annotation" && (x.attributes.encoding ?? "").includes("tex")), math = e.tag === "math" ? e : find(e, (x) => x.tag === "math");
      const tex = (note ? raw(note) : math?.attributes.alttext ?? "").trim();
      return tex ? { tex, display: has(e, "katex-display") || math?.attributes.display === "block" } : null;
    }
    if (e.tag === "img" && /\bmwe-math/.test(e.attributes.class ?? "") && e.attributes.alt) return { tex: e.attributes.alt.replace(/^\{\\displaystyle\s*([\s\S]*)\}$/, "$1").trim(), display: /\bmwe-math-fallback-image-display\b/.test(e.attributes.class) };
    return null;
  }

  /** Text that reads as symbols would is kept from being them. */
  private escaped(text: string) {
    const marks = inlineSpans(text).filter((s) => s.kind !== "url" && s.kind !== "math").flatMap((s) => (s.innerTo < s.to ? [s.from, s.innerTo] : [s.from])).sort((a, b) => b - a);
    for (const at of marks) text = text.slice(0, at) + "\\" + text.slice(at);
    return text;
  }

  /** What is in a line. White space is as a browser shows it. */
  inline(nodes: (Element | string)[]): string {
    let out = "";
    for (const node of nodes) {
      if (typeof node === "string") { out += this.escaped(node.replace(/[\s\u00a0]+/g, " ")); continue; }
      out += this.element(node);
    }
    return out;
  }

  private element(e: Element): string {
    const formula = this.formula(e);
    if (formula) { this.structured = true; return formula.display ? `\n$$${formula.tex.replace(/\s*\n\s*/g, " ")}$$\n` : `$${formula.tex.replace(/\s*\n\s*/g, " ")}$`; }
    if (style(e, "display") === "none" || e.attributes["aria-hidden"] === "true") return "";
    if (e.tag === "br") return "\n";
    if (e.tag === "input") return "";
    if (e.tag === "img") {
      const src = e.attributes.src ?? "";
      if (!/^https?:\/\//i.test(src)) return "";
      this.structured = true;
      return `![${(e.attributes.alt ?? "").replace(/[[\]\n]/g, " ").trim()}](${this.address(src)})`;
    }
    if (e.tag === "code" || e.tag === "tt" || e.tag === "samp") {
      const code = raw(e).replace(/[\s\u00a0]+/g, " ").trim();
      if (!code) return "";
      this.structured = true;
      const longest = Math.max(0, ...[...code.matchAll(/`+/g)].map((m) => m[0].length)), marks = "`".repeat(longest + 1);
      return code.startsWith("`") || code.endsWith("`") ? `${marks} ${code} ${marks}` : marks + code + marks;
    }
    if (e.tag === "a") {
      const href = e.attributes.href ?? "", before = this.structured, words = this.inline(e.children);
      if (!/^(?:https?:\/\/|mailto:|folio:)/i.test(href) || !words.trim()) return words;
      if (words.trim() === href) { this.structured = before; return words; }
      this.structured = true;
      const [, lead, text, tail] = /^(\s*)([\s\S]*?)(\s*)$/.exec(words)!;
      return `${lead}[${text.replace(/\n+/g, " ").replace(/(!?\[(?:[^[\]]*)\]\([^)]*\))|([[\]])/g, (_all, picture, bracket) => picture ?? (/\[[^[\]]*\]/.test(text) ? bracket : "\\" + bracket))}](${this.address(href)})${tail}`;
    }
    const tags: Record<string, string> = { sub: "sub", sup: "sup", u: "u", ins: "u", kbd: "kbd", mark: "mark" };
    if (tags[e.tag]) {
      const inner = this.inline(e.children);
      if (!inner.trim() || /[<>\n]/.test(inner)) return inner;
      this.structured = true;
      return e.tag === "mark" ? `==${inner.trim()}==` : `<${tags[e.tag]}>${inner}</${tags[e.tag]}>`;
    }
    const weight = style(e, "font-weight"), light = weight === "normal" || (parseInt(weight, 10) > 0 && parseInt(weight, 10) < 600);
    const slant = style(e, "font-style");
    const bold = (["b", "strong"].includes(e.tag) && !light) || weight === "bold" || parseInt(weight, 10) >= 600;
    const italic = (["i", "em", "cite", "dfn", "var"].includes(e.tag) && slant !== "normal") || slant === "italic" || slant === "oblique";
    const strike = ["s", "del", "strike"].includes(e.tag) || /line-through/.test(style(e, "text-decoration") + style(e, "text-decoration-line"));
    const old = this.look, marks = [strike && !old.strike ? "~~" : "", bold && !old.bold ? "**" : "", italic && !old.italic ? "*" : ""].join("");
    this.look = { bold: old.bold || bold, italic: old.italic || italic, strike: old.strike || strike };
    const inner = BLOCKS.has(e.tag) ? this.blocks(e.children).map((p) => p.text).join("\n") : this.inline(e.children);
    this.look = old;
    if (!marks || !inner.trim()) return inner;
    this.structured = true;
    // The symbols are next to what they mark, line by line.
    const close = marks.startsWith("~~") ? (marks.slice(2) === "***" ? "***" : marks.slice(2)) + "~~" : marks;
    return inner.split("\n").map((line) => { const [, lead, text, tail] = /^(\s*)([\s\S]*?)(\s*)$/.exec(line)!; return text ? lead + marks + text + close + tail : line; }).join("\n");
  }

  private address(url: string) { return url.trim().replace(/\s/g, "%20").replace(/\(/g, "%28").replace(/\)/g, "%29"); }

  /** The lines of what is in a line: trimmed, and without empty ones at the ends. */
  private lines(text: string) { return text.split("\n").map((l) => l.replace(/ {2,}/g, " ").trim()).join("\n").replace(/\n{2,}/g, "\n").trim(); }

  blocks(nodes: (Element | string)[]): Piece[] {
    const out: Piece[] = [];
    let run: (Element | string)[] = [];
    const flush = (line: boolean) => {
      const text = this.lines(this.inline(run));
      run = [];
      if (text) out.push({ text, line });
    };
    for (const node of nodes) {
      // An element of a line that holds blocks (an <a> or a <span> around paragraphs, Google Docs' <b>) is looked into.
      if (typeof node === "string" || !(BLOCKS.has(node.tag) || (!this.formula(node) && find(node, (e) => BLOCKS.has(e.tag))))) { run.push(node); continue; }
      flush(false);
      if (style(node, "display") === "none" || node.attributes["aria-hidden"] === "true") continue;
      out.push(...this.block(node));
    }
    flush(false);
    return out;
  }

  private block(e: Element): Piece[] {
    const heading = /^h([1-6])$/.exec(e.tag);
    if (heading) {
      const old = this.look;
      this.look = { ...old, bold: true };
      const text = this.lines(this.inline(e.children)).replace(/\n/g, " ");
      this.look = old;
      if (!text) return [];
      this.structured = true;
      return [{ text: `${"#".repeat(Number(heading[1]))} ${text}`, line: false }];
    }
    switch (e.tag) {
      case "hr": this.structured = true; return [{ text: "---", line: false }];
      case "pre": return this.code(e);
      case "ul": case "ol": return this.list(e, 0);
      case "li": return this.list({ tag: "ul", attributes: {}, children: [e] }, 0);
      case "table": return this.table(e);
      case "blockquote": {
        const inner = joined(this.blocks(e.children));
        if (!inner) return [];
        this.structured = true;
        return [{ text: inner.split("\n").map((l) => (l ? `> ${l}` : ">")).join("\n"), line: false }];
      }
      default: break;
    }
    const word = /mso-list:[^;]*?level(\d)/i.exec(e.attributes.style ?? "");
    const pieces = this.blocks(e.children);
    if (word && pieces.length === 1) {
      // A list as Word writes it: paragraphs that begin with their mark.
      const m = /^(?:([·•o§\uf0b7\uf0a7*-])|(\d{1,9})[.)、])\s+([\s\S]+)$/.exec(pieces[0].text);
      if (m) { this.structured = true; return [{ text: "  ".repeat(Number(word[1]) - 1) + (m[2] ? `${m[2]}. ` : "- ") + m[3].replace(/\n/g, " "), line: true }]; }
    }
    if (!pieces.length) return e.tag === "div" && raw(e).includes("\n") && !raw(e).trim() ? [{ text: "", line: true }] : [];
    // <div>one line</div><div>the next</div>
    return e.tag === "div" && pieces.length === 1 && !find(e, (x) => x.tag === "p") && !/^(?:[#>|`]|[-*\d])/.test(pieces[0].text) ? [{ text: pieces[0].text, line: true }] : pieces;
  }

  private code(e: Element): Piece[] {
    const text = raw(e).replace(/\r\n?/g, "\n").replace(/\u00a0/g, " ").replace(/^\n/, "").replace(/\s+$/, "");
    if (!text.trim()) return [];
    this.structured = true;
    const inner = find(e, (x) => x.tag === "code"), language = /(?:^|\s)(?:language|lang|highlight-source)-([\w+#-]+)/.exec(`${e.attributes.class ?? ""} ${inner?.attributes.class ?? ""}`)?.[1] ?? "";
    const fence = "`".repeat(Math.max(3, ...[...text.matchAll(/`{3,}/g)].map((m) => m[0].length + 1)));
    return [{ text: `${fence}${language}\n${text}\n${fence}`, line: false }];
  }

  private list(e: Element, indent: number): Piece[] {
    let number = parseInt(e.attributes.start ?? "", 10) || 1;
    const lines: string[] = [];
    for (const child of elements(e)) {
      // A list right inside a list, as some editors write them.
      if (child.tag === "ul" || child.tag === "ol") { lines.push(...this.list(child, indent + 2).map((p) => p.text)); continue; }
      if (child.tag !== "li") continue;
      const mark = e.tag === "ol" ? `${number++}. ` : "- ", inside = indent + mark.length;
      const box = find(child, (x) => x.tag === "input" && x.attributes.type === "checkbox");
      const nested = (x: Element): boolean => x.tag === "ul" || x.tag === "ol";
      const own: (Element | string)[] = [], below: string[] = [];
      const rest = elements(child).length === 1 && elements(child)[0].tag === "div" ? elements(child)[0].children : child.children;
      for (const node of rest) {
        if (typeof node !== "string" && nested(node)) below.push(...this.list(node, inside).map((p) => p.text)); else own.push(node);
      }
      const text = joined(this.blocks(own)).split("\n");
      lines.push(" ".repeat(indent) + mark + (box ? (box.attributes.checked != null ? "[x] " : "[ ] ") : "") + (text[0] ?? ""));
      for (const line of text.slice(1)) lines.push(line ? " ".repeat(inside) + line : "");
      lines.push(...below);
    }
    if (!lines.length) return [];
    this.structured = true;
    return [{ text: lines.join("\n"), line: false }];
  }

  private table(e: Element): Piece[] {
    const rows: Element[] = [];
    const collect = (x: Element) => { for (const c of elements(x)) { if (c.tag === "tr") rows.push(c); else if (c.tag !== "table") collect(c); } };
    collect(e);
    const cells = rows.map((r) => elements(r).filter((c) => c.tag === "td" || c.tag === "th"));
    const width = Math.max(0, ...cells.map((r) => r.reduce((n, c) => n + (parseInt(c.attributes.colspan ?? "", 10) || 1), 0)));
    // One that only lays a page out.
    if (width < 2 || find(e, (x) => x.tag === "table")) return cells.flat().flatMap((c) => this.blocks(c.children));
    const align = (c?: Element) => { const a = c ? c.attributes.align?.toLowerCase() || style(c, "text-align") : ""; return a === "center" ? ":---:" : a === "right" ? "---:" : "---"; };
    const written = cells.map((row) => {
      const old = this.look, out: string[] = [];
      for (const c of row) {
        this.look = { ...old, bold: old.bold || c.tag === "th" };
        out.push(this.blocks(c.children).map((p) => p.text).join("\n").replace(/\n+/g, "<br>").replace(/\|/g, "\\|"));
        for (let k = 1; k < (parseInt(c.attributes.colspan ?? "", 10) || 1); k++) out.push("");
      }
      this.look = old;
      while (out.length < width) out.push("");
      return `| ${out.join(" | ")} |`;
    });
    const marks: string[] = [];
    for (const c of cells[0]) for (let k = 0; k < (parseInt(c.attributes.colspan ?? "", 10) || 1); k++) marks.push(align(c));
    while (marks.length < width) marks.push("---");
    this.structured = true;
    return [{ text: [written[0], `| ${marks.join(" | ")} |`, ...written.slice(1)].join("\n"), line: false }];
  }
}

function joined(pieces: Piece[]): string {
  let out = "";
  pieces.forEach((p, k) => { out += (k ? (p.line && pieces[k - 1].line ? "\n" : "\n\n") : "") + p.text; });
  return out.replace(/\n{3,}/g, "\n\n").replace(/^\n+|\n+$/g, "");
}

/** The Markdown of what was copied; null when it is only text (its plain text is what to paste then). */
export function markdownOf(html: string): string | null {
  // Code out of an editor is its text: the colours of it mean nothing.
  if (html.length > 4_000_000 || /<(?:div|span)\b[^>]*style="[^"]*white-space:\s*pre\b(?!-line)/i.test(html) && !/<(?:pre|table|h[1-6]|ul|ol)\b/i.test(html)) return null;
  const writer = new Writer(), text = joined(writer.blocks(parse(html).children));
  return writer.structured && text ? text : null;
}
