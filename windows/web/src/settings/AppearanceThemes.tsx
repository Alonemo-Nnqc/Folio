// 设置 ▸ 通用 ▸ 外观 ▸ 主题: the themes (themes/index.ts) as cards — each in the light or the dark look shown — with the
// chosen one ringed. A click applies it at once: setSetting, then applyTheme in store.ts.
import { t } from "../i18n";
import { setSetting, useStore } from "../store";
import { THEMES } from "../themes";

export function ThemeChoice() {
  const chosen = useStore((s) => s.settings.theme ?? "default");
  const dark = useStore((s) => s.dark);
  return (
    <>
      <div className="look-label">{t("主题")}</div>
      <div className="themes" role="radiogroup" aria-label={t("主题")}>
        {THEMES.map((theme) => {
          const c = theme.card[dark ? "dark" : "light"];
          return (
            <button key={theme.id} role="radio" aria-checked={chosen === theme.id} className={chosen === theme.id ? "on" : ""} onClick={() => setSetting("theme", theme.id)}>
              <span className="card" aria-hidden style={{ "--card-ground": c.ground, "--card-sidebar": c.sidebar, "--card-text": c.text, "--card-accent": c.accent } as React.CSSProperties}>
                <span className="side"><i /><i className="on" /><i /></span>
                <span className="main"><i className="title" /><i /><i className="accent" /></span>
              </span>
              {t(theme.name)}
            </button>
          );
        })}
      </div>
    </>
  );
}
