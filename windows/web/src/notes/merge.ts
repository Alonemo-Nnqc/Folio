// A note written in here while someone else (an agent, another window) wrote in it too: both changes are kept. The same
// as on the Mac (TextMerge.swift); both run shared/markdown/merge-cases.json.

/** The one stretch of `a` that is something else in `b`: `a` from…to is `text` there. */
export function change(a: string, b: string): { from: number; to: number; text: string } {
  const shorter = Math.min(a.length, b.length);
  let head = 0, tail = 0;
  while (head < shorter && a.charCodeAt(head) === b.charCodeAt(head)) head++;
  // Never between the two halves of one character.
  if (head > 0 && (a.charCodeAt(head - 1) & 0xfc00) === 0xd800) head--;
  while (tail < shorter - head && a.charCodeAt(a.length - 1 - tail) === b.charCodeAt(b.length - 1 - tail)) tail++;
  if (tail > 0 && (a.charCodeAt(a.length - tail) & 0xfc00) === 0xdc00) tail--;
  return { from: head, to: a.length - tail, text: b.slice(head, b.length - tail) };
}

/** `mine` and `theirs` both began as `base`. Where they changed the same words, `mine` stays. */
export function merged(base: string, mine: string, theirs: string): string {
  if (mine === base) return theirs;
  if (theirs === base || theirs === mine) return mine;
  const a = change(base, mine), b = change(base, theirs);
  const [first, second] = a.to <= b.from ? [a, b] : [b, a];
  if (first.to > second.from) return mine;
  let between = base.slice(first.to, second.from);
  // Both went on writing at the same place: on lines of their own.
  if (first.from === first.to && second.from === second.to && first.from === second.from && first.text && second.text && !first.text.endsWith("\n") && !second.text.startsWith("\n")) between = "\n";
  return base.slice(0, first.from) + first.text + between + second.text + base.slice(second.to);
}
