import test from "node:test";
import assert from "node:assert/strict";
import { nearbyTextCaret, selectionRows } from "../public/reader/text-selection.mjs";

const run = (left, top, right, bottom, vertical = false) => ({ left, top, right, bottom, vertical });
const box = ({ left, top, right, bottom }) => [left, top, right, bottom];

test("a math row keeps the full height of the integral, scripts and partly selected final word", () => {
  // Rounded from PDF.js's text rectangles in the WebView2 reproduction, not a uniform-font mock.
  const formula = [run(348, 298, 537, 340), run(551, 285, 608, 343), run(579, 281, 598, 300),
    run(570, 336, 580, 353), run(610, 294, 627, 341), run(627, 296, 654, 340), run(655, 296, 665, 314),
    run(674, 302, 710, 338), run(719, 296, 746, 340), run(740, 334, 745, 350), run(752, 294, 769, 341),
    run(779, 302, 816, 338), run(815, 298, 857, 340), run(897, 298, 952, 340)];
  assert.deepEqual(selectionRows(formula).map(box), [[348, 281, 952, 353]]);
  assert.deepEqual(selectionRows(formula.toReversed()).map(box), [[348, 281, 952, 353]]);
});

test("nearby superscript and subscript can sit just outside the base run", () => {
  const runs = [run(8, 5, 12, 12), run(0, 13, 10, 34), run(12, 33, 17, 41), run(22, 13, 37, 34)];
  assert.deepEqual(selectionRows(runs).map(box), [[0, 5, 37, 41]]);
});

test("ordinary line gaps close only in the paint; adjacent rows and separate columns keep their own geometry", () => {
  const rows = selectionRows([run(10, 10, 40, 30), run(47, 10, 81, 30), run(110, 10, 155, 30), run(11, 35, 72, 55), run(9, 54, 80, 74)]);
  assert.deepEqual(rows.map(box), [[10, 10, 81, 30], [110, 10, 155, 30], [11, 35, 72, 55], [9, 54, 80, 74]]);
  assert.equal(rows[0].paintBottom, 35);
  assert.equal(rows[2].paintBottom ?? rows[2].bottom, 55, "an overlapping next line must not crop selected ink");
});

test("vertical runs join along their reading axis and do not swallow horizontal text", () => {
  const rows = selectionRows([run(8, 11, 30, 59, true), run(11, 66, 42, 83, true), run(8, 88, 30, 112, true), run(45, 68, 141, 91)]);
  assert.equal(rows.length, 2);
  assert.deepEqual(box(rows.find((l) => l.vertical)), [8, 11, 42, 112]);
});

test("a drag endpoint just outside a run can reach its last character without snapping across a large margin", () => {
  const span = { closest: (selector) => selector.startsWith(".textLayer") ? span : null };
  const node = { nodeType: 3, parentElement: span };
  const doc = { caretPositionFromPoint: (x, y) => x >= 40 && x < 60 && y === 20
    ? { offsetNode: node, offset: x >= 54 ? 3 : 2 } : { offsetNode: { nodeType: 1 }, offset: 0 } };
  assert.deepEqual(nearbyTextCaret(doc, 52, 20), { node, offset: 2, exact: true });
  assert.deepEqual(nearbyTextCaret(doc, 61, 20), { node, offset: 3, exact: false });
  assert.deepEqual(nearbyTextCaret(doc, 57, 17), { node, offset: 3, exact: false });
  assert.equal(nearbyTextCaret(doc, 110, 20), null);
});
