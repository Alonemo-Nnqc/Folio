// What stands inside a line of a note: code, formulas, links, emphasis. One set of rules for the editor and the cells of
// its tables, the same as on the Mac (MarkdownInline.swift); both run shared/markdown/inline-cases.json.
//
// CommonMark, except where its rules read Chinese or papers wrongly: **注意：**后面 is bold though no space follows, [3] is
// a citation and no link, an address ends at Chinese punctuation, 2**3 and x==1 are no emphasis.

export type InlineKind = "footnote" | "break" | "code" | "math" | "escape" | "link" | "image" | "url" | "boldItalic" | "bold" | "italic" | "strike" | "mark" | "sub" | "sup" | "underline" | "key";

/** `from`…`innerFrom` and `innerTo`…`to` are symbols, shown only while the caret is at them; between them is what they mark. */
export interface InlineSpan { kind: InlineKind; from: number; to: number; innerFrom: number; innerTo: number; target?: string }

/** What a document says elsewhere that a line can name: the addresses of `[words][name]`, the notes of `[^name]`. */
export interface References { links: Map<string, string>; notes: Map<string, string> }
/** Names are the same whatever their case and spaces. */
export const referenceName = (name: string) => name.trim().replace(/\s+/g, " ").toLowerCase();

// Punctuation that ends something is never the start of emphasis right after a word (作者*，单位*), nor the other way round.
const CLOSING = "，。、；：！？）》」』】〉…,.;:!?)\\]}”’", OPENING = "（《「『【〈(\\[{“‘";
const emphasis = (star: "*" | "**") => {
  // Next to two stars there may be one more: that of the italics it holds (**粗*斜***).
  const [s, inner, next, last] = star === "*" ? ["\\*", "[^*]", "(?=[^\\s*])", "(?<=[^\\s*])"] : ["\\*\\*", ".", "(?=\\*?[^\\s*])", "(?<=[^\\s*]\\*?)"];
  return new RegExp(`(?<!\\*)(?:(?<![\\p{L}\\p{N}])${s}|(?<!\\p{N})${s}(?![${CLOSING}])|${s}(?![\\p{N}${CLOSING}]))${next}(${inner}+?)${last}(?:${s}(?![\\p{L}\\p{N}*])|(?<![${OPENING}])${s}(?!\\*))`, "gu");
};

const CODE = /(?<!`)(`+)(?!`)(.+?)(?<!`)\1(?!`)/g;
const MATH = /(?<![\\$])(\$\$?)(?=[^\s$])((?:\\.|[^$\\])+?)(?<=\S)\1(?![$\d])|\\\((?=\S)(.+?)\\\)/g;
const ESCAPE = /\\([!-/:-@[-`{-~])/g;
const LINK = /(!?\[)((?:\[[^[\]]*\]|[^[\]])*)\]\([ \t]*(<[^<>]*>|(?:\([^\s()]*\)|[^\s()])*)(?:[ \t]+(?:"[^"]*"|'[^']*'))?[ \t]*\)/g;
const URL = /(<)?(https?:\/\/[^\s<>"'`|“”‘’，。、；：！？（）《》「」『』【】…\uFFFC]+)(>)?/g;
const FOOTNOTE = /\[\^([^\s[\]^]+)\]/g;
const REFERENCE = /(!?\[)((?:\[[^[\]]*\]|[^[\]])+)\](?:\[([^[\]]*)\])?/g;
const HTML = /<(sub|sup|u|kbd|mark)>([^<>]+?)<\/\1>/gi;
const EMPHASIS: [InlineKind, number, RegExp][] = [
  ["boldItalic", 3, /(?<!\*)\*\*\*(?=[^\s*])(.+?)(?<=[^\s*])\*\*\*(?!\*)/g],
  ["bold", 2, emphasis("**")],
  ["bold", 2, /(?<![\p{L}\p{N}_])__(?=[^\s_])(.+?)(?<=[^\s_])__(?![\p{L}\p{N}_])/gu],
  ["italic", 1, emphasis("*")],
  ["italic", 1, /(?<![\p{L}\p{N}_])_(?=[^\s_])(.+?)(?<=[^\s_])_(?![\p{L}\p{N}_])/gu],
  ["strike", 2, /(?<!~)~~(?=[^\s~])(.+?)(?<=[^\s~])~~(?!~)/g],
  ["mark", 2, /(?<!=)(?:(?<![A-Za-z0-9_])==|==(?![A-Za-z0-9]))(?=[^\s=])(.+?)(?<=[^\s=])==(?!=)/g],
];
const TAGS: Record<string, InlineKind> = { sub: "sub", sup: "sup", u: "underline", kbd: "key", mark: "mark" };

/** An address without the punctuation of the sentence it stands in. */
function trimmed(url: string) {
  for (;;) {
    const last = url[url.length - 1], count = (c: string) => url.split(c).length;
    if (/[.,;:!?*_~]/.test(last) || url.endsWith("==") || (last === ")" && count(")") > count("(")) || (last === "]" && count("]") > count("["))) url = url.slice(0, url.endsWith("==") ? -2 : -1);
    else return url;
  }
}

/** The spans of one line (without its symbols at the start: "- ", "> "). `references`: what the document defines; without
 *  a definition [3] and [^1] stay as they are. `breaks`: a line follows, so a "\" at the end is a line break. */
export function inlineSpans(line: string, references?: References, breaks = false): InlineSpan[] {
  const spans: InlineSpan[] = [];
  // What is settled is taken out of what the rules after it look at.
  let text = line;
  const take = (from: number, to: number) => { text = text.slice(0, from) + "\uFFFC".repeat(to - from) + text.slice(to); };
  const add = (kind: InlineKind, from: number, to: number, before: number, after: number, target?: string) => {
    spans.push({ kind, from, to, innerFrom: from + before, innerTo: to - after, ...(target != null ? { target } : {}) });
  };
  if (/[*_~=`[<$\\]|:\/\//.test(line) === false) return spans;

  for (const m of line.matchAll(CODE)) { add("code", m.index, m.index + m[0].length, m[1].length, m[1].length); take(m.index, m.index + m[0].length); }
  MATH.lastIndex = 0;
  for (let m = MATH.exec(text); m; m = MATH.exec(text)) {
    const tex = m[2] ?? m[3], marks = m[1]?.length ?? 2;
    // 价格 $5，另外 $x$: Chinese between two dollars is a sentence, not a formula.
    if (/[\u3000-\u9fff\uff00-\uffef\uFFFC]/.test(tex) && !tex.includes("\\")) { MATH.lastIndex = m.index + marks; continue; }
    add("math", m.index, m.index + m[0].length, marks, marks);
    take(m.index, m.index + m[0].length);
  }
  for (const m of text.matchAll(ESCAPE)) { add("escape", m.index, m.index + 2, 1, 0); take(m.index, m.index + 2); }
  if (breaks && text.endsWith("\\") && text.trim().length > 1) { add("break", text.length - 1, text.length, 1, 0); take(text.length - 1, text.length); }
  if (references?.notes.size) for (const m of text.matchAll(FOOTNOTE)) {
    const name = referenceName(m[1]);
    if (!references.notes.has(name)) continue;
    add("footnote", m.index, m.index + m[0].length, 2, 1, name);
    take(m.index, m.index + m[0].length);
  }
  const links: InlineSpan[] = [];
  for (const m of text.matchAll(LINK)) {
    const image = m[1].length === 2, from = m.index, to = from + m[0].length, label = from + m[1].length, labelEnd = label + m[2].length;
    const start = text.indexOf("(", labelEnd) + 1, at = line.slice(start).search(/[^ \t]/) + start;
    const target = line.slice(at, at + m[3].length).replace(/^<|>$/g, "").replace(ESCAPE, "$1");
    // Without words there is nothing to show but the address.
    if (!m[2].trim()) {
      if (!m[3]) continue;
      add(image ? "image" : "link", from, to, at - from, to - at - m[3].length, target);
      take(from, to);
    } else {
      add(image ? "image" : "link", from, to, label - from, to - labelEnd, target);
      take(from, label);
      take(labelEnd, to);
    }
    links.push(spans[spans.length - 1]);
  }
  if (references?.links.size) for (const m of text.matchAll(REFERENCE)) {
    const from = m.index, to = from + m[0].length, label = from + m[1].length, labelEnd = label + m[2].length, image = m[1].length === 2;
    const words = line.slice(label, labelEnd), target = references.links.get(referenceName(m[3]?.trim() ? line.slice(labelEnd + 2, to - 1) : words));
    if (target == null) continue;
    // [3] on its own is a citation, and keeps its brackets.
    if (m[3] == null && !image && /^[\d\s,，、–-]+$/.test(words)) add("link", from, to, 0, 0, target);
    else { add(image ? "image" : "link", from, to, m[1].length, to - labelEnd, target); take(from, label); take(labelEnd, to); }
    links.push(spans[spans.length - 1]);
  }
  for (const m of text.matchAll(URL)) {
    if (links.some((l) => m.index >= l.from && m.index < l.to)) continue;
    const angled = m[1] && m[3], url = angled ? m[2] : trimmed(m[2]), from = m.index + (m[1] && !angled ? 1 : 0), to = from + url.length + (angled ? 2 : 0);
    add("url", from, to, angled ? 1 : 0, angled ? 1 : 0, url);
    take(from, to);
  }
  for (const m of text.matchAll(HTML)) {
    const from = m.index, to = from + m[0].length, before = m[1].length + 2, after = m[1].length + 3;
    add(TAGS[m[1].toLowerCase()], from, to, before, after);
    take(from, from + before);
    take(to - after, to);
  }
  for (const [kind, marks, pattern] of EMPHASIS) {
    for (const m of text.matchAll(pattern)) {
      const from = m.index, to = from + m[0].length;
      add(kind, from, to, marks, marks);
      take(from, from + marks);
      take(to - marks, to);
    }
  }
  return spans.sort((a, b) => a.from - b.from || b.to - a.to);
}

/** The line as it reads, without its symbols (a heading in the outline). */
export function plainInline(line: string, references?: References): string {
  const hidden = inlineSpans(line, references).flatMap((s) => (s.kind === "footnote" ? [[s.from, s.to]] : [[s.from, s.innerFrom], [s.innerTo, s.to]])).sort((a, b) => a[0] - b[0]);
  let out = "", at = 0;
  for (const [from, to] of hidden) { if (from > at) out += line.slice(at, from); at = Math.max(at, to); }
  return (out + line.slice(at)).trim();
}
