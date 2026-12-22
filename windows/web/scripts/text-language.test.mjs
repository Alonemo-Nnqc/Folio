import assert from "node:assert/strict";
import { test } from "node:test";
import { isChineseText } from "../src/reader/textLanguage.ts";

test("Chinese annotations are recognised and skipped", () => {
  assert.ok(isChineseText("视网膜血管分割"));
  assert.ok(isChineseText("这是 Transformer 模型的分割结果"));
});

test("other languages are still translated", () => {
  assert.ok(!isChineseText("Retinal vessel segmentation"));
  assert.ok(!isChineseText("これは日本語の文章です"));
  assert.ok(!isChineseText("한국어 문장입니다"));
  assert.ok(!isChineseText("123 + 456 = 579"));
});
