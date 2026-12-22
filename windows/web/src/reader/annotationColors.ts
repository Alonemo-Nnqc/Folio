/** One colour in a toolbar palette. `key` is a preset's name or "#RRGGBB". */
export interface BarColor { key: string; title: string; hex: string }

/** The annotation palette (5 columns, as in Zotero): preset keys where Folio has one, mixed hex colours otherwise. */
export const ANNOTATION_PALETTE: { key: string; hex: string }[] = [
  { key: "yellow", hex: "#FFD933" }, { key: "#FF8A70", hex: "#FF8A70" }, { key: "#FFB27A", hex: "#FFB27A" },
  { key: "#7CE0A0", hex: "#7CE0A0" }, { key: "#7CE0D4", hex: "#7CE0D4" },
  { key: "#B7D2FF", hex: "#B7D2FF" }, { key: "pink", hex: "#FF8CBF" }, { key: "#FFA9CC", hex: "#FFA9CC" },
  { key: "#FFC8C2", hex: "#FFC8C2" }, { key: "#F4C64E", hex: "#F4C64E" },
  { key: "#A9E28D", hex: "#A9E28D" }, { key: "#7E8FE6", hex: "#7E8FE6" }, { key: "#A5A4F2", hex: "#A5A4F2" },
  { key: "purple", hex: "#BF8CFF" }, { key: "#E4A8D8", hex: "#E4A8D8" },
  { key: "#F5C5D8", hex: "#F5C5D8" }, { key: "#23B7E8", hex: "#23B7E8" }, { key: "green", hex: "#73D966" },
  { key: "#B5D8AE", hex: "#B5D8AE" },
];

export interface PresetColor { key: string; title: string; hex: string }

/** A colour the settings can enable and give a meaning: the palette's, then the tools' own presets. */
export interface CatalogColor extends BarColor {
  name: string;
  key: string;
}

export interface AnnotationColorRule { enabled: boolean; meaning: string }

/** The author pdf.js reads back for an automatically translated reply (so it can be told from a reader's own note). */
export const AUTO_TRANSLATION_AUTHOR = "Folio 翻译";

/** The five colours that are always enabled and listed in 设置; the palette's other colours are added there first. */
const STANDARD_COLORS: { key: string; hex: string; name: string }[] = [
  { key: "yellow", hex: "#FFD933", name: "黄色" },
  { key: "green", hex: "#73D966", name: "绿色" },
  { key: "pink", hex: "#FF8CBF", name: "粉色" },
  { key: "purple", hex: "#BF8CFF", name: "紫色" },
  { key: "orange", hex: "#FF9E33", name: "橙色" },
];

export const isHex = (key: string | null | undefined): key is string => !!key && /^#[0-9a-f]{6}$/i.test(key);

export const isStandardColor = (hex: string) => STANDARD_COLORS.some((c) => c.hex === hex.toUpperCase());

/** The colour a key stands for, as uppercase "#RRGGBB". */
export function colorHex(key: string | null | undefined, presets: PresetColor[] = []): string {
  if (isHex(key)) return key.toUpperCase();
  if (!key) return "#FFD933";
  const preset = presets.find((c) => c.key === key);
  return (preset?.hex ?? "#FFD933").toUpperCase();
}

/** The five standard colours, named by Folio's presets. */
export function standardAnnotationColors(presets: PresetColor[] = []): CatalogColor[] {
  return STANDARD_COLORS.map((c) => {
    const preset = presets.find((p) => p.key === c.key) ?? presets.find((p) => p.hex.toUpperCase() === c.hex);
    const hex = (preset?.hex ?? c.hex).toUpperCase();
    return { key: c.key, hex, title: preset?.title ?? c.name, name: preset?.title ?? c.name };
  });
}

/** All colours the palettes use, once each: the 19-colour palette first, then presets it does not hold. */
export function annotationColorCatalog(presets: PresetColor[] = []): CatalogColor[] {
  const result: CatalogColor[] = [];
  const seen = new Set<string>();
  for (const p of ANNOTATION_PALETTE) {
    const hex = p.hex.toUpperCase();
    if (seen.has(hex)) continue;
    seen.add(hex);
    const preset = presets.find((c) => c.hex.toUpperCase() === hex);
    result.push({ key: p.key, hex, title: preset?.title ?? hex, name: preset?.title ?? hex });
  }
  for (const preset of presets) {
    const hex = preset.hex.toUpperCase();
    if (seen.has(hex)) continue;
    seen.add(hex);
    result.push({ key: preset.key, hex, title: preset.title, name: preset.title });
  }
  for (const c of standardAnnotationColors(presets)) {
    if (seen.has(c.hex)) continue;
    seen.add(c.hex);
    result.push(c);
  }
  return result;
}

/** A colour's rule. Standard colours are on unless turned off; the others only once added in 设置. */
export function colorRule(rules: Record<string, AnnotationColorRule> | undefined, hex: string): AnnotationColorRule {
  const key = hex.toUpperCase();
  const rule = rules?.[key];
  return { enabled: rule?.enabled ?? isStandardColor(key), meaning: rule?.meaning ?? "" };
}
