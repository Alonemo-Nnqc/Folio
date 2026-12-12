// Small line icons (16 px, currentColor), close to SF Symbols / Lucide so they sit well in both apps.
import type { ToolKind } from "./types";

const svg = (body: string) =>
  `<svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${body}</svg>`;

export const icons = {
  read: svg('<path d="M3 2.5h6.5L13 6v7.5H3z"/><path d="M9.5 2.5V6H13"/><path d="M5.5 9h5M5.5 11.5h3.5"/>'),
  search: svg('<circle cx="7" cy="7" r="4.2"/><path d="m10.2 10.2 3.3 3.3"/>'),
  edit: svg('<path d="M10.5 2.8 13.2 5.5 6 12.7l-3.3.6.6-3.3z"/>'),
  execute: svg('<rect x="2" y="3" width="12" height="10" rx="2"/><path d="m4.8 6.5 2 1.6-2 1.6M8.5 10h2.7"/>'),
  fetch: svg('<circle cx="8" cy="8" r="5.5"/><path d="M2.5 8h11M8 2.5c1.6 1.7 2.4 3.5 2.4 5.5S9.6 11.8 8 13.5C6.4 11.8 5.6 10 5.6 8S6.4 4.2 8 2.5z"/>'),
  think: svg('<path d="M6 13h4M6.5 11h3c.2-1.3 2.5-2.4 2.5-5a4 4 0 0 0-8 0c0 2.6 2.3 3.7 2.5 5z"/>'),
  other: svg('<path d="M9.8 2.5a3 3 0 0 0-3.4 4L2.8 10.1a1.4 1.4 0 0 0 2 2l3.6-3.6a3 3 0 0 0 4-3.4l-1.8 1.8-1.7-.4-.4-1.7z"/>'),
  check: svg('<path d="m3.5 8.3 2.8 2.7 6.2-6.3"/>'),
  cross: svg('<path d="m4.5 4.5 7 7M11.5 4.5l-7 7"/>'),
  chevron: svg('<path d="m6 4 4 4-4 4"/>'),
  copy: svg('<rect x="5.5" y="5.5" width="8" height="8" rx="1.5"/><path d="M10.5 5.5V4A1.5 1.5 0 0 0 9 2.5H4A1.5 1.5 0 0 0 2.5 4v5A1.5 1.5 0 0 0 4 10.5h1.5"/>'),
  note: svg('<path d="M3 2.5h10v8l-3 3H3z"/><path d="M10 13.5v-3h3M5.5 6h5M5.5 8.5h3"/>'),
  warning: svg('<path d="M8 2.5 14 13H2z"/><path d="M8 6.5v3M8 11.3v.2"/>'),
  shield: svg('<path d="M8 2 13 4v4c0 3-2.2 5-5 6-2.8-1-5-3-5-6V4z"/>'),
  arrowDown: svg('<path d="M8 3v10M4 9l4 4 4-4"/>'),
  plus: svg('<path d="M8 3.5v9M3.5 8h9"/>'),
};

/** The system's activity indicator: eight spokes, the brightest going round (turned by CSS in eight steps). */
export const activity = `<svg class="activity" viewBox="0 0 16 16" width="13" height="13" aria-hidden="true">${
  Array.from({ length: 8 }, (_, i) => `<line x1="8" y1="1.75" x2="8" y2="4.6" transform="rotate(${i * 45} 8 8)" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" opacity="${(1 - i * 0.1).toFixed(2)}"/>`).join("")
}</svg>`;

/** Opens the figure on its canvas: two arrows out to the corners. */
export const expandIcon = svg('<path d="M9.5 2.5h4v4M13.5 2.5 9 7M6.5 13.5h-4v-4M2.5 13.5 7 9"/>');

export function toolIcon(kind: ToolKind): string {
  switch (kind) {
    case "read": return icons.read;
    case "search": return icons.search;
    case "edit": case "delete": case "move": return icons.edit;
    case "execute": return icons.execute;
    case "fetch": return icons.fetch;
    case "think": return icons.think;
    default: return icons.other;
  }
}
