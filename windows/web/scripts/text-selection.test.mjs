// What a drag on a page selects (public/reader/text-selection.mjs): the samples in shared/text-selection, which macOS checks
// as well (SelectionLayoutTests.swift), and small pages made here for what they do not have.
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import {
  compare, flowing, glyphsOf, layOutText, pageText, placeAt, placeBeside, quadsOf, rangeBetween, textOf, textUnder, unitAt, wholePage, wholeText,
} from "../public/reader/text-selection.mjs";

/** The letters of a sample's runs, or of { text, x, y, size, step } made here (`step`: the width of a letter in ems). */
function lettersOf(runs) {
  return runs.flatMap((run) => {
    const { size = 10, step = 0.5, dir = 1 } = run, letters = [];
    let space = false, at = 0;
    for (const c of run.text) {
      const mark = /\p{M}/u.test(c) && letters.length;
      if (c === " ") space = true;
      else if (mark) letters.at(-1).text += c;
      else {
        const i = letters.length;
        letters.push({ text: c, space, x: run.x + (run.at?.[i] ?? at), y: run.y + (run.tilt ?? 0) * at, dx: run.wide?.[i] ?? step * size * dir, dy: (run.tilt ?? 0) * step * size, size, hangs: !!run.hangs, loose: !!run.loose });
        space = false;
      }
      if (!mark) at += step * size;
    }
    return letters;
  });
}
const layOut = (...runs) => layOutText(lettersOf(runs));

/** A drag from one point to another, in page space. */
function drag(layout, [x0, y0], [x1, y1], unit = "char") {
  const anchor = placeAt(layout, x0, y0), focus = placeAt(layout, x1, y1, { anchor });
  if (unit === "char") return rangeBetween(anchor, focus);
  const a = unitAt(layout, anchor, unit), b = unitAt(layout, focus, unit);
  return { start: compare(a.start, b.start) <= 0 ? a.start : b.start, end: compare(a.end, b.end) >= 0 ? a.end : b.end };
}
const rowTexts = (layout) => layout.rows.map((row, i) => textOf(layout, { start: { row: i, index: 0 }, end: { row: i, index: row.glyphs.length } }));

for (const name of ["two-columns", "chinese"]) {
  const sample = JSON.parse(readFileSync(new URL(`../../../shared/text-selection/${name}.json`, import.meta.url), "utf8"));
  const layout = layOutText(lettersOf(sample.runs));
  for (const { name: title, from, to, unit, text, boxes } of sample.cases) {
    test(`${name}: ${title}`, () => {
      const range = drag(layout, [from[0], sample.height - from[1]], [to[0], sample.height - to[1]], unit);
      assert.equal(textOf(layout, range), text);
      const quads = quadsOf(layout, range);
      assert.equal(quads.length, boxes.length);
      quads.forEach((q, i) => [q[0], sample.height - q[1], q[2], sample.height - q[7]].forEach((v, k) => assert.ok(Math.abs(v - boxes[i][k]) < 0.2, `line ${i}: ${v} for ${boxes[i][k]}`)));
    });
  }
  test(`${name}: every letter of the page is in exactly one line`, () => {
    assert.equal(layout.rows.reduce((sum, row) => sum + row.glyphs.length, 0), lettersOf(sample.runs).length);
    assert.equal(new Set(layout.rows.flatMap((row) => row.glyphs)).size, lettersOf(sample.runs).length);
  });
  test(`${name}: the lines of a paragraph meet: no hole and no overlap between their boxes`, () => {
    const quads = quadsOf(layout, wholePage(layout));
    assert.ok(quads.length > 40);
    for (const q of quads) for (const p of quads) {
      if (p === q || Math.min(p[2], q[2]) - Math.max(p[0], q[0]) < 100) continue;
      const over = Math.min(p[1], q[1]) - Math.max(p[7], q[7]);
      assert.ok(over < 0.01 || over > 10, `two lines share ${over} points`);
    }
  });
}

const line = (y, text, more = {}) => ({ text, x: 50, y, ...more });

test("the order the page was drawn in does not matter", () => {
  const runs = [line(700, "first line of text"), line(688, "second line of text"), line(676, "third line of text")];
  assert.deepEqual(rowTexts(layOut(runs[2], runs[0], runs[1])), runs.map((r) => r.text));
});

test("the numbers of a manuscript's lines are not part of what is selected, but can be selected themselves", () => {
  const text = Array.from({ length: 12 }, (_, i) => line(700 - 12 * i, `line ${"abcdefghijkl"[i]} of the manuscript`));
  const numbers = text.map((run, i) => ({ text: `${i + 1}`, x: 20, y: run.y, size: 7 }));
  const layout = layOut(...text.flatMap((run, i) => [numbers[i], run]));
  assert.equal(textOf(layout, drag(layout, [40, 703], [400, 678])), "line a of the manuscript\nline b of the manuscript\nline c of the manuscript");
  assert.equal(textOf(layout, drag(layout, [19, 703], [30, 691])), "1\n2");
});

test("a scan a little askew keeps its lines apart", () => {
  const tilt = 0.012, lines = Array.from({ length: 6 }, (_, i) => line(700 - 12 * i, `a rather long line number ${"abcdef"[i]} that goes on and on until the other side of the page is near`, { tilt }));
  const layout = layOut(...lines);
  assert.deepEqual(rowTexts(layout), lines.map((l) => l.text));
  const range = drag(layout, [52, 691], [548, 691 + 498 * tilt]);
  assert.equal(textOf(layout, range), lines[1].text);
});

test("the lines of a scan set alike are selected alike, however high each came out", () => {
  const sizes = [16.1, 13.8, 13.9, 15, 15, 16.5], steps = [0, 34, 58, 83, 106, 130];
  const latin = sizes.map((size, i) => line(700 - steps[i], i ? `these are the words of line ${"abcdef"[i]} of a page that was scanned` : "the title that stands over all of the page", { size, step: (i ? 6 : 8.6) / size }));
  const chinese = [21.9, 18.5, 17.4, 16.1].map((size, i) => line(500 - [0, 31, 55, 78][i], "近年来深度学习方法在图像识别", { size, step: (i ? 14 : 20) / size }));
  const layout = layOut(...[...latin, ...chinese].map((run) => ({ ...run, loose: true })));
  const near = (a, b) => assert.ok(Math.abs(a - b) < 0.01, `${a} ${b}`);
  const boxes = layout.rows.map((row) => ({ size: row.s, above: row.v + row.above, below: row.v + row.below }));
  for (const [first, last, size] of [[1, 5, 15], [7, 9, 14]]) for (let i = first; i <= last; i++) {
    near(boxes[i].size, size);
    if (i > first) assert.equal(boxes[i].above < boxes[i - 1].below, boxes[first + 1].above < boxes[first].below);
  }
  near(boxes[6].size, 20);
});

test("Arabic is read from right to left, with the numbers in it from left to right", () => {
  const drawn = [..."مرحبا 2026 سلام"].reverse().join("").replace("6202", "2026");
  const layout = layOut(line(700, drawn));
  assert.equal(textOf(layout, wholePage(layout)), "مرحبا 2026 سلام");
  const right = 50 + 15 * 5;
  assert.equal(textOf(layout, drag(layout, [right + 5, 703], [right - 24, 703])), "مرحبا");
});

test("pdf.js's text becomes glyphs where they stand: ligatures, accents, spaces, letters set downwards", () => {
  const item = (at, more = {}) => ({ str: at.filter((_, i) => i % 5 === 0).join(""), at, transform: [10, 0, 0, 10, at[1], at[2]], dir: "ltr", fontName: "f", ...more });
  const content = { styles: { f: { name: "ABCDEF+CMR10" }, x: { name: "ABCDEF+CMEX10" }, o: { name: "GlyphLessFont" } }, items: [
    item(["a", 100, 700, 105, 700, "i", 105, 700, 107.5, 700, " ", 0, 0, 0, 0, "b", 111.5, 700, 116.5, 700]), { str: " ", transform: [10, 0, 0, 10, 116.5, 700] },
    item(["\uFB03", 130, 700, 139, 700, "x", 139, 700, 144, 700, "\u0301", 144, 700, 144, 700]), item(["\u2211", 150, 710, 160, 710], { fontName: "x" }), item(["w", 170, 700, 175, 700], { fontName: "o" })] };
  const glyphs = glyphsOf(content);
  assert.deepEqual(glyphs.map((g) => [g.text, g.x, g.dx, g.space, g.hangs, g.loose]), [["a", 100, 5, false, false, false], ["i", 105, 2.5, false, false, false], ["b", 111.5, 5, true, false, false],
    ["\uFB03", 130, 9, true, false, false], ["x\u0301", 139, 5, false, false, false], ["\u2211", 150, 10, false, true, false], ["w", 170, 5, false, false, true]]);
  const [down] = glyphsOf({ styles: {}, items: [item(["\u5B57", 200, 500, 200, 490], { dir: "ttb" })] });
  assert.deepEqual([down.x, down.y, down.dx, down.dy], [197, 500, 0, -10]);
});

test("from page to page: the text without its page number and running head", () => {
  const page = (n) => layOut(line(760, `A running head ${n}`), line(700, `the text of page ${"xyz"[n]}`), line(688, "goes on here"), { text: `${n}`, x: 300, y: 30 });
  const pages = [page(1), page(2)];
  assert.equal(textOf(pages[1], wholeText(pages[1], null, [pages[0]])), "the text of page z\ngoes on here");
  const head = placeAt(pages[1], 60, 763);
  assert.equal(textOf(pages[1], wholeText(pages[1], head, [pages[0]])).split("\n")[0], "A running head 2");
});

test("the words under a highlight: only what is marked of each line, also of two lines beside each other", () => {
  const words = ["a seg-", "mentation of all", "the images that", "are shown there", "and those that", "are not shown"];
  const layout = layOut(...words.map((text, i) => line(700 - 12 * i, text)), ...words.map((_, i) => ({ text: "another column", x: 300, y: 700 - 12 * i })));
  const from = drag(layout, [59, 703], [94.8, 691]);
  assert.equal(textOf(layout, from), "seg-\nmentation");
  assert.equal(textUnder(layout, quadsOf(layout, from, true).flat()), "seg-\nmentation");
  assert.equal(flowing(textUnder(layout, quadsOf(layout, from, true).flat())), "segmentation");
  // Higher boxes, as other programs make them, still take nothing of the lines around.
  assert.equal(textUnder(layout, [50, 712, 80, 712, 50, 696, 80, 696]), "a seg-");
  assert.equal(textUnder(layout, []), "");
});

test("copied words are one paragraph: broken words joined, Chinese without spaces between its lines", () => {
  assert.equal(flowing("a seg-\nmentation of\nimages "), "a segmentation of images");
  assert.equal(flowing("医学图\n像的 U-Net\n分割"), "医学图像的 U-Net 分割");
});

test("words are found again by their place in the page's text", () => {
  const layout = layOut(line(700, "one two three"), line(688, "four five six"));
  const { text, rangeOf } = pageText(layout), start = text.indexOf("three");
  assert.equal(textOf(layout, rangeOf(start, text.indexOf(" five"))), "three\nfour");
});

test("Shift and the arrow keys go letter by letter and line by line, to the end of the page", () => {
  const layout = layOut(line(700, "abc"), line(688, "defgh"));
  let place = { row: 0, index: 2 };
  place = placeBeside(layout, place, "right");
  assert.deepEqual(place, { row: 0, index: 3 });
  assert.deepEqual(placeBeside(layout, place, "right"), { row: 1, index: 0 });
  assert.deepEqual(placeBeside(layout, place, "down"), { row: 1, index: 3 });
  assert.equal(placeBeside(layout, place, "up"), null);
});
