import { inlineSpans, referenceName, type References } from "./inline.ts";

// What more than one line of a document makes, beside code blocks, tables and formulas: a heading underlined with === or ---,
// code that is indented instead of fenced, and what [words][name] and [^name] stand for. The same as on the Mac
// (MarkdownPassages.swift); both run shared/markdown/passage-cases.json.

/** Lines are counted from 1. */
export interface Underlined { first: number; last: number; level: 1 | 2 }
export interface Indented { first: number; last: number }
/** `[name]: address` or `[^name]: the note`. What it says is at start…end of its line. */
export interface Definition { line: number; kind: "link" | "note"; name: string; start: number; end: number; target: string }
export interface Passages { headings: Underlined[]; indented: Indented[]; definitions: Definition[]; references: References }

const UNDERLINE = /^ {0,3}(={2,}|-{3,})[ \t]*$/;
const INDENT = /^(?: {4}| {0,3}\t)[ \t]*(?=[^ \t])/;
const LINK = /^( {0,3}\[([^[\]^][^[\]]*)\]:[ \t]*)(<[^<>]*>|\S+)(?:[ \t]+(?:"[^"]*"|'[^']*'|\([^()]*\)))?[ \t]*$/;
const NOTE = /^ {0,3}\[\^([^\s[\]^]+)\]:[ \t]*/;
/** "[注]: 见上文" is a sentence: an address has a scheme, a path, an anchor or a dot in it. */
const ADDRESS = /^(?:<.+>|[a-z][a-z0-9+.-]*:\S+|[#/].+|[^\s\u3000-\u303f\uff00-\uffef]*[./][^\s./][^\s\u3000-\u303f\uff00-\uffef]*)$/i;
const CHINESE = /[\u2e80-\u9fff\uf900-\ufaff\uff00-\uffef]/;

export function linkDefinition(line: string): { name: string; start: number; end: number; target: string } | null {
  const m = LINK.exec(line);
  if (!m || !ADDRESS.test(m[3])) return null;
  return { name: referenceName(m[2]), start: m[1].length, end: m[1].length + m[3].length, target: m[3].replace(/^<|>$/g, "") };
}

/** `kind`: what a line is without the lines around it ("block": part of a code block, table or formula; "text": a plain
 *  paragraph's; "other": a list's, a quote's, a heading, a rule). */
export function passages(lines: string[], kind: (n: number) => "block" | "text" | "other"): Passages {
  const headings: Underlined[] = [], indented: Indented[] = [], definitions: Definition[] = [];
  const references: References = { links: new Map(), notes: new Map() };
  const blank = (n: number) => n < 1 || !lines[n - 1].trim();
  // The particulars some programs put at the top, between two ---.
  let n = 1;
  if (lines[0]?.trim() === "---" && /^[\w-]+:/.test(lines[1] ?? "")) {
    let end = 2;
    while (end <= lines.length && !blank(end) && !/^(?:---|\.\.\.)[ \t]*$/.test(lines[end - 1])) end++;
    if (end <= lines.length && !blank(end)) n = end + 1;
  }
  const start = n;
  let inNote = false;
  for (; n <= lines.length; n++) {
    const text = lines[n - 1];
    if (!text.trim()) continue;
    const indent = INDENT.exec(text), open = /^ {0,3}\[/.test(text);
    if (open && kind(n) === "text") {
      const note = NOTE.exec(text), link = note ? null : linkDefinition(text);
      if (note || link) {
        const name = note ? referenceName(note[1]) : link!.name, target = note ? text.slice(note[0].length).trim() : link!.target;
        definitions.push({ line: n, kind: note ? "note" : "link", name, start: note ? note[0].length : link!.start, end: note ? text.length : link!.end, target });
        const known = note ? references.notes : references.links;
        if (!known.has(name)) known.set(name, target);
        inNote = !!note;
        continue;
      }
    }
    if (indent) {
      // Further paragraphs of a note are indented too; so is the first line of a Chinese paragraph.
      if (inNote) continue;
      const last = indented[indented.length - 1];
      let above = n - 1;
      while (above >= start && blank(above)) above--;
      const goes = !!last && last.last === above;
      if ((goes || above < start || above < n - 1) && !CHINESE.test(text[indent[0].length]) && kind(n) === "text") {
        if (goes) last.last = n; else indented.push({ first: n, last: n });
      }
      continue;
    }
    inNote = false;
    const line = UNDERLINE.exec(text);
    if (!line || n - 1 < start || blank(n - 1) || kind(n) === "block" || kind(n - 1) !== "text") continue;
    // Under one line of text; below several, --- is a rule.
    const taken = (k: number) => headings[headings.length - 1]?.last === k || indented[indented.length - 1]?.last === k || definitions[definitions.length - 1]?.line === k;
    if (taken(n - 1)) continue;
    if (n - 2 < start || blank(n - 2) || taken(n - 2) || kind(n - 2) !== "text") headings.push({ first: n - 1, last: n, level: line[1][0] === "=" ? 1 : 2 });
  }
  return { headings, indented, definitions, references };
}

/** A line that is a picture and nothing else: `![words](address)`, `![words][name]` or `<img src="…" width="…">`. */
export interface Picture { target: string; words: string; width?: number }

/** `line`: without the symbols at its start. */
export function pictureOf(line: string, references?: References): Picture | null {
  const text = line.trim();
  if (text.startsWith("![")) {
    const span = inlineSpans(text, references)[0];
    if (span?.kind !== "image" || span.from !== 0 || span.to !== text.length || !span.target) return null;
    const words = text.slice(span.innerFrom, span.innerTo);
    return { target: span.target, words: words === span.target ? "" : words };
  }
  const tag = /^<img\b((?:[^>"']|"[^"]*"|'[^']*')*)>$/i.exec(text);
  if (!tag) return null;
  const value = (name: string) => { const m = new RegExp(`(?:^|\\s)${name}\\s*=\\s*(?:"([^"]*)"|'([^']*)'|([^\\s"'/>]+))`, "i").exec(tag[1]); return m ? m[1] ?? m[2] ?? m[3] ?? "" : ""; };
  const target = value("src"), width = parseInt(value("width"), 10);
  return target ? { target, words: value("alt"), ...(width > 0 ? { width } : {}) } : null;
}
