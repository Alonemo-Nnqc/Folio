// Folio's themes (设置 ▸ 通用 ▸ 外观 ▸ 主题): one set of components, each theme its own colours. A theme is a stylesheet
// that defines the tokens of styles.css anew for light and dark; store.ts applies the chosen one as data-skin on <html>,
// while data-theme stays the light / dark setting. Default has no file of its own: it is styles.css as it is.
// A new theme: write its stylesheet next to this file, import it below, and add it to THEMES with its card's colours.
import "./chooser.css";
import "./minimal.css";
import "./nord.css";

export interface Theme {
  id: string;
  /** In the list: a key of the string catalogs (brand names are their own translation). */
  name: string;
  /** The card in the list, in each look: the ground, the sidebar, a line of text and the accent. */
  card: { light: Card; dark: Card };
}
export interface Card { ground: string; sidebar: string; text: string; accent: string }

export const THEMES: Theme[] = [
  { id: "default", name: "默认", card: {
    light: { ground: "#fcfcfd", sidebar: "#f3f3f5", text: "#1d1d1f", accent: "#007aff" },
    dark: { ground: "#1d1d1f", sidebar: "#242426", text: "#f5f5f7", accent: "#0a84ff" },
  } },
  { id: "minimal", name: "Minimal", card: {
    light: { ground: "#ffffff", sidebar: "#f6f7f8", text: "#24272b", accent: "#52749a" },
    dark: { ground: "#1b1d21", sidebar: "#17191c", text: "#e3e5e8", accent: "#8dafd0" },
  } },
  { id: "nord", name: "Nord", card: {
    light: { ground: "#eceff4", sidebar: "#e5e9f0", text: "#2e3440", accent: "#5e81ac" },
    dark: { ground: "#2e3440", sidebar: "#3b4252", text: "#eceff4", accent: "#88c0d0" },
  } },
];

/** The theme a setting names; anything else (never set, since removed, misspelt) is Default. */
export function themeOf(id: unknown): Theme {
  return THEMES.find((t) => t.id === id) ?? THEMES[0];
}
