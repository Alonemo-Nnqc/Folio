import { EditorSelection } from "@codemirror/state";
import type { EditorView } from "@codemirror/view";
import { call } from "../rpc";
import { markdownOf } from "./html";
import { codeAt, infoAt, isEmpty, structureOf, tableAt } from "./lines";
import { md } from "./prefs";

// What comes into a document other than by typing: pictures (kept in the library's Images folder), footnotes, and what is
// pasted from pages and other programs, as on the Mac (MarkdownInsertion.swift).

const TYPES: Record<string, string> = { "image/png": "png", "image/jpeg": "jpg", "image/gif": "gif", "image/webp": "webp", "image/svg+xml": "svg", "image/bmp": "bmp", "image/avif": "avif" };

/** Text at the selection, on lines of its own when it is more than words in a line. */
export function insertMarkdown(view: EditorView, text: string, alone = /\n|^(?:#{1,6} |[-*+] |\d+\. |> |\||```|---$|\$\$|!\[)/.test(text), event = "input.paste") {
  const { state } = view, { from, to } = state.selection.main, line = infoAt(state.doc, from), end = state.doc.lineAt(to);
  let insert = text, before = 0;
  if (alone) {
    const above = line.from > 0 ? state.doc.lineAt(line.from - 1).text.trim() : "", below = end.to < state.doc.length ? state.doc.lineAt(end.to + 1).text.trim() : "";
    const lead = from > line.textStart ? "\n\n" : above && isEmpty(line) && line.textStart === line.from ? "\n" : "", tail = to < end.to ? "\n\n" : below ? "\n" : "";
    before = lead.length;
    insert = lead + text + tail;
  }
  view.dispatch({ changes: { from, to, insert }, selection: EditorSelection.cursor(from + before + text.length), scrollIntoView: true, userEvent: event });
  view.focus();
}

/** A footnote at the caret: its number, and its line at the end of the document, where the caret goes. */
export function insertNote(view: EditorView) {
  const { state } = view, at = state.selection.main.head, { definitions } = structureOf(state), text = state.doc.toString();
  const used = new Set([...text.matchAll(/\[\^(\d+)\]/g)].map((m) => Number(m[1])));
  let number = 1;
  while (used.has(number)) number++;
  const last = state.doc.line(state.doc.lines), afterNote = definitions.some((d) => d.kind === "note" && d.line === state.doc.lines);
  const end = text.replace(/\s+$/, "").length, lead = last.length === 0 && definitions.some((d) => d.kind === "note" && state.doc.line(d.line).to === end) || afterNote ? "\n" : "\n\n";
  const mark = `[^${number}]`, note = `${lead}[^${number}]: `, from = Math.max(end, at);
  view.dispatch({ changes: [{ from: at, insert: mark }, { from, to: state.doc.length, insert: note }], selection: EditorSelection.cursor(from + mark.length + note.length), scrollIntoView: true, userEvent: "input" });
  view.focus();
}

/** Where a footnote is explained, or first named. */
export function goToNote(view: EditorView, name: string, back: boolean) {
  const { doc } = view.state, { definitions } = structureOf(view.state);
  const note = definitions.find((d) => d.kind === "note" && d.name === name);
  if (!note) return;
  let at = doc.line(note.line).from + note.end;
  if (back) {
    const m = [...doc.toString().matchAll(/\[\^([^\s[\]^]+)\](?!:)/g)].find((x) => x[1].toLowerCase() === name);
    if (!m) return;
    at = m.index + m[0].length;
  }
  view.focus();
  view.dispatch({ selection: EditorSelection.cursor(at), scrollIntoView: true, userEvent: "select" });
}

// MARK: Pictures

const insertPictures = (view: EditorView, addresses: string[]) => { if (addresses.length) insertMarkdown(view, addresses.map((a) => `![](${a})`).join("\n\n"), true, "input"); };

export async function pickPicture(view: EditorView) {
  insertPictures(view, await call<string[]>("markdown.pickPictures") ?? []);
}

async function keep(files: File[]): Promise<string[]> {
  const out: string[] = [];
  for (const file of files) {
    const bytes = new Uint8Array(await file.arrayBuffer());
    let text = "";
    for (let k = 0; k < bytes.length; k += 0x8000) text += String.fromCharCode(...bytes.subarray(k, k + 0x8000));
    out.push(await call<string>("markdown.savePicture", { data: btoa(text), type: TYPES[file.type] }));
  }
  return out;
}

// MARK: Pasting

/** What is copied from a page stays what it is, a picture comes in as one; Ctrl+Shift+V pastes the text alone. */
export function pasteRich(e: ClipboardEvent, view: EditorView): boolean {
  const data = e.clipboardData, { state } = view, at = state.selection.main.from;
  if (!data || state.readOnly || codeAt(state, at) || tableAt(state, at)) return false;
  const html = data.getData("text/html"), plain = data.getData("text/plain");
  if (html && plain.trim() && md("markdownPastesFormats")) {
    const text = markdownOf(html);
    if (text) { e.preventDefault(); insertMarkdown(view, text); return true; }
  }
  // Excel and Word bring a picture of the text along.
  const pictures = plain.trim() ? [] : [...data.files].filter((f) => TYPES[f.type]);
  if (!pictures.length) return false;
  e.preventDefault();
  keep(pictures).then((addresses) => insertPictures(view, addresses));
  return true;
}
