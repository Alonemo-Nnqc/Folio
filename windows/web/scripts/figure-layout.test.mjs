// The part of a page a figure takes (src/chat/figureLayout.ts), by the same rules as macOS (FigureTests.swift).
import assert from "node:assert/strict";
import { test } from "node:test";
import { captions, endsFigure, inkScale, locate, readsAsParagraph } from "../src/chat/figureLayout.ts";

const lines = (figure, text) => captions(figure, text).map((c) => `${text.slice(c.from, c.to).trim()} ${c.score}`);

test("a caption is a line that starts with the figure", () => {
  const text = "As shown in Fig. 1. The model\nFigure 12: Ablation.\nFig. 1. Overview.\nFigure 1 shows that\nFigure 1.2: Other\nTable 1. Data";
  assert.deepEqual(lines("Figure 1", text), ["Fig. 1. Overview. 2", "Figure 1 shows that 1"]);
  assert.deepEqual(lines("Fig. 12", text), ["Figure 12: Ablation. 2"]);
  assert.deepEqual(lines("Table 1", text), ["Table 1. Data 2"]);
  assert.deepEqual(lines("图 2", "如图2所示\n图2 方法流程\n图 2-1 其他"), ["图2 方法流程 1"]);
  assert.deepEqual(lines("Figure S3", "Figure 3. Main\nFigure S3. More"), ["Figure S3. More 2"]);
  assert.deepEqual(lines("the overview", text), []);
});

test("paragraphs are denser than labels", () => {
  const line = { x: 0, y: 0, w: 300, h: 12 };
  assert.ok(readsAsParagraph("word ".repeat(14), line));
  assert.ok(readsAsParagraph("方法".repeat(14), line));
  assert.ok(!readsAsParagraph("Encoder Decoder Head", line));
  assert.ok(endsFigure("图6 损失", line) && !endsFigure("Figure skating", line));
});

test("the whole drawing above its caption, and neither the running head nor the text", () => {
  const page = { w: 612, h: 792 }, scale = inkScale(page.w, page.h);
  const width = Math.round(page.w * scale), height = Math.round(page.h * scale), mark = new Uint8Array(width * height);
  const paint = (r) => {
    for (let y = Math.floor((page.h - r.y - r.h) * scale); y < (page.h - r.y) * scale; y++)
      for (let x = Math.floor(r.x * scale); x < (r.x + r.w) * scale; x++) mark[y * width + x] = 1;
  };
  const drawing = { x: 60, y: 470, w: 490, h: 260 }, head = { x: 60, y: 750, w: 490, h: 10 }, caption = { x: 200, y: 440, w: 230, h: 12 };
  const text = { x: 60, y: 80, w: 490, h: 340 };
  // Two modules far from each other, the labels only in the first.
  paint({ ...drawing, w: 150 }); paint({ ...drawing, x: 400, w: 150 });
  [head, caption, text].forEach(paint);
  const words = [[head, "Journal of Examples, volume 12, pages 1 to 20, published in the year 2026 by the society"], [caption, "Fig. 3. Overview."],
    [text, "the body of the paper goes on ".repeat(100)]];
  const textIn = (r) => words.filter(([w]) => w.x < r.x + r.w && w.x + w.w > r.x && w.y < r.y + r.h && w.y + w.h > r.y).map(([, s]) => s).join(" ");
  const { region } = locate([[{ rect: { x: 80, y: 600, w: 60, h: 10 }, doubtful: false }]], [{ rect: caption, score: 2 }], page, { width, height, mark }, textIn);
  assert.ok(region.x <= 61 && region.y <= 471 && region.x + region.w >= 549 && region.y + region.h >= 729, JSON.stringify(region));
  assert.ok(region.y >= caption.y + caption.h && region.y + region.h <= head.y, JSON.stringify(region));
});
