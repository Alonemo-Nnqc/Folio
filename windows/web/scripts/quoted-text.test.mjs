// The words under a highlight in the reader's list (public/reader/viewer.js `quotedText`): only what is marked on each
// line, a word broken at a line's end joined again, as the Mac's AnnotationEditor.text (#43).
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const source = readFileSync(new URL("../public/reader/viewer.js", import.meta.url), "utf8");
// A checkout on Windows may have CRLF line ends.
const body = source.match(/function quotedText\(content, annotation\) \{[\s\S]*?\r?\n\}\r?\n/)[0];
const quotedText = new Function(`${body}; return quotedText;`)();

// Two lines of 10 characters each, 100 points wide (10 points a character), the first at y 700, the second at y 680.
const content = { items: [
  { str: "abcdefghi-", transform: [1, 0, 0, 1, 0, 700], width: 100, height: 10 },
  { str: "jklmnopqrs", transform: [1, 0, 0, 1, 0, 680], width: 100, height: 10 },
] };
// pdf.js gives quad points as x,y of the four corners (upper left, upper right, lower left, lower right).
const quad = (left, right, bottom, top) => [left, top, right, top, left, bottom, right, bottom];

test("a highlight over two lines keeps only what is marked on each", () => {
  // From the 7th character of the first line to the 4th of the second.
  const text = quotedText(content, { quadPoints: [...quad(60, 100, 698, 712), ...quad(0, 40, 678, 692)] });
  assert.equal(text, "ghijklm");
});

test("a word broken at the end of a line is joined again; other line breaks become spaces", () => {
  assert.equal(quotedText(content, { quadPoints: [...quad(0, 100, 698, 712), ...quad(0, 100, 678, 692)] }), "abcdefghijklmnopqrs");
  const plain = { items: [{ ...content.items[0], str: "abcdefghij" }, content.items[1]] };
  assert.equal(quotedText(plain, { quadPoints: [...quad(50, 100, 698, 712), ...quad(0, 30, 678, 692)] }), "fghij jkl");
});

test("nothing under a highlight without quads", () => {
  assert.equal(quotedText(content, { quadPoints: null }), "");
});
