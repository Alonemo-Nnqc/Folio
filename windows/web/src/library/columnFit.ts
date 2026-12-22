// How the list's columns share its width: always all of it, in whole pixels. The Mac's `ColumnFit.swift` is the same;
// both run shared/column-layout/cases.json.

export interface FitColumn {
  id: string;
  minimum: number;
  /** Its width until it is given another. */
  natural: number;
  /** Its texts are of any length (a venue, names): it makes use of more room. A year or a date does not. */
  elastic: boolean;
}

/** What was made of the widths by hand: of the other columns, and the title's share of the list at least. */
export interface ColumnChoice { widths: Record<string, number>; titleShare?: number }

export const TITLE = "title";
const TITLE_SHARE = 0.45;
/** A title this wide can be told from the others: for less, a column is left out. */
const READABLE_TITLE = 220;
/** Which columns stay when there is no room for all, the first ones longest. */
const IMPORTANCE = ["venue", "authors", "year", "source", "tags", "readStatus", "rating", "impactFactor", "journalRank", "type", "pages",
  "volume", "issue", "publisher", "doi", "citationKey", "fileCount", "dateModified", "dateAdded"];

const sum = (list: number[]) => list.reduce((a, b) => a + b, 0);
const round = (x: number) => Math.floor(x + 0.5);

/** `amount` in whole parts as the weights are to each other (smoothly: a little more amount is a little more of each). */
function portions(amount: number, weights: number[]): number[] {
  const total = sum(weights);
  if (!(total > 0)) return weights.map(() => 0);
  let seen = 0, given = 0;
  return weights.map((w) => {
    seen += w;
    const upTo = round((amount * seen) / total), part = upTo - given;
    given = upTo;
    return part;
  });
}

/** The least the title gets while the others can give way: what it was given, else enough to be read. */
const titleRoom = (choice: ColumnChoice, room: number) => (choice.titleShare === undefined ? Math.max(READABLE_TITLE, TITLE_SHARE * room) : choice.titleShare * room);
const wanted = (column: FitColumn, choice: ColumnChoice) => Math.max(column.minimum, round(choice.widths[column.id] ?? column.natural));

/** The columns there is room for beside a title that can be read (`gap`: between two columns). The least important ones are
 *  left out while the list is this narrow, `pinned` (the one just asked for) last. */
export function columnsThatFit(columns: FitColumn[], width: number, gap: number, pinned?: string): FitColumn[] {
  let shown = columns;
  const rank = (id: string) => (id === pinned ? -1 : IMPORTANCE.indexOf(id));
  while (shown.length > 1) {
    const room = width - gap * shown.length, others = shown.filter((c) => c.id !== TITLE);
    const title = shown.some((c) => c.id === TITLE) ? READABLE_TITLE : 0;
    if (sum(others.map((c) => c.minimum)) + Math.max(title, round(TITLE_SHARE * room)) <= room) break;
    const out = others.reduce((a, b) => (rank(b.id) > rank(a.id) ? b : a));
    shown = shown.filter((c) => c !== out);
  }
  return shown;
}

/** The widths in a list with `room` for them. The title has what the others leave, and at least its share: then the others
 *  give way in proportion to what they can, down to their minimum. */
export function fitColumns(columns: FitColumn[], room: number, choice: ColumnChoice): number[] {
  const others = columns.filter((c) => c.id !== TITLE), title = columns.find((c) => c.id === TITLE);
  const least = sum(others.map((c) => c.minimum)), wants = others.map((c) => wanted(c, choice));
  const share = Math.max(title?.minimum ?? 0, round(titleRoom(choice, room)));
  let forTitle = title ? Math.max(room - sum(wants), Math.min(share, room - least)) : 0;
  let widths: number[];
  if (title && forTitle < 60) {
    // Narrower than every minimum together.
    forTitle = 60;
    const kept = portions(Math.max(0, room - forTitle), others.map((c) => c.minimum));
    widths = others.map((_, i) => Math.max(20, kept[i]));
  } else {
    const less = portions(sum(wants) - (room - forTitle), others.map((c, i) => wants[i] - c.minimum));
    widths = wants.map((w, i) => w - less[i]);
  }
  let next = 0;
  return columns.map((c) => (c.id === TITLE ? Math.max(60, room - sum(widths)) : widths[next++]));
}

/** The right edge of a column moved by `by`, from the widths the drag began with. What it gains or loses is taken from, or goes
 *  to, the columns after it whose texts are of any length, so that the edge is under the pointer; where there is none (the
 *  last ones are a year, a date), the title's. No column is left with room it has no use for. */
export function resizeColumn(columns: FitColumn[], start: number[], index: number, by: number): number[] {
  const widths = [...start], title = columns.findIndex((c) => c.id === TITLE);
  const after = columns.map((_, i) => i).filter((i) => i > index), before = columns.map((_, i) => i).filter((i) => i < index);
  const elastic = (i: number) => columns[i].elastic, spare = (i: number) => Math.max(0, start[i] - columns[i].minimum);
  if (by > 0) {
    let left = by;
    for (const group of [after.filter(elastic), before.filter((i) => i === title), before.filter((i) => i !== title && elastic(i)), after.filter((i) => !elastic(i))]) {
      const take = Math.min(left, sum(group.map(spare)));
      portions(take, group.map(spare)).forEach((part, k) => { widths[group[k]] -= part; });
      left -= take;
    }
    widths[index] += by - left;
  } else if (by < 0) {
    let left = Math.min(-by, spare(index));
    widths[index] -= left;
    // First what they lack themselves.
    const lacks = (i: number) => Math.max(0, columns[i].natural - start[i]);
    const back = Math.min(left, sum(after.map(lacks)));
    portions(back, after.map(lacks)).forEach((part, k) => { widths[after[k]] += part; });
    left -= back;
    const takers = after.some(elastic) ? after.filter(elastic) : title >= 0 && title < index ? [title] : after;
    portions(left, takers.map((i) => columns[i].natural)).forEach((part, k) => { widths[takers[k]] += part; });
  }
  return widths;
}

/** What to keep of a drag from `start` to `end`: these widths in this list, and what they stand for in a wider or a narrower one. */
export function choiceAfter(columns: FitColumn[], start: number[], end: number[], room: number, choice: ColumnChoice): ColumnChoice {
  const widths = { ...choice.widths };
  const others = columns.map((_, i) => i).filter((i) => columns[i].id !== TITLE), title = columns.findIndex((c) => c.id === TITLE);
  // How far the others were squeezed.
  const full = sum(others.map((i) => wanted(columns[i], choice) - columns[i].minimum)), had = sum(others.map((i) => start[i] - columns[i].minimum));
  const squeeze = full > had && had > 0 ? had / full : 1;
  for (const i of others) {
    if (end[i] === start[i]) continue;
    const { id, minimum, natural, elastic } = columns[i];
    widths[id] = Math.max(end[i], Math.min(minimum + (end[i] - minimum) / squeeze, elastic ? natural * 2 : natural));
  }
  let titleShare = choice.titleShare;
  if (title >= 0 && end[title] !== start[title] && (squeeze < 1 || end[title] < titleRoom(choice, room))) titleShare = end[title] / room;
  return titleShare === undefined ? { widths } : { widths, titleShare };
}

/** Widths kept by an earlier version. It gave the last columns all the room others left, so a date's or a year's says little. */
export function choiceFromEarlier(columns: FitColumn[], widths: Record<string, number>): ColumnChoice {
  const kept: Record<string, number> = {};
  for (const c of columns) {
    const width = widths[c.id];
    if (c.id !== TITLE && c.elastic && width > 0 && round(width) !== c.natural) kept[c.id] = Math.min(Math.max(width, c.minimum), c.natural * 2);
  }
  return { widths: kept };
}
