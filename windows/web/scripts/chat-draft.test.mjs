// What the message box asks for with "/" and "@" (src/chat/draft.ts), the same cases as macOS (ClaudeSessionTests.swift).
import assert from "node:assert/strict";
import test from "node:test";
import { contextWords, trigger } from "../src/chat/draft.ts";

test("a list opens for what asks for one", () => {
  const asked = (draft, caret) => trigger(draft, caret)?.text ?? null;
  assert.equal(asked("/"), "/");
  assert.equal(asked("/compact"), "/compact");
  assert.equal(asked("比较这两篇 @Atten"), "@Atten");
  assert.equal(asked("问问@注意"), "@注意");
  for (const none of ["/compact now", "看 a/b", "@one two", "写信给 someone@example.org"]) assert.equal(asked(none), null);
  // Where the caret stands, in the middle of what is written.
  const middle = "比较 @Att 和这篇";
  assert.deepEqual(trigger(middle, 7), { index: 3, text: "@Att" });
  assert.equal(asked(middle, 5), "@A");
  assert.equal(asked(middle, 9), null);
  assert.equal(asked(middle), null);
});

test("how full the context is", () => {
  assert.deepEqual(contextWords({ used: 84_400, size: 200_000 }), ["42%", "84K", "200K"]);
  assert.deepEqual(contextWords({ used: 1_250_000, size: 1_000_000 }), ["100%", "1.3M", "1M"]);
});
