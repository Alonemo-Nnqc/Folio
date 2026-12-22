// Updating a message in place instead of replacing it: only what changed is touched, so a streamed answer does not
// flicker, a running step's spinner keeps turning, the pointer over a link keeps its shape, and a selection in the
// text already there survives the next words.

/** Classes the transcript adds for a moment (a message or a part moving in); a redraw keeps them until they end. */
const passing = new Set(["arriving", "fresh"]);

/** The HTML each part of a Markdown text was made from: a part whose HTML is the same is left alone. */
const madeFrom = new WeakMap<Element, string>();

/** Makes `from` look like `to`, reusing every node that has the same place and kind. New elements get `fresh`
 *  (a short fade in) when `animate` is set. `texts` are the Markdown texts of `to` (see messageHTML). */
export function morph(from: Element, to: Element, texts: string[][], animate: boolean): void {
  syncAttributes(from, to);
  const text = to.getAttribute("data-text");
  if (text !== null) morphParts(from, texts[Number(text)], animate);
  else morphChildren(from, to, texts, animate);
}

/** Puts the Markdown texts into a new element. */
export function fill(element: Element, texts: string[][]): void {
  for (const host of [element, ...element.querySelectorAll("[data-text]")]) {
    const text = host.getAttribute("data-text");
    if (text !== null) morphParts(host, texts[Number(text)], false);
  }
}

function morphParts(host: Element, parts: string[], animate: boolean): void {
  const olds = Array.from(host.children);
  parts.forEach((html, index) => {
    const old = olds[index];
    if (old && madeFrom.get(old) === html) return;
    const template = document.createElement("template");
    template.innerHTML = html;
    let next = template.content.firstElementChild!;
    if (template.content.childNodes.length !== 1) {
      next = document.createElement("div");
      next.append(template.content);
    }
    if (old && sameKind(old, next)) {
      morph(old, next, [], animate);
      madeFrom.set(old, html);
      return;
    }
    madeFrom.set(next, html);
    if (old) old.replaceWith(next);
    else {
      host.appendChild(next);
      if (animate) next.classList.add("fresh");
    }
  });
  for (const old of olds.slice(parts.length)) old.remove();
}

function syncAttributes(from: Element, to: Element): void {
  for (const { name } of Array.from(from.attributes)) {
    // Whether a disclosure is open is the reader's choice, not the data's.
    if (name === "open" && from.tagName === "DETAILS") continue;
    if (name === "class" && Array.from(from.classList).some((c) => passing.has(c))) continue;
    if (!to.hasAttribute(name)) from.removeAttribute(name);
  }
  for (const { name, value } of Array.from(to.attributes)) {
    if (name === "open" && from.tagName === "DETAILS") continue;
    if (name === "class") {
      const kept = Array.from(from.classList).filter((c) => passing.has(c) && !to.classList.contains(c));
      const next = kept.length ? `${value} ${kept.join(" ")}` : value;
      if (from.getAttribute("class") !== next) from.setAttribute("class", next);
      continue;
    }
    if (from.getAttribute(name) !== value) from.setAttribute(name, value);
  }
}

function sameKind(a: Node, b: Node): boolean {
  if (a.nodeType !== b.nodeType || a.nodeName !== b.nodeName) return false;
  if (a instanceof Element && b instanceof Element) {
    // Elements that stand for different things (another tool call, a citation of another page) are not reused.
    return a.getAttribute("data-key") === b.getAttribute("data-key");
  }
  return true;
}

/** Changes only what is different: setting the whole text would drop a selection in the words that stay. */
function setText(node: CharacterData, text: string): void {
  const old = node.data;
  if (old === text) return;
  let same = 0;
  while (same < old.length && old[same] === text[same]) same++;
  node.replaceData(same, old.length - same, text.slice(same));
}

function morphChildren(from: Node, to: Node, texts: string[][], animate: boolean): void {
  const olds = Array.from(from.childNodes);
  const news = Array.from(to.childNodes);
  news.forEach((next, index) => {
    const old = olds[index];
    if (next instanceof Element && (!old || !sameKind(old, next))) fill(next, texts);
    if (!old) {
      from.appendChild(next);
      if (animate && next instanceof HTMLElement) next.classList.add("fresh");
      return;
    }
    if (!sameKind(old, next)) {
      from.replaceChild(next, old);
      return;
    }
    if (old.nodeType !== Node.ELEMENT_NODE) {
      setText(old as CharacterData, next.nodeValue ?? "");
      return;
    }
    morph(old as Element, next as Element, texts, animate);
  });
  for (let index = olds.length - 1; index >= news.length; index--) olds[index].remove();
}
