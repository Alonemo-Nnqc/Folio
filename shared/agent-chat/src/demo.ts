// Development page: the transcript with every kind of block (pnpm dev).
import { mountTranscript, type Message } from "./index";

const log: unknown[] = [];
(window as unknown as { folioLog: unknown[] }).folioLog = log;
const transcript = mountTranscript(document.getElementById("chat")!, (message) => { log.push(message); console.log("post", message); });
transcript.setPapers([{ label: "P1", itemId: "item-1", title: "Attention Is All You Need" }]);
const messages: Message[] = [
  { id: "u1", role: "user", blocks: [{ type: "quote", text: "The Transformer allows for significantly more parallelization", page: 2, label: "Attention" }, { type: "text", text: "这句话是什么意思？<script>alert(1)</script>" }] },
  { id: "a1", role: "assistant", author: { agent: "codex", name: "Codex", model: "gpt-5.2-codex", effort: "high" }, blocks: [
    { type: "thought", text: "The user asks about parallelization. Let me check **page 2**.", seconds: 3.4 },
    { type: "tool", call: { id: "t1", title: "Read P1 - Attention Is All You Need.md", kind: "read", status: "completed", input: "context/P1 - Attention Is All You Need.md", output: "<!-- page 1 -->\nThe dominant sequence transduction models…" } },
    { type: "tool", call: { id: "t2", title: "grep parallel", kind: "search", status: "completed" } },
    { type: "text", text: "Recurrent models compute $h_t = f(h_{t-1}, x_t)$, so step $t$ waits for step $t-1$ [p.2 \"precludes parallelization within training examples\"].\n\nSelf-attention instead computes all positions at once:\n\n$$\\mathrm{Attention}(Q,K,V)=\\mathrm{softmax}\\left(\\frac{QK^\\top}{\\sqrt{d_k}}\\right)V$$\n\n| Model | BLEU (EN-DE) |\n| --- | --- |\n| Transformer (big) | 28.4 [p.8 \"[Table 2] Transformer (big)\"] |\n\n```python\nscores = q @ k.T / math.sqrt(d_k)\n```\n\nSee [the paper](https://arxiv.org/abs/1706.03762) and [a local file](file:///etc/passwd). <img src=x onerror=alert(1)>" },
  ] },
  { id: "u2", role: "user", blocks: [{ type: "context", labels: ["BERT"] }, { type: "text", text: "Compare with BERT and save notes." }] },
  { id: "a2", role: "assistant", author: { agent: "claude", name: "Claude Code", model: "claude-opus-4-5", effort: "high" }, blocks: [
    { type: "plan", entries: [{ content: "Read BERT", status: "completed" }, { content: "Compare", status: "in_progress" }, { content: "Write notes", status: "pending" }] },
    { type: "permission", id: "perm-1", call: { id: "t3", title: "Write notes.md", kind: "edit", status: "pending", input: "context/notes.md" }, answer: null },
    { type: "permission", id: "perm-0", call: { id: "t4", title: "rm -rf build", kind: "execute", status: "failed" }, answer: "reject" },
    { type: "error", kind: "needsSetup", message: "Claude Code 尚未登录", action: "login" },
  ] },
];
transcript.setMessages(messages);

// A streaming answer, to watch the follow-the-end behaviour.
const streaming: Message = { id: "a3", role: "assistant", streaming: true, author: { agent: "claude", name: "Claude Code", model: "claude-opus-4-5" }, blocks: [{ type: "thought", text: "", seconds: null }] };
let words = "The masked language model of BERT [P1 p.3] predicts hidden tokens, while the Transformer decoder predicts the next one. ".split(" ");
let n = 0;
const timer = setInterval(() => {
  if (n === 0) streaming.blocks = [{ type: "thought", text: "Thinking about BERT…", seconds: null }];
  if (n === 3) streaming.blocks = [{ type: "thought", text: "Thinking about BERT…", seconds: 1.2 }, { type: "text", text: "" }];
  if (n >= 3) {
    const last = streaming.blocks[streaming.blocks.length - 1];
    if (last.type === "text") last.text += (last.text ? " " : "") + words[(n - 3) % words.length];
  }
  n++;
  if (n > 40) { streaming.streaming = false; clearInterval(timer); }
  transcript.update(structuredClone(streaming));
}, 60);

// `?working`: an answer still waiting for its first words, then one between steps with a status (the indicator).
if (location.search.includes("working")) {
  setTimeout(() => {
    transcript.update({ id: "a4", role: "assistant", streaming: true, blocks: [] });
    transcript.update({ id: "a5", role: "user", blocks: [{ type: "text", text: "And the decoder?" }] });
    transcript.update({ id: "a6", role: "assistant", streaming: true, blocks: [{ type: "text", text: "Let me look at the decoder." }, { type: "tool", call: { id: "t9", title: "Read P1", kind: "read", status: "completed" } }] });
    transcript.setStatus("正在读取 P1…");
  }, 3000);
}
