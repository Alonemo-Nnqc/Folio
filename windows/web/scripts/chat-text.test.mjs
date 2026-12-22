// An answer's text as the chat shows it, on both platforms (shared/agent-chat).
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import test from "node:test";
import { build } from "vite";

const entry = fileURLToPath(import.meta.resolve("@folio/agent-chat"));
const [{ output }] = await build({ configFile: false, logLevel: "error", build: { write: false, minify: false, lib: { entry, formats: ["es"], fileName: "chat" } } });
const chat = await import("data:text/javascript," + encodeURIComponent(output.find((o) => o.type === "chunk").code));

const papers = [{ label: "P1", itemId: "A1", title: "Attention" }];
const md = chat.makeRenderer(() => papers, () => "p. %@");
/** The HTML with each formula as ⟦its LaTeX⟧ (⟦⟦…⟧⟧ on a line of its own). */
const html = (text) => {
  const short = chat.makeRenderer(() => papers, () => "p. %@");
  for (const [rule, open, close] of [["math_inline", "⟦", "⟧"], ["math_block", "⟦⟦", "⟧⟧"], ["math_display", "⟦⟦", "⟧⟧"]])
    short.renderer.rules[rule] = (tokens, i) => open + tokens[i].content.trim() + close;
  return chat.markdownParts(short, text).join("");
};

test("addresses end where the Chinese text goes on, and file names are no addresses", () => {
  assert.equal(html("见 https://a.org/b。下一句"), '<p>见 <a href="https://a.org/b">https://a.org/b</a>。下一句</p>');
  assert.equal(html("（https://a.org/b）后，https://c.org/d，再"),
    '<p>（<a href="https://a.org/b">https://a.org/b</a>）后，<a href="https://c.org/d">https://c.org/d</a>，再</p>');
  assert.equal(html("(https://a.org/x_(y))."), '<p>(<a href="https://a.org/x_(y)">https://a.org/x_(y)</a>).</p>');
  assert.equal(html("README.md 和 train.py"), "<p>README.md 和 train.py</p>");
});

test("only web links and Folio's own", () => {
  assert.equal(html("[论文](folio://open?item=A1)"), '<p><a href="folio://open?item=A1">论文</a></p>');
  assert.equal(html("[x](javascript:alert(1)) [y](file:///etc/passwd)"), "<p>[x](javascript:alert(1)) [y](file:///etc/passwd)</p>");
});

test("math in every way models write it", () => {
  assert.equal(html("$x$ 与 \\(y^2\\)"), "<p>⟦x⟧ 与 ⟦y^2⟧</p>");
  assert.equal(html("其中 \\[ a = b \\] 表示"), "<p>其中 ⟦⟦a = b⟧⟧ 表示</p>");
  assert.equal(html("\\[\na = b\n\\]\n\n后"), "⟦⟦a = b⟧⟧<p>后</p>");
  assert.equal(html("$$x^2$$ 是平方"), "<p>⟦⟦x^2⟧⟧ 是平方</p>");
  assert.equal(html("$$\nx\n$$\n后"), "⟦⟦x⟧⟧<p>后</p>");
  // Brackets and prices that are no math.
  assert.equal(html("数组 \\[1, 2\\] 和 \\(注\\)，$5 和 $6"), "<p>数组 [1, 2] 和 (注)，$5 和 $6</p>");
  assert.equal(html("`\\(x\\)`"), "<p><code>\\(x\\)</code></p>");
});

test("small tags in pairs, every other tag as written", () => {
  assert.equal(html("H<sub>2</sub>O<br>x"), "<p>H<sub>2</sub>O<br>x</p>");
  assert.equal(html("<sub>x"), "<p>&lt;sub&gt;x</p>");
  assert.equal(html("</sub><script>alert(1)</script><u onclick=x>"), "<p>&lt;/sub&gt;&lt;script&gt;alert(1)&lt;/script&gt;&lt;u onclick=x&gt;</p>");
});

test("tasks, and a rule under a paragraph", () => {
  assert.match(html("- [ ] 读\n- [x] 写"), /<li class="task-item"><span class="task" [^>]*><\/span>读<\/li>\s*<li class="task-item"><span class="task done" [^>]*><\/span>写/);
  assert.equal(html("段落\n---\n下文"), "<p>段落</p><hr><p>下文</p>");
});

test("the parts of a text are the text", () => {
  const text = "# 一 `a_b` 与 $x$\n\n段 **重** [p.3]\n\n- a\n- b\n\n```py\n# 不是标题\n```\n\n> ## 引用里的\n\n## 二";
  const plain = (s) => s.replace(/>\n/g, ">");
  assert.equal(plain(chat.markdownParts(md, text).join("")), plain(md.render(text)));
  assert.deepEqual(chat.markdownHeadings(md, text), [{ level: 1, text: "一 a_b 与 x" }, { level: 2, text: "二" }]);
});

test("a streamed text waits for a formula's end, not for one that never comes", () => {
  assert.equal(chat.cleanCut("式 \\(x^2\\) 后", 5), "式 \\(x^2\\)");
  assert.equal(chat.cleanCut("式 \\(x^", 6), "式 ");
  assert.equal(chat.cleanCut("```sh\necho $$\nls\n```", 16), "```sh\necho $$\nls");
  const long = "费用 $$ 说明" + "很长的文字".repeat(400);
  assert.equal(chat.cleanCut(long, 1800).length, 1800);
});

test("what goes into a note is the answer, whole or not", () => {
  const message = (last) => ({ id: "1", role: "assistant", blocks: [{ type: "text", text: "先读论文。" },
    { type: "tool", call: { id: "t", title: "Read", kind: "read", status: "completed" } }, { type: "text", text: "答案。" }, ...last] });
  for (const last of [[], [{ type: "stopped" }], [{ type: "error", kind: "other", message: "x" }]]) assert.equal(chat.answerText(message(last)), "答案。");
});

/** A message as the transcript draws it. */
const drawn = (message, place) => chat.messageHTML({ id: "m", role: "assistant", ...message }, md, chat.defaultLabels, [], place);

test("a block of code has a button that copies it, inline code none", () => {
  const copying = chat.makeRenderer(() => papers, () => "p. %@", undefined, () => "拷贝");
  const block = chat.markdownParts(copying, "看 `a`：\n\n```python\nx = 1\n```").join("");
  assert.equal(block.match(/data-copy-code/g).length, 1);
  assert.match(block, /<div class="code"><pre[ >]/);
  assert.doesNotMatch(chat.markdownParts(md, "```\nx\n```").join(""), /data-copy-code/);
});

test("what goes on is said once, with how long it has taken", () => {
  const since = Date.now() - 12_400;
  const starting = drawn({ streaming: true, since, blocks: [] });
  assert.match(starting, /class="working".*class="live">正在思考<.*>12 秒</);
  assert.doesNotMatch(drawn({ streaming: true, since: Date.now(), blocks: [] }), /秒/);
  const thinking = { streaming: true, since, blocks: [{ type: "thought", text: "想", seconds: null }] };
  assert.equal(drawn(thinking).match(/class="live"/g).length, 1);
  const read = (status) => ({ type: "tool", call: { id: "t", title: "Read a.md", kind: "read", status } });
  assert.equal(drawn({ streaming: true, since, blocks: [read("completed"), read("in_progress")] }).match(/class="live"/g).length, 1);
  assert.equal(drawn(thinking, { status: "正在启动 Codex…" }).match(/class="live"/g).length, 1);
  assert.match(drawn(thinking, { status: "正在启动 Codex…" }), /class="live">正在启动 Codex</);
  // Done, or left unfinished by a chat that ended: nothing goes on.
  assert.doesNotMatch(drawn({ blocks: [read("in_progress"), { type: "text", text: "好" }] }), /class="live"/);
  assert.equal(chat.elapsedText(0, chat.defaultLabels, 65_000), "1:05");
});

test("only the last question can be asked again", () => {
  for (const block of [{ type: "stopped" }, { type: "error", kind: "empty", message: "没有回答", action: "retry" }, { type: "error", kind: "other", message: "失败", action: "retry" }]) {
    assert.match(drawn({ blocks: [block] }), /data-error-action="retry"/);
    assert.doesNotMatch(drawn({ blocks: [block] }, { isLast: false }), /data-error-action/);
  }
});
