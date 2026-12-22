// A streamed answer appears at a steady pace instead of in the bursts the agent sends: the transcript shows a growing
// prefix of the text and catches up smoothly — slowly when little is waiting, fast when much is.
import type { Block, Message } from "./types";

/** Characters a message's text blocks hold, in order. */
export function textLength(message: Message): number {
  let total = 0;
  for (const block of message.blocks) if (block.type === "text") total += block.text.length;
  return total;
}

/** How many more characters to show after `elapsed` seconds with `backlog` waiting. */
export function revealStep(backlog: number, elapsed: number): number {
  if (backlog <= 0) return 0;
  // At least about 70 characters a second (a calm trickle), and a fifth of a second to show any backlog.
  const rate = Math.max(70, backlog * 5);
  return Math.min(backlog, Math.max(1, Math.round(rate * Math.min(elapsed, 0.25))));
}

/** The message as far as `shown` characters of its text: later blocks wait for the text before them. `streaming` stays
 *  on while text is still to come, so the footer and actions appear only at the very end. */
export function revealed(message: Message, shown: number): Message {
  let budget = shown;
  const blocks: Block[] = [];
  for (const block of message.blocks) {
    if (block.type !== "text") { blocks.push(block); continue; }
    if (budget >= block.text.length) {
      blocks.push(block);
      budget -= block.text.length;
      continue;
    }
    blocks.push({ type: "text", text: cleanCut(block.text, budget) });
    return { ...message, blocks, streaming: true };
  }
  return message;
}

/** Where to cut `text` near `at` so that half-written Markdown does not flash: a citation, inline math, bold or code
 *  span is shown whole once it is complete, and not at all before. */
export function cleanCut(text: string, at: number): string {
  let cut = at;
  // Inside a code block everything is shown as it comes: "$$" or "[" there mean nothing.
  if ((text.slice(0, cut).match(/^[ \t]*(?:```|~~~)/gm) ?? []).length % 2 === 1) return text.slice(0, cut);
  const paragraphStart = text.lastIndexOf("\n\n", cut - 1) + 1;
  const head = text.slice(paragraphStart, cut);

  // A citation being written: "[p.3 "…" — wait for its "]".
  const open = head.lastIndexOf("[");
  if (open >= 0 && head.indexOf("]", open) < 0 && /^\[(?:P\d*\s*)?(?:p|pp|page)?\.?\s?\d*/i.test(head.slice(open))) {
    const close = text.indexOf("]", cut);
    const start = paragraphStart + open;
    cut = close >= 0 && close - start < 400 ? close + 1 : start;
  }
  // Display math ("$$" an odd number of times, "\\[" without its "\\]") and "\\(…": waited for, but not for ever — one
  // that never ends would hold back the rest of the answer.
  const before = text.slice(0, cut);
  for (const [opening, closing, longest] of [["$$", "$$", 1200], ["\\[", "\\]", 1200], ["\\(", "\\)", 300]] as const) {
    const start = before.lastIndexOf(opening);
    if (start < 0 || (opening === closing ? before.split(opening).length % 2 === 1 : before.indexOf(closing, start) >= 0)) continue;
    const close = text.indexOf(closing, Math.max(cut, start + 2));
    if (close >= 0 && close - start < longest) return text.slice(0, close + 2);
    if (cut - start < longest) return text.slice(0, start);
  }
  // Inline math, bold and code spans in the current paragraph.
  for (const mark of ["`", "**", "$"]) {
    const paragraph = text.slice(paragraphStart, cut).replace(/\$\$/g, "");
    const count = mark === "$" ? (paragraph.match(/(?<!\\)\$/g) ?? []).length : paragraph.split(mark).length - 1;
    if (count % 2 === 0) continue;
    const start = text.lastIndexOf(mark, cut - 1);
    const close = text.indexOf(mark, cut);
    if (close >= 0 && close - start < 300 && !text.slice(cut, close).includes("\n\n")) cut = close + mark.length;
    else if (cut - start < 300) cut = start;
  }
  return text.slice(0, Math.max(0, cut));
}
