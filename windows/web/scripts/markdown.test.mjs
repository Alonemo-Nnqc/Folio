import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { inlineSpans, plainInline } from "../src/notes/inline.ts";
import { markdownOf } from "../src/notes/html.ts";
import { merged } from "../src/notes/merge.ts";
import { passages, pictureOf } from "../src/notes/passages.ts";

// The same cases as the Mac app's (MarkdownInlineTests.swift).
const cases = (name) => JSON.parse(readFileSync(new URL(`../../../shared/markdown/${name}.json`, import.meta.url), "utf8"));

test("a line of a note reads as on the Mac", () => {
  for (const { line, plain, spans, links = {}, notes = [], breaks = false } of cases("inline-cases")) {
    const references = { links: new Map(Object.entries(links)), notes: new Map(notes.map((n) => [n, ""])) };
    assert.deepEqual(inlineSpans(line, references, breaks).map((s) => [s.kind, s.from, s.innerFrom, s.innerTo, s.to, ...(s.target != null ? [s.target] : [])]), spans, line);
    assert.equal(plainInline(line, references), plain);
  }
});

test("what an agent wrote meanwhile and what is being written are both kept", () => {
  for (const one of cases("merge-cases")) assert.equal(merged(one.base, one.mine, one.theirs), one.merged, JSON.stringify(one));
});

test("headings underlined, code indented, notes and names defined", () => {
  for (const one of cases("passage-cases")) {
    const p = passages(one.lines, (n) => (one.block?.includes(n) ? "block" : one.other?.includes(n) ? "other" : "text"));
    assert.deepEqual(p.headings.map((h) => [h.first, h.last, h.level]), one.headings, one.name);
    assert.deepEqual(p.indented.map((h) => [h.first, h.last]), one.indented, one.name);
    assert.deepEqual(p.definitions.map((d) => [d.line, d.kind, d.name, d.start, d.end, d.target]), one.definitions, one.name);
    assert.deepEqual([Object.fromEntries(p.references.links), Object.fromEntries(p.references.notes)], [one.links, one.notes], one.name);
  }
});

test("what is copied from a page becomes Markdown", () => {
  for (const { html, markdown } of cases("html-cases")) assert.equal(markdownOf(html), markdown, html);
});

test("a picture on a line of its own", () => {
  assert.deepEqual(pictureOf(" ![图 1](../Images/a.png) "), { target: "../Images/a.png", words: "图 1" });
  assert.deepEqual(pictureOf("![](a.png)"), { target: "a.png", words: "" });
  assert.deepEqual(pictureOf(`<img src="a b.png" width="320" alt='图'>`), { target: "a b.png", words: "图", width: 320 });
  assert.equal(pictureOf("![a](b.png) 后文"), null);
});
