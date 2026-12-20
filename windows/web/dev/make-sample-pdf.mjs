// A sample paper for development in a plain browser (pnpm dev): the reader's mock (src/dev/) opens it where the app
// would open a paper of the library. Standard fonts and plain ASCII only, so pdf.js needs no embedded font and the
// file stays small. Nothing in it is research: it is there to see pages, an outline, a table, a figure and a few
// highlights in the reader. After changing the text, run: node dev/make-sample-pdf.mjs
import { writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const out = join(dirname(fileURLToPath(import.meta.url)), "sample.pdf");
const W = 612, H = 792, M = 72, RIGHT = W - M;
// Object name; the widths below are by class of character (see em), near enough to lay lines out and to put a
// highlight's ends on its words.
const FONTS = { body: ["/F1"], bold: ["/F2"], italic: ["/F3"], sans: ["/F4"], sansBold: ["/F5"], mono: ["/F6"] };
const GRAY = ".4 .4 .4 rg", BLUE = ".13 .43 .7 rg", LIGHT = ".93 .95 .98 rg";
const n = (v) => Math.round(v * 100) / 100;
const esc = (s) => s.replace(/[\\()]/g, (c) => "\\" + c);

let pages = [], cur = null, y = 0;
const outline = [];
/** A character's width in em: Times (body, bold, italic) or Helvetica (sans, sansBold), each regular or bold. */
function em(ch, font) {
  if (font === "mono") return .6;
  const serif = font !== "sans" && font !== "sansBold", bold = font === "bold" || font === "sansBold";
  let w;
  if (ch === " ") w = serif ? .25 : .278;
  else if (/[ilj]/.test(ch)) w = serif ? .278 : .222;
  else if (ch === "t") w = .278;
  else if (/[fIr;:|]/.test(ch)) w = .333;
  else if (/[.,']/.test(ch)) w = serif ? .25 : .278;
  else if (ch === "m") w = serif ? .778 : .833;
  else if (ch === "w") w = .722;
  else if (ch === "M") w = serif ? .889 : .833;
  else if (ch === "W") w = .944;
  else if (/[A-Z]/.test(ch)) w = serif ? .69 : .68;
  else if (/[0-9]/.test(ch)) w = serif ? .5 : .556;
  else w = serif ? .46 : .52;
  return w * (bold ? 1.05 : 1);
}
const width = (s, font, size) => [...s].reduce((w, ch) => w + em(ch, font), 0) * size;
const text = (x, ty, font, size, s, color) => cur.ops.push(`BT ${color ? color + " " : ""}${FONTS[font][0]} ${size} Tf 1 0 0 1 ${n(x)} ${n(ty)} Tm (${esc(s)}) Tj ET`);
const rule = (x1, y1, x2, y2, w = .7, color = ".6 .6 .6 RG") => cur.ops.push(`${color} ${w} w ${n(x1)} ${n(y1)} m ${n(x2)} ${n(y2)} l S`);
const box = (x, ty, w, h, fill, stroke = ".3 .3 .3 RG") => cur.ops.push(`${stroke} .8 w ${fill ? fill + " " : ""}${n(x)} ${n(ty)} ${n(w)} ${n(h)} re ${fill ? "B" : "S"}`);

function newPage() {
  cur = { ops: [], anns: [], lines: [] };
  pages.push(cur);
  y = H - M;
  text(M, H - 40, "sans", 7.5, "SAMPLE DOCUMENT · for previewing the Folio reader interface · not a real paper", GRAY);
  text(W / 2 - 4, 40, "body", 9.5, String(pages.length));
}
/** Whether the next line fits, else a new page. */
function ensure(h) { if (!cur || y - h < M + 12) newPage(); }
const wrap = (s, font, size, max) => {
  const lines = [];
  for (const para of s.split("\n")) {
    let line = "";
    for (const word of para.split(" ")) {
      if (line && width(line + " " + word, font, size) > max) { lines.push(line); line = word; } else line = line ? line + " " + word : word;
    }
    lines.push(line);
  }
  return lines;
};
function para(s, { size = 10.5, lead = 15.5, gap = 9, indent = 0, font = "body" } = {}) {
  for (const l of wrap(s, font, size, RIGHT - M - indent)) {
    ensure(lead);
    y -= lead;
    text(M + indent, y, font, size, l);
    cur.lines.push({ text: l, x: M + indent, y, size, font });
  }
  y -= gap;
}
function heading(title, size = 13, { gapBefore = 6, numbered = "" } = {}) {
  ensure(size * 2.4);
  y -= gapBefore;
  outline.push({ title: numbered ? `${numbered}  ${title}` : title, page: pages.length - 1, y: y + size });
  y -= size * 1.7;
  text(M, y, "bold", size, numbered ? `${numbered}   ${title}` : title);
  y -= 4;
}

// ───── The paper ─────
newPage();
y -= 8;
for (const l of wrap("Semantic-Aware Fusion for High-Resolution Retinal Vessel Segmentation", "bold", 17.5, RIGHT - M)) { y -= 22; text(M, y, "bold", 17.5, l); }
y -= 26;
text(M, y, "body", 11.5, "Jun Chen and Tao Yan");
y -= 14;
text(M, y, "italic", 10, "Sample University, Department of Sample Studies");
y -= 30;
text(M, y, "sansBold", 9, "Abstract");
const abstract = "Retinal vessel segmentation supports the screening of diabetes and hypertension, yet thin vessels are still lost where contrast is low. This sample document describes a module that fuses features from a coarse semantic branch and a fine detail branch, and reports how it was measured. It exists only so that the reader interface can be previewed in a browser: pages, an outline, a table, a figure and a few highlights.";
for (const l of wrap(abstract, "body", 10, RIGHT - M - 12)) { y -= 14; text(M + 12, y, "body", 10, l); cur.lines.push({ text: l, x: M + 12, y, size: 10, font: "body" }); }
y -= 22;

const T = [
  "Vessel maps are read by ophthalmologists to judge the damage that diabetes and hypertension do to the retina. Automatic segmentation therefore has to work on photographs taken with inexpensive cameras, where the contrast between a thin vessel and the background is often only a few grey levels.",
  "Most recent systems follow an encoder-decoder shape. The encoder mixes features from several scales and the decoder brings them back to the resolution of the image. Thin vessels are the first to suffer: by the third downsampling their signal is smaller than a single feature cell, and no later layer can recover what was discarded there.",
  "We keep a second branch that never downsamples below a quarter of the resolution and let it exchange information with the semantic branch at three points. The exchange is weighted by a gate that is learned from the semantic features, so that detail is added where the semantics say a vessel is likely, and suppressed elsewhere.",
  "The contribution is deliberately small. We show that the gate is what makes the fusion work, that the quarter-resolution branch is enough, and that the result holds on two public photographs sets of the retina.",
];
T.forEach((p) => para(p));
heading("Related Work", 13, { numbered: "2" });
[
  "Early methods traced vessels from a thresholded image and smoothed the result by hand. They are fast and transparent, but every parameter has to be set again for each camera.",
  "Convolutional networks replaced the hand-made filters with learned ones. The first of them classified a patch around each pixel; later ones returned the whole map at once and could use the context of the image. Dilated convolutions widened the receptive field without losing resolution, at the price of memory.",
  "Attention is the most recent addition. It lets a position gather information from anywhere in the image, which helps where a vessel is interrupted by a bright lesion. It also costs the most, and on their own attention layers do not preserve one-pixel-wide structures.",
  "Our module is closest to gated multi-scale fusion as used in stereo matching, where a coarse branch proposes and a fine branch verifies. The difference is the source of the gate: it is computed from semantic features rather than from the detail branch itself.",
].forEach((p) => para(p));
heading("Method", 13, { numbered: "3" });
heading("Overview", 11.5, { numbered: "3.1" });
para("The network has two branches that share the first two convolutions. The semantic branch downsamples four times and ends in a 256-channel feature map. The detail branch stops at a quarter of the resolution and keeps 32 channels. At three points the detail features are gated by the semantic ones and added to the decoder path. Figure 1 shows the layout.", { gap: 6 });

// Figure 1: five boxes in a row over two rows of text.
ensure(150);
y -= 118;
const bw = 78, bh = 40, gapX = (RIGHT - M - 5 * bw) / 4, by = y;
const steps = ["Image", "Stem", "Detail branch", "Gated fusion", "Vessel map"];
steps.forEach((label, i) => {
  const x = M + i * (bw + gapX);
  box(x, by, bw, bh, i === 3 ? LIGHT : "", i === 3 ? BLUE.replace("rg", "RG") : ".3 .3 .3 RG");
  text(x + 6, by + bh / 2 - 3, "sans", 7.5, label, i === 3 ? BLUE : "");
  if (i < 4) {
    const a = x + bw, b = x + bw + gapX;
    rule(a + 3, by + bh / 2, b - 6, by + bh / 2, .9, ".25 .25 .25 RG");
    cur.ops.push(`.25 .25 .25 RG .9 w ${n(b - 8)} ${n(by + bh / 2 + 3)} m ${n(b - 3)} ${n(by + bh / 2)} l ${n(b - 8)} ${n(by + bh / 2 - 3)} l S`);
  }
});
// The semantic branch, above, feeds the gate.
box(M + 2 * (bw + gapX), by + 62, bw, 34, "");
text(M + 2 * (bw + gapX) + 10, by + 76, "sans", 7.5, "Semantic branch");
rule(M + 2.5 * (bw + gapX) + gapX / 2 - 2, by + 62, M + 3.5 * (bw + gapX) - gapX / 2 + 2, by + 40, .9, ".25 .25 .25 RG");
y = by - 16;
text(M, y, "sans", 8.5, "Figure 1.  The two branches and the three places where the gated detail features join the decoder. Only one is drawn.");
y -= 20;

heading("Gated fusion", 11.5, { numbered: "3.2" });
[
  "The gate is a 1x1 convolution followed by a sigmoid, applied to the semantic features after they are resized to the resolution of the detail branch. Its output has one channel per detail channel, so each kind of detail can be kept or dropped on its own.",
  "The product is added to the decoder features after the corresponding upsampling. No extra normalisation follows the addition; with one, the thin vessels came out broken, which we attribute to the batch statistics being dominated by background pixels.",
].forEach((p) => para(p));
heading("Training objective", 11.5, { numbered: "3.3" });
para("We optimise the Dice loss and the cross entropy in equal parts. A thin-vessel term, computed on a skeleton of the ground truth, is added with weight 0.3 after the first fifty epochs. Training runs for two hundred epochs with a batch of eight crops of 512 pixels.", { gap: 6 });

heading("Experiments", 13, { numbered: "4" });
heading("Setup", 11.5, { numbered: "4.1" });
para("Two public sets are used: DRIVE with forty photographs and STARE with twenty. The split follows the common practice of training on the rest. Augmentation is limited to flips and small rotations. Every model is trained three times with different seeds; the tables give the mean.", { gap: 6 });
heading("Results", 11.5, { numbered: "4.2" });

// Table 1.
ensure(170);
y -= 16;
const cols = [196, 78, 78, 78, 78], head = ["Model", "Dice", "AUC", "Sensitivity", "Specificity"];
const rows = [
  ["U-Net (baseline)", ".7788", ".9821", ".7726", ".9846"],
  ["U-Net with attention", ".7860", ".9840", ".7801", ".9850"],
  ["Dilated encoder", ".7902", ".9855", ".7877", ".9853"],
  ["Ours, no gate", ".7920", ".9859", ".7900", ".9855"],
  ["Ours, full model", ".8021", ".9872", ".8013", ".9866"],
];
text(M, y, "sansBold", 9, "Table 1.  DRIVE test set, mean of three runs.");
y -= 12;
let cx = M;
rule(M, y, cx + cols.reduce((a, b) => a + b, 0), y, 1, ".15 .15 .15 RG");
y -= 17;
head.forEach((h, i) => { text(i ? cx + cols[i] - width(h, "sansBold", 8.5) - 4 : cx, y, "sansBold", 8.5, h); cx += cols[i]; });
y += 5;
rule(M, y, cx, y, .6, ".15 .15 .15 RG");
for (const r of rows) {
  y -= 16;
  cx = M;
  r.forEach((c, i) => { text(i ? cx + cols[i] - width(c, "sans", 8.5) - 4 : cx, y, "sans", 8.5, c); cx += cols[i]; });
}
y += 5;
rule(M, y, cx, y, 1, ".15 .15 .15 RG");
y -= 20;
para("Table 1 compares the model with three published baselines and with the same network without the gate. The gain over the strongest baseline is 1.2 points of Dice; the larger part of it comes from vessels narrower than two pixels.", { gap: 6 });
heading("Ablation study", 11.5, { numbered: "4.3" });
[
  "Removing the gate but keeping both branches recovers only a third of the gain, so the detail branch alone is not what helps. Replacing the learned gate with a fixed average of the two branches gives a result between the two.",
  "Halving the channels of the detail branch changes the Dice by less than .1 point, while downsampling it once more loses .6. The resolution at which detail is kept matters more than its amount.",
].forEach((p) => para(p));
heading("Conclusion", 13, { numbered: "5" });
para("A small branch that keeps resolution, joined to a semantic network through a learned gate, improves thin-vessel segmentation at little cost. The module has two convolutions and adds about four per cent to the time per image. Sample text, sample numbers: the document is here for the reader interface only.", { gap: 6 });
heading("References", 11.5);
[
  "Staal, J., Abràmoff, M., Niemeijer, M., Viergever, M., and Ginneken, B. Ridge-based vessel segmentation in color images of the retina. IEEE Transactions on Medical Imaging, 23(4):501-509, 2004.",
  "Hoover, A., Kouznetsova, V., and Goldbaum, M. Locating blood vessels in retinal images by piecewise threshold probing of a matched filter response. IEEE Transactions on Medical Imaging, 19(3):203-210, 2000.",
  "Ronneberger, O., Fischer, P., and Brox, T. U-Net: Convolutional networks for biomedical image segmentation. MICCAI, 2015.",
  "Zhou, Z., Siddiquee, M., Tajbakhsh, N., and Liang, J. UNet++: A nested U-Net architecture for medical image segmentation. DLMIA, 2018.",
  "Vaswani, A., Shazeer, N., Parmar, N., et al. Attention is all you need. NeurIPS, 2017.",
  "Chen, J. and Yan, T. A sample reference that does not exist, given so that the list has several entries of different length. Sample Journal of Sample Studies, 1(1):1-2, 2026.",
].forEach((r, i) => para(`[${i + 1}]  ${r}`, { size: 9.5, lead: 13.5, gap: 5, indent: 18 }));

// ───── Highlights left in the sample, as a reader would have made them ─────
/** How many of these words the line ends (or starts) with. */
const endsWith = (l, ws) => { for (let k = ws.length; k > 0; k--) if (l.text.endsWith(ws.slice(0, k).join(" "))) return k; return 0; };
const startsWith = (l, ws) => { for (let k = ws.length; k > 0; k--) if (l.text.startsWith(ws.slice(0, k).join(" "))) return k; return 0; };
/** A highlight over a phrase of the laid-out text, wherever it is and across as many lines as it takes. */
function highlight(phrase, contents = "", color = [1, .85, .2]) {
  const words = phrase.split(" ");
  // The line the phrase starts on: all of it there, or (shorter) the most of its first words at the line's end.
  let pageIndex = -1, li = -1, best = words.length > 1 ? 2 : 1;
  for (let best0 = best; pageIndex < 0 && best0 >= 1; best0--) {
    pages.forEach((p, pi) => p.lines.forEach((l, i) => {
      const k = l.text.includes(words.join(" ")) ? words.length : endsWith(l, words);
      if (k >= best0 && pageIndex < 0) { pageIndex = pi; li = i; }
    }));
    best = best0;
  }
  if (pageIndex < 0) throw new Error(`No line with "${phrase}"`);
  const lines = pages[pageIndex].lines;
  const quads = [];
  const quad = (l, from, to) => {
    const x1 = l.x + width(l.text.slice(0, from), l.font, l.size), x2 = l.x + width(l.text.slice(0, to), l.font, l.size);
    const y1 = l.y - l.size * .22, y2 = l.y + l.size * .78;
    quads.push([n(x1), n(y1), n(x2), n(y1), n(x2), n(y2), n(x1), n(y2)]);
  };
  for (let i = li, rest = words; rest.length && i < lines.length; i++) {
    const l = lines[i];
    const whole = l.text.indexOf(rest.join(" "));
    if (whole >= 0) { quad(l, whole, whole + rest.join(" ").length); rest = []; break; }
    // The phrase runs on past the end of this line: the next ones start with what is left.
    const k = quads.length ? startsWith(l, rest) : endsWith(l, rest);
    if (!k) throw new Error(`"${rest.join(" ")}" is not where it was found, page ${pageIndex + 1} line ${i + 1}`);
    const part = rest.slice(0, k).join(" ");
    quad(l, quads.length ? 0 : l.text.lastIndexOf(part), quads.length ? part.length : l.text.length);
    rest = rest.slice(k);
  }
  const [x1, y1, x2, y2] = [Math.min(...quads.map((q) => q[0])), Math.min(...quads.map((q) => q[1])), Math.max(...quads.map((q) => q[2])), Math.max(...quads.map((q) => q[5]))];
  pages[pageIndex].anns.push(`<< /Type /Annot /Subtype /Highlight /Rect [${n(x1)} ${n(y1)} ${n(x2)} ${n(y2)}] /QuadPoints [${quads.flat().join(" ")}] /Contents (${esc(contents)}) /T (Sample reader) /Subj (/Highlight) /C [${color.join(" ")}] >>`);
}
highlight("thin vessels are still lost", "The problem, in one line.");
highlight("a gate that is learned from the semantic features");
highlight("Attention is the most recent addition", "Compare with the gating idea.", [1, .55, .4]);

// ───── The file ─────
const objs = [];
const add = (body) => { objs.push(body); return objs.length; };
const names = ["Times-Roman", "Times-Bold", "Times-Italic", "Helvetica", "Helvetica-Bold", "Courier"];
names.forEach((name) => add(`<< /Type /Font /Subtype /Type1 /BaseFont /${name} /Encoding /WinAnsiEncoding >>`));
const catalog = add(""), pageTree = add(""), info = add("<< /Title (Semantic-Aware Fusion for High-Resolution Retinal Vessel Segmentation) /Author (Jun Chen and Tao Yan) /Creator (Folio dev/make-sample-pdf.mjs) >>");
const pageNums = pages.map((p) => {
  const annots = p.anns.map((a) => add(a));
  const stream = p.ops.join("\n");
  const content = add(`<< /Length ${stream.length} >>\nstream\n${stream}\nendstream`);
  return add(`<< /Type /Page /Parent ${pageTree} 0 R /MediaBox [0 0 ${W} ${H}] /Resources << /Font << ${names.map((_, i) => `/F${i + 1} ${i + 1} 0 R`).join(" ")} >> >> /Contents ${content} 0 R${annots.length ? ` /Annots [${annots.map((a) => a + " 0 R").join(" ")}]` : ""} >>`);
});
const root = add(""), items = outline.map(() => add(""));
const dest = (o) => `[${pageNums[o.page]} 0 R /XYZ null ${n(o.y)} null]`;
objs[root - 1] = `<< /Type /Outlines /First ${items[0]} 0 R /Last ${items[items.length - 1]} 0 R /Count ${items.length} >>`;
outline.forEach((o, i) => {
  objs[items[i] - 1] = `<< /Title (${esc(o.title)}) /Parent ${root} 0 R${i ? ` /Prev ${items[i - 1]} 0 R` : ""}${i < items.length - 1 ? ` /Next ${items[i + 1]} 0 R` : ""} /Dest ${dest(o)} >>`;
});
objs[catalog - 1] = `<< /Type /Catalog /Pages ${pageTree} 0 R /Outlines ${root} 0 R /PageMode /UseOutlines >>`;
objs[pageTree - 1] = `<< /Type /Pages /Kids [${pageNums.map((p) => p + " 0 R").join(" ")}] /Count ${pageNums.length} >>`;

let pdf = "%PDF-1.7\n%\xE2\xE3\xCF\xD3\n", offsets = [];
objs.forEach((body, i) => { offsets.push(pdf.length); pdf += `${i + 1} 0 obj\n${body}\nendobj\n`; });
const xref = pdf.length;
pdf += `xref\n0 ${objs.length + 1}\n0000000000 65535 f \n${offsets.map((o) => `${String(o).padStart(10, "0")} 00000 n \n`).join("")}trailer\n<< /Size ${objs.length + 1} /Root ${catalog} 0 R /Info ${info} 0 R >>\nstartxref\n${xref}\n%%EOF\n`;
writeFileSync(out, Buffer.from(pdf, "latin1"));
console.log(`wrote ${out}: ${pages.length} pages, ${outline.length} outline entries, ${pdf.length} bytes`);
