// Where 标记工具栏 goes when it is let go: the same cases as MarkupBarPlacementTests.swift on macOS.
import assert from "node:assert/strict";
import { test } from "node:test";
import { LANDING, nearPlace, springOffset, springTime } from "../src/reader/markupPlace.ts";

const near = (x, y, left, now = null, width = 1200) => nearPlace(x, y, left, width, 800, now);

test("near a side it goes there, anywhere else back", () => {
  assert.equal(near(30, 400, 25), "left");
  assert.equal(near(600, 30, 400), "top");
  assert.equal(near(600, 400, 500), null);
  assert.equal(near(1190, 790, 900), null);
});
test("the left third is near the left", () => {
  assert.equal(near(280, 400, 270), "left");
  assert.equal(near(250, 300, 240, "top"), "left");
  assert.equal(near(320, 400, 310), null);
});
test("in the corner the nearer side wins", () => {
  assert.equal(near(40, 160, 30), "left");
  assert.equal(near(200, 40, 190), "top");
});
test("pushed against the left edge by its middle, it goes there", () => {
  assert.equal(near(420, 400, 10), "left");
  assert.equal(near(420, 400, 60), null);
});
test("it does not turn back and forth on the line", () => {
  assert.equal(near(165, 100, 155, "left"), "left");
  assert.equal(near(165, 100, 155, "top"), "top");
  assert.equal(near(315, 400, 305, "left"), "left");
  assert.equal(near(315, 400, 305), null);
});
test("at rest in a narrow window it is still where it is", () => {
  assert.equal(near(18, 30, 8, "top", 500), "top");
  assert.equal(near(18, 90, 8, "top", 500), "left");
  assert.equal(near(22, 180, 8, "left", 500), "left");
});
test("a spring starts where it was let go, passes its rest once and stops", () => {
  assert.ok(Math.abs(springOffset(LANDING, 100, 300, 0) - 100) < 0.001);
  const path = Array.from({ length: 145 }, (_, i) => springOffset(LANDING, 100, 0, i / 120));
  const least = Math.min(...path);
  assert.ok(least < -4 && least > -15);
  assert.ok(Math.abs(springOffset(LANDING, 100, 0, springTime(LANDING, 100, 0))) < 0.5);
  assert.equal(springTime(LANDING, 0, 0), 0);
});
