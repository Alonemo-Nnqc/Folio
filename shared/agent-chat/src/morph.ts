// Updating a message in place instead of replacing it: only what changed is touched, so a streamed answer does not
// flicker, a running step's spinner keeps turning, the pointer over a link keeps its shape, and a selection in the
// text already there survives the next words.

/** Classes the transcript adds for a moment (a message or a part moving in); a redraw keeps them until they end. */
const passing = new Set(["arriving", "fresh"]);

/** Makes `from` look like `to`, reusing every node that has the same place and kind. New elements get `fresh`
 *  (a short fade in) when `animate` is set. */
export function morph(from: Element, to: Element, animate: boolean): void {
  syncAttributes(from, to);
  morphChildren(from, to, animate);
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

function morphChildren(from: Node, to: Node, animate: boolean): void {
  const olds = Array.from(from.childNodes);
  const news = Array.from(to.childNodes);
  news.forEach((next, index) => {
    const old = olds[index];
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
      if (old.nodeValue !== next.nodeValue) old.nodeValue = next.nodeValue;
      return;
    }
    morph(old as Element, next as Element, animate);
  });
  for (let index = olds.length - 1; index >= news.length; index--) olds[index].remove();
}
