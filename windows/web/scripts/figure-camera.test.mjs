// Where the figure canvas' camera stands for a part (shared/agent-chat/src/figureBoxes.ts).
import assert from "node:assert/strict";
import { test } from "node:test";
import { cameraFor } from "../../../shared/agent-chat/src/figureBoxes.ts";

const stage = { w: 900, h: 700 }, figure = { w: 1600, h: 700 };
const whole = cameraFor(null, figure, stage);

test("the whole figure is in view, in the middle", () => {
  assert.ok(figure.w * whole.scale <= stage.w && figure.h * whole.scale <= stage.h);
  assert.ok(Math.abs(whole.x * 2 + figure.w * whole.scale - stage.w) < 1e-6);
});

test("a tiny part does not fill the stage: more than half of the figure stays in view", () => {
  for (const part of [{ x: 0.5, y: 0.5, w: 0.02, h: 0.03 }, { x: 0, y: 0, w: 0.05, h: 0.1 }, { x: 0.95, y: 0.9, w: 0.05, h: 0.1 }]) {
    const c = cameraFor(part, figure, stage);
    assert.ok(c.scale > whole.scale && c.scale <= whole.scale * 1.7 + 1e-9);
    const seen = Math.min(stage.w, c.x + figure.w * c.scale) - Math.max(0, c.x);
    assert.ok(seen / (figure.w * c.scale) > 0.55, `${seen / (figure.w * c.scale)}`);
    // The part itself is on the stage, all of it.
    const x = c.x + part.x * figure.w * c.scale, y = c.y + part.y * figure.h * c.scale;
    assert.ok(x >= 0 && y >= 0 && x + part.w * figure.w * c.scale <= stage.w && y + part.h * figure.h * c.scale <= stage.h);
  }
});

test("a large part is not shown larger than fits, nor smaller than in the whole figure", () => {
  assert.equal(cameraFor({ x: 0.05, y: 0.05, w: 0.9, h: 0.9 }, figure, stage).scale, whole.scale);
});
