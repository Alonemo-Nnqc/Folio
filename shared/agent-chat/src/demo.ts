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

// A streaming answer as agents send it — bursts of text, steps in between — to watch the paced reveal and the
// in-place updates (`?fast`: no pauses).
const streaming: Message = { id: "a3", role: "assistant", streaming: true, author: { agent: "claude", name: "Claude Code", model: "claude-opus-4-5" }, blocks: [] };
const answer = "这篇论文提出了 **SACM (Segment Anything Curve Model)**——一个构建在冻结的 SAM 图像编码器之上的**无提示 (prompt-free)** 框架 [p.1, p.5, p.6]。\n\n" +
  "下面重点回答**“为什么这个模块能实现对应的功能”**，并结合消融实验 [p.7 \"removing the curve decoder drops mIoU by 6.2\"] 验证。\n\n" +
  "1. **编码器**：$E(x) = \\mathrm{ViT}(x)$ 输出 $64\\times 64$ 的特征 [P1 p.3; p.4]\n2. **解码器**：逐点预测曲线概率\n\n" +
  "$$\\mathcal{L} = \\lambda_1 \\mathcal{L}_{dice} + \\lambda_2 \\mathcal{L}_{bce}$$\n\n总结：冻结编码器让 18 张标注图像就够了 [p.8]。\n\n如果你想进一步深挖，我可以帮你：\n- 对照代码讲解\n- 画出框架图";
const steps: (() => void)[] = [
  () => { streaming.blocks = [{ type: "thought", text: "Reading the paper…", seconds: null }]; },
  () => { streaming.blocks = [{ type: "thought", text: "Reading the paper…", seconds: 1.4 }, { type: "tool", call: { id: "s1", title: "Read P1.md", kind: "read", status: "in_progress" } }]; },
  () => { (streaming.blocks[1] as { call: { status: string } }).call.status = "completed"; streaming.blocks.push({ type: "tool", call: { id: "s2", title: "grep curve", kind: "search", status: "in_progress" } }); },
  () => { (streaming.blocks[2] as { call: { status: string } }).call.status = "completed"; streaming.blocks.push({ type: "tool", call: { id: "s3", title: "Read figure 2", kind: "read", status: "in_progress" } }); },
  () => { (streaming.blocks[3] as { call: { status: string } }).call.status = "completed"; streaming.blocks.push({ type: "tool", call: { id: "s4", title: "grep ablation", kind: "search", status: "in_progress" } }); },
  () => { (streaming.blocks[4] as { call: { status: string } }).call.status = "completed"; streaming.blocks.push({ type: "text", text: "" }); },
];
let step = 0;
let sent = 0;
const fast = location.search.includes("fast");
function tick() {
  if (step < steps.length) { steps[step++](); }
  else {
    const last = streaming.blocks[streaming.blocks.length - 1] as { type: "text"; text: string };
    sent = Math.min(answer.length, sent + 20 + Math.floor(Math.random() * 60));
    last.text = answer.slice(0, sent);
    if (sent >= answer.length) streaming.streaming = false;
  }
  transcript.update(structuredClone(streaming));
  if (streaming.streaming) setTimeout(tick, fast ? 30 : 150 + Math.random() * 350);
}
setTimeout(tick, 600);

// `?working`: an answer still waiting for its first words, then one between steps with a status (the indicator).
if (location.search.includes("working")) {
  setTimeout(() => {
    transcript.update({ id: "a4", role: "assistant", streaming: true, blocks: [] });
    transcript.update({ id: "a5", role: "user", blocks: [{ type: "text", text: "And the decoder?" }] });
    transcript.update({ id: "a6", role: "assistant", streaming: true, blocks: [{ type: "text", text: "Let me look at the decoder." }, { type: "tool", call: { id: "t9", title: "Read P1", kind: "read", status: "completed" } }] });
    transcript.setStatus("正在读取 P1…");
  }, 3000);
}
