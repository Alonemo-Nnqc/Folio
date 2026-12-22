import { useLayoutEffect, useRef, useState } from "react";
import { Copy, Eraser, MessageSquareText, MoreHorizontal, Sparkles, Strikethrough, Trash2, Type, Underline } from "lucide-react";
import { t } from "../i18n";
import { useLayer, within } from "../ui/dismiss";
import { TranslateGlyph } from "../ui/icons";
import type { Anchor } from "./SelectionTranslate";
import type { BarColor } from "./annotationColors";

const clamp = (value: number, low: number, high: number) => Math.max(low, Math.min(value, Math.max(low, high)));

/** A boxed H, as the selection toolbar's highlighter mark. */
function HighlightGlyph({ size = 17 }: { size?: number }) {
  return (
    <svg width={size} height={size} viewBox="0 0 20 20" fill="none" stroke="currentColor" strokeWidth="1.5"
      strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
      <rect x="3" y="2.4" width="14" height="15.2" rx="2.6" />
      <path d="M7.5 6.4v7.2M12.5 6.4v7.2M7.5 10h5" />
    </svg>
  );
}

/** The colours shown above a bar: 19 dots in a 5-column grid and one that opens the system picker. */
export function ColorPalette({ colors, current, onPick, onCustom, keep, below, alignRight }: {
  colors: BarColor[]; current: string; onPick: (key: string) => void; onCustom: () => void; keep: (e: { preventDefault: () => void }) => void;
  below?: boolean; alignRight?: boolean;
}) {
  const hex = current.toUpperCase();
  return (
    <div className={`annot-palette${below ? " below" : ""}${alignRight ? " align-right" : ""}`} role="group" aria-label={t("高亮颜色")} onMouseDown={keep}>
      {colors.map((c) => {
        const on = c.hex.toUpperCase() === hex;
        const label = `${t("高亮颜色")}：${c.title}`;
        return (
          <button key={c.key} type="button" className={`ap-color${on ? " on" : ""}`} style={{ background: c.hex }}
            title={label} aria-label={label} aria-pressed={on} onMouseDown={keep} onClick={() => onPick(c.key)} />
        );
      })}
      <button type="button" className="ap-color custom" title={t("自定义颜色…")} aria-label={t("自定义颜色…")}
        onMouseDown={keep} onClick={onCustom} />
    </div>
  );
}

/** The bar beside a selection (划词): highlight in the current colour, underline, strikethrough, text box, comment,
 *  copy, translation, ask agent and more — all on one dark floating bar. */
export function SelectionToolbar({ anchor, translate, onHighlight, onUnderline, onStrike, onTextBox, onComment, onCopy, onTranslate, onAskAgent, onMore, close }: {
  anchor: Anchor; translate: boolean; onHighlight: () => void; onUnderline: () => void; onStrike: () => void;
  onTextBox: () => void; onComment: () => void; onCopy: () => void; onTranslate: () => void; onAskAgent: () => void;
  onMore: (button: HTMLElement) => void; close: () => void;
}) {
  const ref = useRef<HTMLDivElement>(null);
  const [place, setPlace] = useState<{ left: number; top: number; above: boolean } | null>(null);
  const keep = (e: { preventDefault: () => void }) => e.preventDefault();

  useLayer(true, {
    contains: (target) => within(ref.current, target),
    onPress: close,
    onEscape: close,
    onDeactivate: close,
  });

  // Above the selection when there is room, else below it; always inside the window.
  useLayoutEffect(() => {
    const box = ref.current?.getBoundingClientRect();
    if (!box) return;
    const width = box.width, height = box.height;
    const aboveTop = anchor.top - 8 - height;
    const above = aboveTop >= 8;
    const center = (anchor.left + anchor.right) / 2;
    setPlace({
      left: clamp(center - width / 2, 8, innerWidth - width - 8),
      top: above ? aboveTop : clamp(anchor.bottom + 8, 8, innerHeight - height - 8),
      above,
    });
  }, [anchor.left, anchor.top, anchor.right, anchor.bottom, translate]);

  return (
    <div ref={ref} className={`selection-bar${place?.above ? " above" : " below"}`}
      style={place ? { left: place.left, top: place.top } : { left: -9999, top: 0 }}
      role="toolbar" aria-label={t("划词工具条")} onMouseDown={keep}>
      <button type="button" className="sb-btn" title={t("高亮")} aria-label={t("高亮")}
        onMouseDown={keep} onClick={onHighlight}>
        <HighlightGlyph />
      </button>
      <button type="button" className="sb-btn" title={t("下划线")} aria-label={t("下划线")} onMouseDown={keep} onClick={onUnderline}>
        <Underline size={17} strokeWidth={1.8} />
      </button>
      <button type="button" className="sb-btn" title={t("删除线")} aria-label={t("删除线")} onMouseDown={keep} onClick={onStrike}>
        <Strikethrough size={17} strokeWidth={1.8} />
      </button>
      <button type="button" className="sb-btn" title={t("添加文本框")} aria-label={t("添加文本框")} onMouseDown={keep} onClick={onTextBox}>
        <Type size={17} strokeWidth={1.8} />
      </button>
      <button type="button" className="sb-btn" title={t("添加评论…")} aria-label={t("添加评论…")} onMouseDown={keep} onClick={onComment}>
        <MessageSquareText size={17} strokeWidth={1.8} />
      </button>
      <button type="button" className="sb-btn" title={t("拷贝")} aria-label={t("拷贝")} onMouseDown={keep} onClick={onCopy}>
        <Copy size={16} strokeWidth={1.8} />
      </button>
      <span className="sb-sep" aria-hidden />
      {translate && (
        <button type="button" className="sb-btn sb-translate" title={t("翻译所选文字")} aria-label={t("翻译所选文字")}
          onMouseDown={keep} onClick={onTranslate}>
          <TranslateGlyph size={18} />
        </button>
      )}
      <button type="button" className="sb-btn sb-ai" title={t("问智能体")} aria-label={t("问智能体")}
        onMouseDown={keep} onClick={onAskAgent}>
        <Sparkles size={17} strokeWidth={1.8} />
      </button>
      <button type="button" className="sb-btn" title={t("更多")} aria-label={t("更多")} onMouseDown={keep} onClick={(e) => onMore(e.currentTarget)}>
        <MoreHorizontal size={18} strokeWidth={1.8} />
      </button>
    </div>
  );
}

/** The bar of an existing markup annotation (people expect it when clicking a highlight): its palette, eraser,
 *  underline/strikethrough, comment, copy, add-to-note and delete. The palette is open at once. */
export function AnnotationToolbar({ anchor, colors, current, subtype, hasComment, replyCount, onColor, onCustom, onUnderline, onStrike, onEdit, onCopy, onAddToNote, onClearComment, onDelete, close }: {
  anchor: Anchor; colors: BarColor[]; current: string; subtype: string; hasComment: boolean; replyCount: number;
  onColor: (key: string) => void; onCustom: () => void; onUnderline: () => void; onStrike: () => void;
  onEdit: () => void; onCopy: () => void; onAddToNote: () => void; onClearComment: () => void; onDelete: () => void; close: () => void;
}) {
  const ref = useRef<HTMLDivElement>(null);
  const [place, setPlace] = useState<{ left: number; top: number; above: boolean } | null>(null);
  const [paletteOpen, setPaletteOpen] = useState(true);
  const keep = (e: { preventDefault: () => void }) => e.preventDefault();

  useLayer(true, {
    contains: (target) => within(ref.current, target),
    onPress: close,
    onEscape: () => { if (paletteOpen) setPaletteOpen(false); else close(); },
    onDeactivate: close,
  });

  useLayoutEffect(() => {
    const box = ref.current?.getBoundingClientRect();
    if (!box) return;
    const width = box.width, height = box.height;
    const aboveTop = anchor.top - 8 - height;
    const above = aboveTop >= 8;
    const center = (anchor.left + anchor.right) / 2;
    setPlace({
      left: clamp(center - width / 2, 8, innerWidth - width - 8),
      top: above ? aboveTop : clamp(anchor.bottom + 8, 8, innerHeight - height - 8),
      above,
    });
  }, [anchor.left, anchor.top, anchor.right, anchor.bottom]);

  return (
    <div ref={ref} className={`annotation-bar selection-bar${place?.above ? " above" : " below"}`}
      style={place ? { left: place.left, top: place.top } : { left: -9999, top: 0 }}
      role="toolbar" aria-label={t("批注工具条")} onMouseDown={keep}>
      <button type="button" className="sb-btn sb-swatch" title={t("高亮颜色")} aria-label={t("高亮颜色")} aria-expanded={paletteOpen}
        onMouseDown={keep} onClick={() => setPaletteOpen((v) => !v)}>
        <span className="sb-current-dot" style={{ background: current }} />
      </button>
      {paletteOpen && <ColorPalette colors={colors} current={current} onPick={onColor} onCustom={onCustom} keep={keep}
        below={!!place && place.top < 152} alignRight={!!place && place.left + 200 > innerWidth} />}
      <button type="button" className="sb-btn" title={t("清除评论")} aria-label={t("清除评论")} onMouseDown={keep} onClick={onClearComment}>
        <Eraser size={16} strokeWidth={1.8} />
      </button>
      <button type="button" className={`sb-btn${subtype === "Underline" ? " on" : ""}`} title={t("改为下划线")} aria-label={t("改为下划线")}
        aria-pressed={subtype === "Underline"} onMouseDown={keep} onClick={onUnderline}>
        <Underline size={17} strokeWidth={1.8} />
      </button>
      <button type="button" className={`sb-btn${subtype === "StrikeOut" ? " on" : ""}`} title={t("改为删除线")} aria-label={t("改为删除线")}
        aria-pressed={subtype === "StrikeOut"} onMouseDown={keep} onClick={onStrike}>
        <Strikethrough size={17} strokeWidth={1.8} />
      </button>
      <button type="button" className="sb-btn sb-comment" title={replyCount > 0 ? t("查看批注（%lld）", replyCount) : hasComment ? t("编辑评论…") : t("添加评论…")}
        aria-label={replyCount > 0 ? t("查看批注（%lld）", replyCount) : hasComment ? t("编辑评论…") : t("添加评论…")}
        onMouseDown={keep} onClick={onEdit}>
        <Type size={17} strokeWidth={1.8} />
        {replyCount > 0 && <span className="sb-count tabular">{replyCount}</span>}
      </button>
      <button type="button" className="sb-btn" title={t("拷贝文字")} aria-label={t("拷贝文字")} onMouseDown={keep} onClick={onCopy}>
        <Copy size={16} strokeWidth={1.8} />
      </button>
      <button type="button" className="sb-btn" title={t("添加到笔记")} aria-label={t("添加到笔记")} onMouseDown={keep} onClick={onAddToNote}>
        <MessageSquareText size={17} strokeWidth={1.8} />
      </button>
      <button type="button" className="sb-btn" title={t("删除批注")} aria-label={t("删除批注")} onMouseDown={keep} onClick={onDelete}>
        <Trash2 size={17} strokeWidth={1.8} />
      </button>
    </div>
  );
}
