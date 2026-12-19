/** Where 标记工具栏 lies over the pages (as MarkupBarPlacement on macOS). */
export type MarkupPlace = "top" | "left";

/** Where the bar goes when it is let go with the pointer at (x, y) from the top left corner of the pages' area: the side it
 *  is near, or null, back to where it was. The left third of the pages is near the left. `barLeft`: how far the bar's own
 *  left end is from the left edge, lying as it was when it was taken hold of — pushed against the edge, the bar is at that
 *  side wherever it is held. `now`: the side it would go to so far; it keeps to it until another is clearly nearer, so that
 *  it does not turn back and forth on the line between them. */
export function nearPlace(x: number, y: number, barLeft: number, width: number, height: number, now: MarkupPlace | null = null): MarkupPlace | null {
  // At rest the bar is held about 30 pixels from its side: that much is no distance.
  const fromLeft = Math.max(0, x - 30) / Math.max(60, Math.min(300, width * 0.34) - 30);
  const fromTop = Math.max(0, y - 30) / Math.max(60, Math.min(170, height * 0.28) - 30);
  if (barLeft < 24 && (now !== "top" || fromTop > 0.35 || barLeft < -12)) return "left";
  const left = fromLeft <= (now === "left" ? 1.12 : 1), top = fromTop <= (now === "top" ? 1.12 : 1);
  if (!left) return top ? "top" : null;
  if (!top) return "left";
  if (now && Math.abs(fromLeft - fromTop) < 0.15) return now;
  return fromLeft < fromTop ? "left" : "top";
}

/** A spring let go of (as MarkupSpring on macOS): how long one swing takes, in seconds, and how soon it dies down. */
export interface Spring { response: number; damping: number }
export const LANDING: Spring = { response: 0.42, damping: 0.62 };
export const TURNING: Spring = { response: 0.34, damping: 0.86 };

/** How far it still is from its rest after `time` seconds, `velocity` in pixels a second: a little past it once on the way. */
export function springOffset({ response, damping }: Spring, start: number, velocity: number, time: number): number {
  const frequency = (2 * Math.PI) / response, swing = frequency * Math.sqrt(1 - damping * damping);
  const side = (velocity + damping * frequency * start) / swing;
  return Math.exp(-damping * frequency * time) * (start * Math.cos(swing * time) + side * Math.sin(swing * time));
}

/** When nothing of it can be seen any more, in seconds. */
export function springTime({ response, damping }: Spring, start: number, velocity: number): number {
  const frequency = (2 * Math.PI) / response, most = Math.abs(start) + Math.abs(velocity) / frequency;
  return most < 0.25 ? 0 : Math.min(1.4, Math.log(most / 0.25) / (damping * frequency));
}
