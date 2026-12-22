import { useEffect, useState } from "react";
import { ChevronLeft, Plus, Trash2 } from "lucide-react";
import { t } from "../i18n";
import { setSetting, useStore } from "../store";
import { Switch } from "../ui/controls";
import { annotationColorCatalog, colorRule, standardAnnotationColors, type AnnotationColorRule, type CatalogColor } from "../reader/annotationColors";

function ColorRow({ color, rule, last, save, remove }: {
  color: CatalogColor; rule: AnnotationColorRule; last: boolean; save: (patch: Partial<AnnotationColorRule>) => void;
  remove?: { disabled: boolean; remove: () => void };
}) {
  const [meaning, setMeaning] = useState(rule.meaning);
  useEffect(() => setMeaning(rule.meaning), [rule.meaning]);
  const commit = () => {
    const next = meaning.trim();
    if (next !== rule.meaning) save({ meaning: next });
    setMeaning(next);
  };
  return (
    <div className={`annotation-color-row${remove ? " has-remove" : ""}`}>
      <span className="annotation-color-dot" style={{ background: color.hex }} aria-hidden />
      <div className="annotation-color-name">
        <span>{color.name}</span>
        {color.name.toUpperCase() !== color.hex && <span className="mono secondary">{color.hex}</span>}
      </div>
      <Switch on={rule.enabled} disabled={last} title={last ? t("至少保留一种启用的颜色") : undefined} onChange={(v) => save({ enabled: v })} />
      {remove && (
        <button type="button" className="annotation-color-remove" disabled={remove.disabled}
          title={remove.disabled ? t("至少保留一种启用的颜色") : t("移除")} aria-label={t("移除")} onClick={remove.remove}>
          <Trash2 size={13} />
        </button>
      )}
      <input className="field annotation-color-meaning" value={meaning} placeholder={t("含义（如：定义、疑问）")} spellCheck={false}
        onChange={(e) => setMeaning(e.target.value)} onBlur={commit}
        onKeyDown={(e) => { e.stopPropagation(); if (e.key === "Enter") (e.target as HTMLInputElement).blur(); }} />
    </div>
  );
}

/** 设置 ▸ 阅读 ▸ 工具条 ▸ 批注颜色与含义: the five standard colours, plus any others added from the 其他颜色 view. */
export function AnnotationColorSettings() {
  const presets = useStore((x) => x.statics.annotationColors);
  const rules = useStore((x) => x.settings.annotationColorSettings) ?? {};
  const [view, setView] = useState<"standard" | "more">("standard");
  const catalog = annotationColorCatalog(presets);
  const standard = standardAnnotationColors(presets);
  const standardHex = new Set(standard.map((c) => c.hex));
  const extras = catalog.filter((c) => !standardHex.has(c.hex));
  const added = extras.filter((c) => Object.keys(rules).some((k) => k.toUpperCase() === c.hex));
  const enabled = catalog.filter((c) => colorRule(rules, c.hex).enabled).length;
  const has = (hex: string) => Object.keys(rules).some((k) => k.toUpperCase() === hex);
  const save = (hex: string, patch: Partial<AnnotationColorRule>) => {
    const key = hex.toUpperCase();
    const next = { ...rules };
    for (const k of Object.keys(next)) if (k.toUpperCase() === key) delete next[k];
    setSetting("annotationColorSettings", { ...next, [key]: { ...colorRule(rules, key), ...patch } });
  };
  const remove = (hex: string) => {
    const key = hex.toUpperCase();
    const next = { ...rules };
    for (const k of Object.keys(next)) if (k.toUpperCase() === key) delete next[k];
    setSetting("annotationColorSettings", next);
  };
  if (view === "more") {
    const rows = extras;
    return (
      <div className="annotation-color-settings">
        <div className="annotation-color-more-head">
          <button type="button" className="btn small" onClick={() => setView("standard")}><ChevronLeft size={13} />{t("返回")}</button>
          <span className="annotation-color-more-title">{t("其他颜色")}</span>
        </div>
        <div className="secondary annotation-color-hint">{t("添加后，颜色会出现在工具条调色板中，也可以回到上一页设置它的含义；移除后只影响调色板，不会隐藏已有批注。")}</div>
        <div className="annotation-color-other-list">
          {rows.map((color) => {
            const on = has(color.hex);
            const rule = colorRule(rules, color.hex);
            const lastOn = on && rule.enabled && enabled <= 1;
            return (
              <div key={color.hex} className="annotation-color-other-row">
                <span className="annotation-color-dot" style={{ background: color.hex }} aria-hidden />
                <span className="annotation-color-other-name">
                  <span>{color.name}</span>
                  {color.name.toUpperCase() !== color.hex && <span className="mono secondary">{color.hex}</span>}
                </span>
                {on ? (
                  <button type="button" className="btn small" disabled={lastOn} title={lastOn ? t("至少保留一种启用的颜色") : undefined} onClick={() => remove(color.hex)}>
                    {t("移除")}
                  </button>
                ) : (
                  <button type="button" className="btn small" onClick={() => save(color.hex, { enabled: true })}>
                    <Plus size={12} />{t("添加")}
                  </button>
                )}
              </div>
            );
          })}
        </div>
      </div>
    );
  }

  return (
    <div className="annotation-color-settings">
      <div className="secondary annotation-color-hint">{t("勾选的颜色会出现在工具条调色板中；停用只影响调色板，不会隐藏已有批注。含义用于在批注侧栏按含义筛选。")}</div>
      <div className="annotation-color-grid">
        {standard.map((color) => {
          const rule = colorRule(rules, color.hex);
          return <ColorRow key={color.hex} color={color} rule={rule} last={rule.enabled && enabled <= 1} save={(patch) => save(color.hex, patch)} />;
        })}
        {added.map((color) => {
          const rule = colorRule(rules, color.hex);
          return (
            <ColorRow key={color.hex} color={color} rule={rule} last={rule.enabled && enabled <= 1} save={(patch) => save(color.hex, patch)}
              remove={{ disabled: rule.enabled && enabled <= 1, remove: () => remove(color.hex) }} />
          );
        })}
      </div>
      <button type="button" className="btn annotation-color-more-btn" onClick={() => setView("more")}><Plus size={13} />{t("添加其他颜色…")}</button>
    </div>
  );
}
