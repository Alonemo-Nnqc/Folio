import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { choiceAfter, columnsThatFit, fitColumns, resizeColumn } from "../src/library/columnFit.ts";

const cases = JSON.parse(readFileSync(new URL("../../../shared/column-layout/cases.json", import.meta.url), "utf8"));
const total = (list) => list.reduce((a, b) => a + b, 0);

test("the columns fill the list at every width, those without room left out", () => {
  for (const { width, gap, choice, shown, widths } of cases.fits) {
    const columns = columnsThatFit(cases.columns, width, gap);
    assert.deepEqual(columns.map((c) => c.id), shown);
    assert.deepEqual(fitColumns(columns, width - gap * columns.length, choice), widths);
    assert.equal(total(widths), width - gap * columns.length);
  }
});

test("a column dragged leaves no blank at the list's end", () => {
  for (const { room, choice, start, index, by, end, refit } of cases.drags) {
    assert.deepEqual(resizeColumn(cases.columns, start, index, by), end);
    assert.equal(total(end), room);
    // A date and a year get no more than they show.
    cases.columns.forEach((c, i) => { if (!c.elastic && i !== index) assert.ok(end[i] <= Math.max(c.natural, start[i]), `${c.id} ${end[i]}`); });
    assert.deepEqual(fitColumns(cases.columns, room, choiceAfter(cases.columns, start, end, room, choice)), refit);
  }
});
