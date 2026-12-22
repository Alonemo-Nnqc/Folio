// Development page: the transcript with every kind of block (pnpm dev).
import { defaultLabels, mountFigureCanvas, mountTranscript, type Message } from "./index";

const log: unknown[] = [];
(window as unknown as { folioLog: unknown[] }).folioLog = log;
const figureResults = new Map<string, import("./figure").FigureResult>();
const transcript = mountTranscript(document.getElementById("chat")!, (message) => {
  log.push(message);
  console.log("post", message);
  // A figure tour: what an app answers, here a drawing of three boxes.
  if (message.type === "figure") {
    const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="600" height="220"><rect width="600" height="220" fill="white"/>` +
      ["Image Encoder", "Adapter", "Curve Decoder"].map((t, i) => `<rect x="${30 + i * 190}" y="70" width="160" height="80" rx="8" fill="#e8f0fe" stroke="#4a7fd4"/><text x="${110 + i * 190}" y="115" font-size="15" text-anchor="middle" font-family="sans-serif">${t}</text>`).join("") + `</svg>`;
    // A picture the transcript can read (its boxes are found in it), as the apps' JPEGs are.
    const image = new Image();
    image.onload = () => {
      const canvas = document.createElement("canvas");
      canvas.width = 600; canvas.height = 220;
      canvas.getContext("2d")!.drawImage(image, 0, 0);
      const result = { src: canvas.toDataURL("image/png"), width: 600, height: 220,
        labels: message.anchors.map((_, i) => (i < 3 ? { x: (110 + i * 190 - 50) / 600, y: 103 / 220, w: 100 / 600, h: 16 / 220 } : null)) };
      figureResults.set(message.id, result);
      transcript.setFigure(message.id, result);
    };
    image.src = "data:image/svg+xml," + encodeURIComponent(svg);
  }
  // ⤢: the canvas over the page.
  if (message.type === "figureCanvas") {
    const host = document.createElement("div");
    host.style.cssText = "position:fixed;inset:0;z-index:10";
    document.body.appendChild(host);
    const labels = { ...defaultLabels, figureAdjust: "拖动方框或它的四角可调整范围", figureReset: "恢复自动识别的范围" };
    const canvas = mountFigureCanvas(host, message.data, labels, [], (m) => {
      log.push(m);
      if (m.type === "figureClose") { canvas.destroy(); host.remove(); }
      // As the apps do: kept, and the transcript's figure follows.
      if (m.type === "figureBoxes") { const r = figureResults.get(m.id); if (r) transcript.setFigure(m.id, { ...r, manual: m.manual }); }
    }, message.index);
    (window as unknown as { figureCanvas: unknown }).figureCanvas = canvas;
  }
});
transcript.setPapers([{ label: "P1", itemId: "item-1", title: "Attention Is All You Need" }]);
const messages: Message[] = [
  { id: "u1", role: "user", blocks: [{ type: "quote", text: "The Transformer allows for significantly more parallelization", page: 2, label: "Attention" }, { type: "text", text: "这句话是什么意思？<script>alert(1)</script>" }] },
  { id: "a1", role: "assistant", author: { agent: "codex", name: "Codex", model: "gpt-5.2-codex", effort: "high" }, blocks: [
    { type: "thought", text: "The user asks about parallelization. Let me check **page 2**.", seconds: 3.4 },
    { type: "tool", call: { id: "t1", title: "Read P1 - Attention Is All You Need.md", kind: "read", status: "completed", input: "context/P1 - Attention Is All You Need.md", output: "<!-- page 1 -->\nThe dominant sequence transduction models…" } },
    { type: "tool", call: { id: "t2", title: "grep parallel", kind: "search", status: "completed" } },
    { type: "text", text: "Recurrent models compute $h_t = f(h_{t-1}, x_t)$, so step $t$ waits for step $t-1$ [p.2 \"precludes parallelization within training examples\"].\n\nSelf-attention instead computes all positions at once:\n\n$$\\mathrm{Attention}(Q,K,V)=\\mathrm{softmax}\\left(\\frac{QK^\\top}{\\sqrt{d_k}}\\right)V$$\n\n| Model | BLEU (EN-DE) |\n| --- | --- |\n| Transformer (big) | 28.4 [p.8 \"[Table 2] Transformer (big)\"] |\n\n```python\nscores = q @ k.T / math.sqrt(d_k)\n```\n\nSee [the paper](https://arxiv.org/abs/1706.03762) and [a local file](file:///etc/passwd). <img src=x onerror=alert(1)>" },
  ] },
  { id: "a1b", role: "assistant", author: { agent: "codex", name: "Codex", model: "gpt-5.2-codex" }, blocks: [
    { type: "text", text: "框架如下：\n\n```folio-figure\n{\"page\": 3, \"figure\": \"Figure 2\", \"parts\": [{\"anchor\": \"Image Encoder\", \"name\": \"冻结的图像编码器\", \"note\": \"SAM 的 ViT-L，输出 $64\\\\times 64$ 特征\"}, {\"anchor\": \"Adapter\", \"name\": \"双层适配器\", \"note\": \"只训练这里 [p.4]\", \"flow\": [\"Down Projection\", \"GELU\", \"Up Projection\", \"残差相加\"]}, {\"anchor\": \"Curve Decoder\", \"name\": \"曲线解码器\", \"note\": \"逐像素预测\"}, {\"anchor\": \"nowhere\", \"name\": \"损失\", \"note\": \"图中没有\"}]}\n```\n\n### ① 冻结的图像编码器\n\n**目的**：把图像变成特征，冻结后只需 18 张标注图 [p.3 \"frozen\"]。\n\n**为什么有效**：预训练的边缘先验 $f(x)$ 已经够用。\n\n### ② 双层适配器\n\n只训练这里，参数很少 [p.4]。\n\n### ③ 曲线解码器\n\n逐像素预测曲线。\n\n### 小结\n\n三个部件合起来……" },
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
// `?states`: every way an answer can stand, one under the other, instead (`since`: how long it has been under way).
if (location.search.includes("states")) {
  const ago = (seconds: number) => Date.now() - seconds * 1000;
  const read = (id: string, status: "completed" | "in_progress" | "failed") => ({ type: "tool" as const, call: { id, title: "Read P1 - UNet++.md", kind: "read" as const, status, input: "context/P1.md" } });
  const answers: Partial<Message>[] = [
    { streaming: true, since: ago(1), blocks: [] },
    { streaming: true, since: ago(12), blocks: [{ type: "thought", text: "先看方法部分，**第 3 页**。", seconds: null }] },
    { streaming: true, since: ago(65), blocks: [{ type: "thought", text: "先看方法部分。", seconds: 4.2 }, read("r1", "completed"), read("r2", "in_progress")] },
    { blocks: [{ type: "thought", text: "先看方法部分。", seconds: 4.2 }, read("r3", "completed"), read("r4", "failed"), { type: "text", text: "训练只要一行：\n\n```python\nloss = dice(pred, mask) + 0.5 * bce(pred, mask)\nloss.backward()\n```\n\n其余照旧。" }] },
    { blocks: [{ type: "text", text: "写到一半" }, { type: "stopped" }] },
    { blocks: [{ type: "error", kind: "empty", message: "智能体没有给出回答", action: "retry" }] },
  ];
  transcript.setMessages(answers.flatMap((answer, i): Message[] => [
    { id: `q${i}`, role: "user", blocks: [{ type: "text", text: "解码器怎么工作？" }] }, { id: `s${i}`, role: "assistant", blocks: [], ...answer }]));
} else setTimeout(tick, 600);

(window as unknown as { transcript: unknown }).transcript = transcript;
