// What an answer becomes in a note or on the clipboard (CHAT-09): the answer itself (not the narration before the
// agent's last step, nor its thinking, nor the offers of more help at its end), page citations as links that open the
// page at the quoted words, and math as LaTeX, which the note editors typeset.
import { citationPattern, citedPlaces } from "./markdown";
import { figureMarkdown, parseFigure } from "./figure";
import type { Message, Paper } from "./types";

/** The answer's own words: the text after the agent's last step (tool call, card, plan), else all of its text. */
export function answerText(message: Message): string {
  const blocks = message.blocks;
  let start = 0;
  blocks.forEach((block, index) => {
    if (block.type !== "text" && block.type !== "thought" && block.type !== "error" && block.type !== "stopped") start = index + 1;
  });
  const pick = (from: number) => blocks.slice(from).filter((b) => b.type === "text").map((b) => (b as { text: string }).text.trim()).filter(Boolean);
  const tail = pick(start);
  return (tail.length ? tail : pick(0)).join("\n\n");
}

/** The page a figure was found on, by its block's id, when that is known. */
export type FigurePage = (id: string) => number | undefined;

/** Markdown for a note: the answer without its closing offers, citations as links to the page and the quoted words
 *  (`folio://open?item=…&page=…&quote=…`), math as the agent wrote it (`unicodeMath`: as Unicode text instead). */
export function noteMarkdown(message: Message, papers: Paper[], options: { unicodeMath?: boolean; figurePage?: FigurePage } = {}): string {
  const text = citationsToLinks(withoutFigureBlocks(withoutOffers(answerText(message)), options.figurePage), papers);
  return options.unicodeMath ? mathToText(text) : text.trim();
}

/** Text for the clipboard: the answer, citations as plain "[p.5]", math left as the agent wrote it. */
export function clipboardText(message: Message, figurePage?: FigurePage): string {
  return withoutFigureBlocks(answerText(message), figurePage).replace(citationPattern, (citation) => {
    const places = citedPlaces(citation);
    return `[${places.map((p, i) => `${p.label && p.label !== places[i - 1]?.label ? p.label + " " : ""}p.${p.page}`).join(", ")}]`;
  });
}

function citationsToLinks(text: string, papers: Paper[]): string {
  return text.replace(citationPattern, (citation) => citedPlaces(citation).map(({ label, page, quote }) => {
    const paper = label ? papers.find((p) => p.label.toLowerCase() === label.toLowerCase()) : papers[0];
    const shown = `${label && papers.length > 1 ? label + " " : ""}p.${page}`;
    if (!paper) return `[${shown}]`;
    // Parentheses too: a ")" would end the Markdown link.
    const words = quote ? `&quote=${encodeURIComponent(quote).replace(/[()]/g, (c) => "%" + c.charCodeAt(0).toString(16).toUpperCase())}` : "";
    return `[${shown}](folio://open?item=${encodeURIComponent(paper.itemId)}&page=${page}${words})`;
  }).join(" "));
}

/** A figure tour's block as text: the figure, its page (a citation) and its parts as a numbered list. */
function withoutFigureBlocks(markdown: string, figurePage?: FigurePage): string {
  return markdown.replace(/```folio-figure[^\n]*\n([\s\S]*?)```/g, (all, body: string) => {
    const spec = parseFigure(body);
    return spec ? figureMarkdown(spec, (page) => `[${spec.paper ? spec.paper + " " : ""}p.${page}]`, figurePage?.(spec.id)) : all;
  });
}

// The start of a closing offer: "如果你想进一步深挖，我可以帮你：", "需要我画一张图吗？", "If you'd like, I can…".
const offerStart = new RegExp([
  String.raw`^(?:如果|若|假如)(?:你|您)?(?:还)?(?:想|愿意|需要|希望|感兴趣|有兴趣)`,
  String.raw`^(?:需要|要不要|是否需要|想不想|想要)(?:我|的话)`,
  String.raw`^(?:我|也)?(?:还)?可以(?:继续|进一步|再|帮你|为你|给你|接着)`,
  String.raw`^(?:你|您)(?:还)?可以(?:让我|告诉我|继续问)`,
  String.raw`^(?:如需|如有需要|有需要的话|欢迎继续|下一步(?:我|可以))`,
  String.raw`^(?:If you(?:'d| would)? like|If you want|If (?:it(?:'s| is)|that(?:'s| is)) helpful|Would you like|Do you want|Want me to|Let me know|I can also|I could also|Happy to|Shall I|Should I)`,
].join("|"), "i");

/** The answer without the offers of further help agents put at the end (and the rule or list that goes with them). */
export function withoutOffers(markdown: string): string {
  const paragraphs = markdown.trimEnd().split(/\n{2,}/);
  // Look at the last few paragraphs only: an offer is the answer's tail, followed at most by its list of options.
  for (let index = Math.max(0, paragraphs.length - 4); index < paragraphs.length; index++) {
    const plain = paragraphs[index].replace(/^[>#*_\s-]+/, "").replace(/^\*\*|\*\*$/g, "").trim();
    if (!offerStart.test(plain)) continue;
    const after = paragraphs.slice(index + 1);
    // Only options (a list) or another short line of offer may follow.
    if (!after.every((p) => /^\s*(?:[-*+]|\d+[.)])\s/.test(p) || offerStart.test(p.trim()) || p.trim().length < 40)) continue;
    let kept = paragraphs.slice(0, index);
    while (kept.length && /^\s*(?:-{3,}|\*{3,}|_{3,})\s*$/.test(kept[kept.length - 1])) kept = kept.slice(0, -1);
    return kept.length ? kept.join("\n\n") : markdown;
  }
  return markdown;
}

/** `$…$`, `$$…$$`, `\(…\)` and `\[…\]` as Unicode text; code spans and blocks are left alone. */
export function mathToText(markdown: string): string {
  const parts = markdown.split(/(```[\s\S]*?```|`[^`\n]*`)/g);
  return parts.map((part, index) => {
    if (index % 2 === 1) return part;
    return part
      .replace(/\$\$([\s\S]+?)\$\$/g, (_m, tex: string) => `\n\n${latexToUnicode(tex)}\n\n`)
      .replace(/\\\[([\s\S]+?)\\\]/g, (_m, tex: string) => `\n\n${latexToUnicode(tex)}\n\n`)
      .replace(/\\\(([\s\S]+?)\\\)/g, (_m, tex: string) => latexToUnicode(tex))
      .replace(/(^|[^\\$])\$([^$\n]+?)\$(?!\d)/g, (_m, before: string, tex: string) => before + latexToUnicode(tex))
      .replace(/\n{3,}/g, "\n\n");
  }).join("").trim();
}

const SYMBOLS: Record<string, string> = {
  alpha: "α", beta: "β", gamma: "γ", delta: "δ", epsilon: "ε", varepsilon: "ε", zeta: "ζ", eta: "η", theta: "θ", vartheta: "ϑ",
  iota: "ι", kappa: "κ", lambda: "λ", mu: "μ", nu: "ν", xi: "ξ", pi: "π", rho: "ρ", sigma: "σ", tau: "τ", upsilon: "υ",
  phi: "φ", varphi: "φ", chi: "χ", psi: "ψ", omega: "ω", Gamma: "Γ", Delta: "Δ", Theta: "Θ", Lambda: "Λ", Xi: "Ξ", Pi: "Π",
  Sigma: "Σ", Phi: "Φ", Psi: "Ψ", Omega: "Ω",
  cdot: "·", times: "×", div: "÷", pm: "±", mp: "∓", le: "≤", leq: "≤", ge: "≥", geq: "≥", neq: "≠", ne: "≠", approx: "≈",
  equiv: "≡", sim: "∼", simeq: "≃", propto: "∝", infty: "∞", sum: "∑", prod: "∏", int: "∫", oint: "∮", partial: "∂",
  nabla: "∇", in: "∈", notin: "∉", subset: "⊂", subseteq: "⊆", supset: "⊃", cup: "∪", cap: "∩", forall: "∀", exists: "∃",
  to: "→", rightarrow: "→", leftarrow: "←", Rightarrow: "⇒", Leftarrow: "⇐", leftrightarrow: "↔", Leftrightarrow: "⇔",
  mapsto: "↦", ldots: "…", cdots: "⋯", dots: "…", vdots: "⋮", ddots: "⋱", top: "⊤", bot: "⊥", circ: "∘", odot: "⊙",
  oplus: "⊕", otimes: "⊗", star: "⋆", ast: "∗", mid: "|", vert: "|", Vert: "‖", lVert: "‖", rVert: "‖", lvert: "|", rvert: "|",
  langle: "⟨", rangle: "⟩", lceil: "⌈", rceil: "⌉", lfloor: "⌊", rfloor: "⌋", neg: "¬", land: "∧", lor: "∨", wedge: "∧",
  vee: "∨", emptyset: "∅", varnothing: "∅", ell: "ℓ", hbar: "ℏ", prime: "′", degree: "°", angle: "∠", triangle: "△",
  quad: "  ", qquad: "    ", ",": " ", ";": " ", ":": " ", "!": "", " ": " ", "{": "{", "}": "}", "%": "%", "_": "_", "&": "&", "#": "#",
  log: "log", ln: "ln", exp: "exp", sin: "sin", cos: "cos", tan: "tan", max: "max", min: "min", arg: "arg", argmax: "argmax",
  argmin: "argmin", lim: "lim", sup: "sup", inf: "inf", det: "det", dim: "dim", ker: "ker", Pr: "Pr", softmax: "softmax",
};
const SUPER: Record<string, string> = {
  "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹", "+": "⁺", "-": "⁻", "=": "⁼",
  "(": "⁽", ")": "⁾", a: "ᵃ", b: "ᵇ", c: "ᶜ", d: "ᵈ", e: "ᵉ", f: "ᶠ", g: "ᵍ", h: "ʰ", i: "ⁱ", j: "ʲ", k: "ᵏ", l: "ˡ", m: "ᵐ",
  n: "ⁿ", o: "ᵒ", p: "ᵖ", r: "ʳ", s: "ˢ", t: "ᵗ", u: "ᵘ", v: "ᵛ", w: "ʷ", x: "ˣ", y: "ʸ", z: "ᶻ", T: "ᵀ", ",": "˒", "'": "′",
  "*": "*", "⊤": "ᵀ", " ": "",
};
const SUB: Record<string, string> = {
  "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄", "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉", "+": "₊", "-": "₋", "=": "₌",
  "(": "₍", ")": "₎", a: "ₐ", e: "ₑ", h: "ₕ", i: "ᵢ", j: "ⱼ", k: "ₖ", l: "ₗ", m: "ₘ", n: "ₙ", o: "ₒ", p: "ₚ", r: "ᵣ", s: "ₛ",
  t: "ₜ", u: "ᵤ", v: "ᵥ", x: "ₓ", ",": "﹐", " ": "",
};
const BLACKBOARD: Record<string, string> = { R: "ℝ", N: "ℕ", Z: "ℤ", Q: "ℚ", C: "ℂ", E: "𝔼", P: "ℙ" };
const SCRIPT: Record<string, string> = {
  A: "𝒜", B: "ℬ", C: "𝒞", D: "𝒟", E: "ℰ", F: "ℱ", G: "𝒢", H: "ℋ", I: "ℐ", J: "𝒥", K: "𝒦", L: "ℒ", M: "ℳ", N: "𝒩",
  O: "𝒪", P: "𝒫", Q: "𝒬", R: "ℛ", S: "𝒮", T: "𝒯", U: "𝒰", V: "𝒱", W: "𝒲", X: "𝒳", Y: "𝒴", Z: "𝒵",
};
const ACCENTS: Record<string, string> = { hat: "̂", widehat: "̂", bar: "̄", overline: "̅", tilde: "̃", widetilde: "̃", vec: "⃗", dot: "̇", ddot: "̈" };

/** LaTeX as close as Unicode text gets: Greek letters and symbols, super- and subscripts, a/b for fractions, √(x). */
export function latexToUnicode(tex: string): string {
  let at = 0;
  const source = tex.trim();

  /** One term (letters, digits, scripts, a root): needs no brackets after √ or around a fraction's part. */
  function simple(text: string): boolean {
    return text.length > 0 && !/[\s+\-−*/=<>≤≥,;:|()[\]{}]/u.test(text);
  }

  function group(): string {
    while (source[at] === " ") at++;
    if (source[at] === "{") {
      at++;
      const out = sequence("}");
      at++;
      return out;
    }
    return atom();
  }

  function atom(): string {
    const c = source[at];
    if (c === undefined) return "";
    if (c === "\\") return command();
    at++;
    if (c === "~") return " ";
    return c;
  }

  function script(text: string, table: Record<string, string>, marker: string): string {
    const plain = text.trim();
    if (plain && [...plain].every((ch) => table[ch] !== undefined)) return [...plain].map((ch) => table[ch]).join("");
    return plain.length === 1 ? `${marker}${plain}` : `${marker}(${plain})`;
  }

  function command(): string {
    at++;
    const match = /^([A-Za-z]+|.)/.exec(source.slice(at));
    if (!match) return "";
    const name = match[1];
    at += name.length;
    switch (name) {
      case "frac": case "dfrac": case "tfrac": {
        const top = group(), bottom = group();
        const wrap = (s: string) => (simple(s) ? s : `(${s})`);
        return `${wrap(top)}/${wrap(bottom)}`;
      }
      case "sqrt": {
        let degree = "";
        if (source[at] === "[") {
          const end = source.indexOf("]", at);
          degree = source.slice(at + 1, end);
          at = end + 1;
        }
        const body = group();
        const root = degree === "3" ? "∛" : degree === "4" ? "∜" : (degree ? script(degree, SUPER, "^") : "") + "√";
        return simple(body) ? root + body : `${root}(${body})`;
      }
      case "text": case "textrm": case "mathrm": case "operatorname": case "mathit": case "textit": case "textbf": case "mathbf":
      case "boldsymbol": case "mathsf": case "mathtt": case "emph":
        return group();
      case "mathbb": return [...group()].map((ch) => BLACKBOARD[ch] ?? ch).join("");
      case "mathcal": case "mathscr": return [...group()].map((ch) => SCRIPT[ch] ?? ch).join("");
      case "left": case "right": case "big": case "Big": case "bigg": case "Bigg": case "bigl": case "bigr": case "Bigl": case "Bigr":
      case "displaystyle": case "textstyle": case "limits": case "nolimits":
        return source[at] === "." ? (at++, "") : "";
      case "begin": case "end": group(); return name === "end" ? "" : "";
      case "\\": return "; ";
    }
    if (ACCENTS[name]) return group() + ACCENTS[name];
    return SYMBOLS[name] ?? name;
  }

  function sequence(until?: string): string {
    let out = "";
    while (at < source.length && source[at] !== until) {
      const c = source[at];
      if (c === "^" || c === "_") {
        at++;
        out += script(group(), c === "^" ? SUPER : SUB, c);
      } else if (c === "{") {
        out += group();
      } else if (c === "&") {
        at++;
        out += " ";
      } else {
        out += atom();
      }
    }
    return out;
  }

  return sequence().replace(/[ \t]{2,}/g, " ").trim();
}
