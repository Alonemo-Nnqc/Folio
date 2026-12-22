import { useEffect, useRef, useState } from "react";
import { AlertTriangle, CheckCircle2, TerminalSquare, BookOpen, FileText, Globe, SquarePen, Languages, Library, RefreshCw, Settings as Gear, Sparkles, Search } from "lucide-react";
import { call, on } from "../rpc";
import { t } from "../i18n";
import { getState, setSetting, setState, useStore } from "../store";
import { Field, Select, Slider, Switch } from "../ui/controls";
import { confirm, dialog, openSheet } from "../ui/sheet";
import { openMenu } from "../ui/menu";
import { ServiceLogo } from "../ui/serviceLogo";
import { Card, Header, Note, Row, StatusDot } from "./parts";
import { TranslationPane } from "./TranslationPane";
import { SelectionTranslationPane } from "./SelectionPane";
import { setCaption } from "../ui/caption";
import { ZoteroSheet } from "./ZoteroSheet";
import { MarkdownSettings } from "./MarkdownSettings";
import { ChatSettings } from "./ChatSettings";
import { WordPane } from "./WordPane";
import { exportPackage, importPackage } from "./PackageSheets";
import { TEXT_SIZES } from "../reader/ReaderTab";
import { TOOLS, toolName } from "../reader/markupTools";

/** MCP's own mark, in one colour (as on the Mac). */
function McpMark({ size = 17 }: { size?: number }) {
  return (
    <svg width={size} height={size} viewBox="0 0 24 24" fill="currentColor" fillRule="evenodd" aria-hidden>
      <path d="M15.688 2.343a2.588 2.588 0 0 0-3.61 0l-9.626 9.44a.863.863 0 0 1-1.203 0 .823.823 0 0 1 0-1.18l9.626-9.44a4.313 4.313 0 0 1 6.016 0 4.116 4.116 0 0 1 1.204 3.54 4.3 4.3 0 0 1 3.609 1.18l.05.05a4.115 4.115 0 0 1 0 5.9l-8.706 8.537a.274.274 0 0 0 0 .393l1.788 1.754a.823.823 0 0 1 0 1.18.863.863 0 0 1-1.203 0l-1.788-1.753a1.92 1.92 0 0 1 0-2.754l8.706-8.538a2.47 2.47 0 0 0 0-3.54l-.05-.049a2.588 2.588 0 0 0-3.607-.003l-7.172 7.034-.002.002-.098.097a.863.863 0 0 1-1.204 0 .823.823 0 0 1 0-1.18l7.273-7.133a2.47 2.47 0 0 0-.003-3.537Z" />
      <path d="M14.485 4.703a.823.823 0 0 0 0-1.18.863.863 0 0 0-1.204 0l-7.119 6.982a4.115 4.115 0 0 0 0 5.9 4.314 4.314 0 0 0 6.016 0l7.12-6.982a.823.823 0 0 0 0-1.18.863.863 0 0 0-1.204 0l-7.119 6.982a2.588 2.588 0 0 1-3.61 0 2.47 2.47 0 0 1 0-3.54l7.12-6.982Z" />
    </svg>
  );
}

/** The panes, as on the Mac (SettingsPane): a symbol in one colour and a name; those of services and integrations in a
 *  group of their own. What the sidebar's search finds them by: the name, what is set there, and a few more words. */
const PANES: { key: string; title: string; icon: (p: { size?: number }) => JSX.Element; service?: boolean; subtitle: string; words: string[] }[] = [
  { key: "general", title: "通用", icon: ({ size }) => <Gear size={size} strokeWidth={1.6} />, subtitle: "外观、列表、界面语言与软件更新",
    words: ["深色", "浅色", "透明", "右侧栏", "浮空", "语言", "English", "更新", "版本", "阅读进度", "已翻译", "引用", "帮助"] },
  { key: "reader", title: "阅读", icon: ({ size }) => <BookOpen size={size} strokeWidth={1.6} />, subtitle: "打开论文的方式、页面显示、批注与划词翻译",
    words: ["PDF", "打开", "页面", "阴影", "批注", "高亮", "文本框", "划词", "快捷键", "标签页", "已读", "工具条", "标记工具栏", "自动隐藏", "透明度", "液态玻璃"] },
  { key: "markdown", title: "Markdown", icon: ({ size }) => <SquarePen size={size} strokeWidth={1.6} />, subtitle: "笔记与 Markdown 文档的字体、间距和输入习惯",
    words: ["笔记", "字体", "字号", "行距", "代码块", "公式", "预览"] },
  { key: "library", title: "文献库", icon: ({ size }) => <Library size={size} strokeWidth={1.6} />, subtitle: "文献库位置、文件命名、导入、元数据检索与期刊指标",
    words: ["位置", "文件夹", "同步", "重命名", "回收站", "Zotero", "导入", "检索", "元数据", "DOI", "分区", "影响因子", "easyScholar", "CCF", "备份", "迁移"] },
  { key: "translation", title: "翻译", icon: ({ size }) => <Languages size={size} strokeWidth={1.6} />, service: true, subtitle: "翻译服务、语言、译文版式与术语表",
    words: ["翻译服务", "API", "密钥", "模型", "术语", "语言", "对照", "双语", "表格", "图片", "费用", "Ollama", "DeepL"] },
  { key: "ai", title: "智能体", icon: ({ size }) => <Sparkles size={size} strokeWidth={1.6} />, service: true, subtitle: "与论文对话的智能体，以及它们共用的记忆、规则和技能",
    words: ["AI", "Claude", "Codex", "Gemini", "技能", "对话", "权限", "记忆", "规则", "仓库", "GitHub", "agent", "skill", "memory"] },
  { key: "mcp", title: "MCP", icon: ({ size }) => <McpMark size={size} />, service: true, subtitle: "让 Folio 之外的智能体读取和整理文献库",
    words: ["AI", "Claude", "Codex", "Gemini", "智能体", "技能", "接口", "服务器", "folio-cli", "agent", "skill", "server"] },
  { key: "browser", title: "浏览器", icon: ({ size }) => <Globe size={size} strokeWidth={1.6} />, service: true, subtitle: "用浏览器插件把网页上的论文保存到 Folio",
    words: ["插件", "扩展", "Chrome", "Edge", "Firefox", "连接器"] },
  { key: "word", title: "Word", icon: ({ size }) => <FileText size={size} strokeWidth={1.6} />, service: true, subtitle: "在 Word 中插入、编辑和刷新引用与参考文献",
    words: ["Word", "Microsoft Word", "引用", "加载项", "插件", "COM", "参考文献", "引用样式", "插入引用", "快捷引用", "拖拽"] },
];
const matches = (pane: (typeof PANES)[number], words: string) => {
  const query = words.trim().toLowerCase();
  return !query || [t(pane.title), t(pane.subtitle), pane.title, ...pane.words].some((x) => x.toLowerCase().includes(query));
};
/** Panes merged into others in 1.4 (as on the Mac): 检索 into 文献库, 划词翻译 into 阅读. */
const MOVED: Record<string, string> = { retrieval: "library", selection: "reader", toolbar: "reader" };
/** 工具条设置… on the markup bar: 阅读, at 工具条. */
function showToolbarSection() {
  // Remembered as the pane it is in: opened again later, the window starts at its top.
  setSetting("settingsPane", "reader");
  setTimeout(() => document.getElementById("set-toolbar")?.scrollIntoView({ block: "center", behavior: "smooth" }), 60);
}
const paneKey = (key: string | null | undefined) => (key && MOVED[key]) || key;

let launchedLanguage: string | null = null;

function Appearance() {
  const value = useStore((s) => s.settings.appearance);
  const options: [string, string, string, string][] = [
    ["system", t("自动"), "linear-gradient(90deg, #9ec7f2, #3a3a3c)", "#e8e8ea"], ["light", t("浅色"), "linear-gradient(180deg, #9ec7f2, #d9e6fa)", "#ffffff"], ["dark", t("深色"), "linear-gradient(180deg, #404040, #1f1f1f)", "#2e2e2e"],
  ];
  return (
    <div className="appearance">
      {options.map(([key, title, back, window]) => (
        <button key={key} className={value === key ? "on" : ""} onClick={() => setSetting("appearance", key)}>
          <span className="preview" style={{ background: back }}><i style={{ background: window }} /></span>
          {title}
        </button>
      ))}
    </div>
  );
}

let pendingTranslucency = 0;
let translucencyFrame = 0;
function Translucency() {
  const stored = useStore((x) => x.settings.backgroundTranslucency ?? 0);
  const supported = useStore((x) => x.statics.translucency);
  if (!supported) return null;
  // Every window follows while the slider moves (one change per frame).
  const change = (v: number) => {
    pendingTranslucency = v;
    if (!translucencyFrame) translucencyFrame = requestAnimationFrame(() => { translucencyFrame = 0; setSetting("backgroundTranslucency", pendingTranslucency); });
  };
  return (
    <Row title={t("背景透明度")}>
      <span className="slider-end opaque" />
      <Slider label={t("背景透明度")} value={stored} onChange={change} onCommit={change} />
      <span className="slider-end clear" />
    </Row>
  );
}

function General() {
  const s = useStore((x) => x.settings);
  const statics = useStore((x) => x.statics);
  launchedLanguage ??= s.language ?? "";
  return (
    <>
      <Header>{t("外观")}</Header>
      <Card><Appearance /><Translucency />
        <Row title={t("右侧栏样式")}><Select value={s.inspectorFloating ? "floating" : "beside"} options={[{ value: "beside", label: t("并排") }, { value: "floating", label: t("浮空") }]} onChange={(v) => setSetting("inspectorFloating", v === "floating")} /></Row>
      </Card>
      <Header>{t("列表")}</Header>
      <Card>
        <Row title={t("父分组中显示子分组的条目")}><Switch on={s.includeSubgroupItems} onChange={(v) => setSetting("includeSubgroupItems", v)} /></Row>
        <Row title={t("在列表中显示阅读进度环")}><Switch on={s.showReadingRings !== false} onChange={(v) => setSetting("showReadingRings", v)} /></Row>
        <Row title={t("显示“已翻译”标签")}><Switch on={s.showTranslatedBadge !== false} onChange={(v) => setSetting("showTranslatedBadge", v)} /></Row>
        <Row title={t("默认引用样式")}><Select value={s.citationStyle} options={statics.citationStyles.map((c) => ({ value: c.raw, label: c.name }))} onChange={(v) => setSetting("citationStyle", v)} /></Row>
      </Card>
      <Header>{t("语言")}</Header>
      <Card>
        <Row title={t("界面语言")}><Select value={s.language ?? ""} options={[{ value: "", label: t("跟随系统") }, { value: "zh-Hans", label: "简体中文" }, { value: "en", label: "English" }]} onChange={(v) => setSetting("language", v)} /></Row>
        {(s.language ?? "") !== launchedLanguage && <Row title={t("重新启动 Folio 后生效")}><button className="btn" onClick={() => call("app.restart")}>{t("立即重新启动")}</button></Row>}
      </Card>
      <Header>{t("软件更新")}</Header>
      <Card>
        <Row title={t("当前版本")}><span className="secondary">{statics.version} ({statics.channel})</span><button className="btn" onClick={() => call("update.check")}>{t("检查更新…")}</button></Row>
        <Row title={t("自动检查更新")}><Switch on={s.autoCheckUpdates} onChange={(v) => setSetting("autoCheckUpdates", v)} /></Row>
        <Row title={t("自动下载更新")}><Switch on={s.autoDownloadUpdates} disabled={!s.autoCheckUpdates} onChange={(v) => setSetting("autoDownloadUpdates", v)} /></Row>
        <Row title={t("接收测试版")}><Switch on={s.updatePrereleases} onChange={(v) => setSetting("updatePrereleases", v)} /></Row>
      </Card>
      <Header>{t("帮助")}</Header>
      <Card>
        <Row title={t("Folio 使用文档")}><button className="btn" onClick={() => call("shell.open", { target: "https://alonemo-nnqc.github.io/Folio/docs.html" })}>{t("打开")}</button></Row>
        <Row title={t("欢迎使用 Folio…")}><button className="btn" onClick={() => call("window.onboarding")}>{t("打开")}</button></Row>
        <Row title={t("Folio 主页")}><button className="btn" onClick={() => call("shell.open", { target: "https://alonemo-nnqc.github.io/Folio/" })}>{t("打开")}</button><button className="btn" onClick={() => call("shell.open", { target: "https://github.com/Alonemo-Nnqc/Folio/issues" })}>{t("报告问题…")}</button></Row>
      </Card>
    </>
  );
}

function Reader() {
  const s = useStore((x) => x.settings);
  return (
    <>
      <Header>{t("打开")}</Header>
      <Card>
        <Row title={t("打开 PDF 时使用")}><Select value={s.openWithMode} options={[{ value: "folio", label: t("Folio 阅读器") }, { value: "system", label: t("系统默认应用") }, { value: "custom", label: t("指定应用…") }]} onChange={(v) => setSetting("openWithMode", v)} /></Row>
        {s.openWithMode === "custom" && (
          <Row title={t("应用")}>
            <span className="secondary ellipsis">{s.openWithAppPath ? s.openWithAppPath.split(/[\\/]/).pop().replace(/\.exe$/i, "") : t("未选择")}</span>
            <button className="btn" onClick={async () => { const [path] = await call<string[]>("pick.file", { filter: "EXE|*.exe", multiple: false }); if (path) setSetting("openWithAppPath", path); }}>{t("选择…")}</button>
          </Row>
        )}
        <Row title={t("读完时提示标为\"已读\"")}><Switch on={s.offerMarkAsRead !== false} onChange={(v) => setSetting("offerMarkAsRead", v)} /></Row>
        <Row title={t("打开未读的论文时，标为\"在读\"")}><Switch on={s.markReadingOnOpen} onChange={(v) => setSetting("markReadingOnOpen", v)} /></Row>
        <Row title={t("启动时重新打开上次的论文标签页")}><Switch on={s.reopenReaderTabs} onChange={(v) => setSetting("reopenReaderTabs", v)} /></Row>
        <Row title={t("记住每篇论文的阅读位置")}><Switch on={s.rememberReadingPosition !== false} onChange={(v) => setSetting("rememberReadingPosition", v)} /></Row>
      </Card>
      <Header>{t("页面")}</Header>
      <Card>
        <Row title={s.rememberReadingPosition !== false ? t("首次打开时的缩放") : t("打开时的缩放")}><Select value={s.readerZoom} options={[{ value: "fitWidth", label: t("适合页宽") }, { value: "actualSize", label: t("实际大小") }]} onChange={(v) => setSetting("readerZoom", v)} /></Row>
        <Row title={t("显示方式")}><Select value={s.readerLayout} options={[{ value: "single", label: t("单页连续") }, { value: "twoUp", label: t("双页连续") }]} onChange={(v) => setSetting("readerLayout", v)} /></Row>
        <Row title={t("显示页面阴影")}><Switch on={s.readerPageShadows} onChange={(v) => setSetting("readerPageShadows", v)} /></Row>
      </Card>
      <Header>{t("工具条")}</Header>
      <div id="set-toolbar"><Card>
        <Row title={t("位置")} detail={t("也可以直接把工具条拖到页面上方或左侧，靠近时自动吸附")}><Select value={s.markupBarPlacement === "left" ? "left" : "top"} options={[{ value: "top", label: t("上方") }, { value: "left", label: t("左侧") }]} onChange={(v) => setSetting("markupBarPlacement", v)} /></Row>
        <Row title={t("大小")}><Select value={s.markupBarSize ?? "regular"} options={[{ value: "small", label: t("小") }, { value: "regular", label: t("标准") }, { value: "large", label: t("大") }]} onChange={(v) => setSetting("markupBarSize", v)} /></Row>
        <Row title={t("透明度")} detail={t("最左为磨砂玻璃，最右为液态玻璃，能看清工具条后面的论文")}><MarkupTransparency /></Row>
        <Row title={t("选中工具的颜色")}><Select value={s.markupBarHighlight ?? "ink"} options={[{ value: "ink", label: t("墨色") }, { value: "accent", label: t("系统强调色") }, { value: "tool", label: t("跟随工具颜色") }]} onChange={(v) => setSetting("markupBarHighlight", v)} /></Row>
        <Row title={t("显示的工具")} detail={t("点按以显示或隐藏，隐藏的工具仍可用菜单和快捷键")}>
          <span className="markup-tool-toggles">
            {TOOLS.filter((x) => x.key !== "select").map(({ key, icon: Icon, tip }) => {
              const name = toolName(key), hidden: string[] = s.markupBarHiddenTools ?? [], shown = !hidden.includes(name);
              return (
                <button key={key} className={shown ? "on" : ""} title={t(tip)} aria-label={t(tip)} aria-pressed={shown}
                  onClick={() => setSetting("markupBarHiddenTools", shown ? [...hidden, name] : hidden.filter((x) => x !== name))}><Icon size={15} strokeWidth={1.7} /></button>
              );
            })}
          </span>
        </Row>
        <Row title={t("自动隐藏工具条")} detail={t("一段时间不用时收起，把指针移到工具条所在的边缘即可重新显示")}><Switch on={s.markupBarAutoHide === true} onChange={(v) => setSetting("markupBarAutoHide", v)} /></Row>
        {s.markupBarAutoHide === true && <Row title={t("多久不用后隐藏")}><Select value={s.markupBarHideDelay ?? 8} options={[...new Set([3, 5, 8, 15, 30, s.markupBarHideDelay ?? 8])].sort((a, b) => a - b).map((x) => ({ value: x, label: t("%lld 秒", x) }))} onChange={(v) => setSetting("markupBarHideDelay", v)} /></Row>}
      </Card></div>
      <Header>{t("批注")}</Header>
      <Card>
        <Row title={t("批注作者")}><Field className="set-field" value={s.annotationAuthor ?? ""} placeholder={getState().statics.userName} onCommit={(v) => setSetting("annotationAuthor", v.trim())} /></Row>
        <Row title={t("文本框字号")}><Select value={s.textBoxFontSize ?? 13} options={[...TEXT_SIZES.map((x) => ({ value: x.size, label: `${t(x.title)}（${x.size} pt）` })),
          // A size set elsewhere (a text box's own menu) is shown as it is, as on the Mac.
          ...(TEXT_SIZES.some((x) => x.size === (s.textBoxFontSize ?? 13)) ? [] : [{ value: s.textBoxFontSize, label: `${s.textBoxFontSize} pt` }])]} onChange={(v) => setSetting("textBoxFontSize", v)} /></Row>
        <Row title={t("添加便签或文本框后回到选择工具")}><Switch on={s.returnToSelectAfterPlacing !== false} onChange={(v) => setSetting("returnToSelectAfterPlacing", v)} /></Row>
        <Row title={t("指针停留时显示便签和评论的内容")}><Switch on={s.showAnnotationTooltips !== false} onChange={(v) => setSetting("showAnnotationTooltips", v)} /></Row>
      </Card>
      <SelectionTranslationPane />
    </>
  );
}

/** 工具条 ▸ 透明度: the bar follows while the slider moves (one change a frame). */
function MarkupTransparency() {
  const value = useStore((x) => x.settings.markupBarTransparency ?? 0.4);
  const next = useRef<number | null>(null);
  const change = (v: number) => {
    if (next.current === null) requestAnimationFrame(() => { setSetting("markupBarTransparency", next.current); next.current = null; });
    next.current = v;
  };
  return <><span className="slider-end opaque" /><Slider label={t("透明度")} value={value} onChange={change} onCommit={change} /><span className="slider-end clear" /></>;
}

function LibraryPane() {
  const s = useStore((x) => x.settings);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  return (
    <>
      <Header>{t("文献库位置")}</Header>
      <Card>
        <div className="set-row stack" style={{ display: "block" }}>
          <div className="mono secondary selectable" style={{ fontSize: 12, overflowWrap: "anywhere" }}>{s.libraryPath}</div>
          <div className="ctl" style={{ display: "flex", justifyContent: "flex-end", gap: 8, marginTop: 8, maxWidth: "none" }}>
            {busy && <span className="spinner" />}
            <button className="btn" onClick={() => call("library.revealRoot")}>{t("在资源管理器中显示")}</button>
            <button className="btn" disabled={busy} title={t("选择新的文献库位置，Folio 会把整个文献库移动过去")} onClick={async () => {
              setBusy(true); setError(null);
              try { await call("library.relocate"); } catch (e: any) { setError(t("无法移动文献库：%@", e.message)); }
              setBusy(false);
            }}>{t("更改…")}</button>
            <button className="btn" onClick={async () => {
              const pick = await call<{ folder: string; exists: boolean } | null>("library.pickOther");
              if (!pick) return;
              if (!pick.exists && !(await confirm(t("这个文件夹还不是 Folio 文献库"), t("要在这里新建一个空的文献库吗？"), t("新建文献库")))) return;
              try { await call("library.switch", { folder: pick.folder }); }
              catch (e: any) { dialog({ title: t("无法打开文献库"), message: e.message }); }
            }}>{t("打开其他文献库…")}</button>
          </div>
          {error && <div style={{ color: "var(--red)", fontSize: 12, marginTop: 6 }}>{error}</div>}
        </div>
      </Card>
      <Header>{t("文件")}</Header>
      <Card>
        <Row title={t("检索到元数据后按「作者_年份_标题」重命名文件")}><Switch on={s.autoRenameFiles} onChange={(v) => setSetting("autoRenameFiles", v)} /></Row>
        <Row title={t("自动彻底删除回收站中超过 30 天的内容")}><Switch on={s.autoPurgeTrash} onChange={(v) => setSetting("autoPurgeTrash", v)} /></Row>
      </Card>
      <Retrieval />
      <Header>{t("导入")}</Header>
      <Card><Row title="Zotero"><button className="btn" onClick={() => openSheet((close) => <ZoteroSheet close={close} />)}>{t("从 Zotero 导入…")}</button></Row></Card>
      <Header>{t("备份与迁移")}</Header>
      <Card>
        <Row title={t("文献库与设置")} detail={t("打包成一个文件，在另一台 Mac 或 Windows 的 Folio 中导入")}>
          <button className="btn" onClick={exportPackage}>{t("打包导出…")}</button>
          <button className="btn" onClick={importPackage}>{t("导入…")}</button>
        </Row>
      </Card>
    </>
  );
}

/** 文献库 ▸ 元数据检索 and 期刊指标 (a pane of their own, 检索, before 1.4). */
function Retrieval() {
  const s = useStore((x) => x.settings);
  return (
    <>
      <Header>{t("元数据检索")}</Header>
      <Card>
        <Row title={t("添加 PDF 后自动检索元数据")}><Switch on={s.autoRetrieveOnImport} onChange={(v) => setSetting("autoRetrieveOnImport", v)} /></Row>
        <Row title={t("使用 Zotero 识别服务")} detail={t("将发送 PDF 前 5 页文字，无需账号")}><Switch on={s.useZoteroRecognizer} onChange={(v) => setSetting("useZoteroRecognizer", v)} /></Row>
      </Card>
      <div style={{ height: 12 }} />
      <Card>
        <Row title={t("联系邮箱（选填）")}><Field className="set-field" value={s.crossrefMailto ?? ""} placeholder="name@example.com" onCommit={(v) => setSetting("crossrefMailto", v.trim())} /></Row>
        <Row title={t("OpenAlex API Key（选填）")}><Field className="set-field" secret value={s.openAlexAPIKey ?? ""} onCommit={(v) => setSetting("openAlexAPIKey", v.trim())} /></Row>
      </Card>
      <JournalMetricsSection />
    </>
  );
}

/** 期刊指标 (META-30): the easyScholar key, a test, and whether ranks are fetched by themselves. */
function JournalMetricsSection() {
  const state = useStore((x) => x.journalMetrics);
  const [draft, setDraft] = useState<string | null>(null);
  const [test, setTest] = useState<{ busy: boolean; ok?: boolean; text?: string }>({ busy: false });
  useEffect(() => { call("journalMetrics.state").then((journalMetrics) => setState({ journalMetrics })); }, []);
  if (!state) return null;
  const key = draft ?? state.key;
  const save = (value: string) => { setDraft(null); setTest({ busy: false }); call("journalMetrics.setKey", { key: value }).then((journalMetrics) => setState({ journalMetrics })); };
  const run = async () => {
    setTest({ busy: true });
    const r = await call<{ ok: boolean; text: string }>("journalMetrics.test", { key }).catch((e) => ({ ok: false, text: String(e.message ?? e) }));
    setTest({ busy: false, ...r });
    if (r.ok && key.trim() !== state.key) save(key);
  };
  const line = test.text ? { ok: !!test.ok, text: test.text } : state.hasKey && state.status ? { ok: !state.attention, text: state.status, progress: !state.attention } : null;
  return (
    <>
      <Header>{t("期刊指标")}</Header>
      <Card>
        <Row title={t("自动获取期刊分区与影响因子")}>
          <Switch on={state.autoFetch} onChange={(on) => call("journalMetrics.setAutoFetch", { on }).then((journalMetrics) => setState({ journalMetrics }))} />
        </Row>
        <Row title={t("easyScholar 密钥")} detail={<button className="link-button" onClick={() => call("shell.open", { target: state.keyPage })}>{t("如何获取密钥…")}</button>}>
          <div style={{ display: "flex", gap: 8, alignItems: "center" }}>
            <input className="field set-field" type="password" value={key} placeholder="SecretKey" spellCheck={false} autoComplete="off"
              onChange={(e) => setDraft(e.target.value)} onBlur={() => { if (draft !== null) save(draft); }}
              onKeyDown={(e) => { if (e.key === "Enter") (e.target as HTMLInputElement).blur(); }} />
            <button className="btn" style={{ minWidth: 56 }} disabled={test.busy || !key.trim()} title={t("用该密钥查询一次 Nature 的指标")} onClick={run}>
              {test.busy ? <span className="spinner" /> : t("测试")}
            </button>
          </div>
        </Row>
        {line && (
          <div className="jm-status">
            {"progress" in line && line.progress ? <span className="spinner" /> : line.ok ? <CheckCircle2 size={14} color="var(--green)" /> : <AlertTriangle size={14} color="var(--orange)" />}
            <span className="selectable">{line.text}</span>
          </div>
        )}
      </Card>
    </>
  );
}

function Browser() {
  const s = useStore((x) => x.settings);
  const [data, setData] = useState<any>(null);
  const load = () => call("browser.state").then(setData);
  useEffect(() => { load(); return on("connector", (connector) => setData((d: any) => (d ? { ...d, connector } : d))); }, []);
  return (
    <>
      <Header>{t("Folio 连接器")}</Header>
      <Card>
        <Row title={t("允许浏览器插件保存到 Folio")}><Switch on={s.browserConnectorEnabled} onChange={(v) => setSetting("browserConnectorEnabled", v)} /></Row>
        {data && <Row title={t("状态")}><StatusDot tone={data.connector.state === "running" ? "positive" : data.connector.state === "failed" ? "attention" : "neutral"}>{data.connector.message}</StatusDot></Row>}
      </Card>
      <Header>{t("安装浏览器插件")}</Header>
      <Note>{t("在浏览器的扩展页面打开“开发者模式”，把选中的 Folio 插件文件夹拖进去即可。")}</Note>
      <div style={{ height: 10 }} />
      {data?.browsers.length === 0 && <Note>{t("没有找到支持的浏览器")}</Note>}
      {data?.browsers.length > 0 && <Card>{data.browsers.map((b: any) => <Row key={b.id} title={b.name} detail={b.detail ?? undefined}>
        <StatusDot tone={b.tone ?? (b.installed ? "positive" : "neutral")}>{b.state ?? b.status}</StatusDot>
        <button className="btn plain" title={t("在资源管理器中选中插件文件夹，可直接拖到浏览器的扩展页面")} onClick={() => call("browser.revealExtension", { id: b.id })}>{t("显示插件文件夹")}</button>
        <button className="btn" onClick={() => call("browser.install", { id: b.id })}>{b.installed ? t("重新安装…") : t("安装…")}</button>
      </Row>)}</Card>}
    </>
  );
}

/** The agent's official logo on an app-icon-like tile, as in the macOS app. Marks drawn in one colour follow the theme. */
const LOGOS: Record<string, "fill" | "mark" | "template"> = {
  codex: "fill", "gemini-cli": "fill", kiro: "fill", "claude-code": "mark", "claude-desktop": "mark", antigravity: "mark", "qwen-code": "mark",
  cline: "template", "copilot-cli": "template", cursor: "template", opencode: "template",
};
/** Agents that are translation services too: the service's logo. */
const SERVICE_LOGOS: Record<string, string> = {
  pi: "picli", grok: "grokcli", hermes: "hermesagent", openclaw: "openclawagent", kimi: "kimicli", amp: "ampcli", goose: "gooseagent", deepseek: "deepseekharness",
};
function AgentLogo({ id, name }: { id: string; name: string }) {
  const kind = LOGOS[id];
  const file = `agents/${id === "claude-desktop" ? "claude-code" : id}.png`;
  return (
    <span className={`agent-icon${kind ? ` logo-${kind}` : ""}`} aria-hidden>
      {kind === "fill" || kind === "mark" ? <img src={file} alt="" draggable={false} />
        : kind === "template" ? <i style={{ WebkitMaskImage: `url(${file})`, maskImage: `url(${file})` }} />
        : SERVICE_LOGOS[id] ? <ServiceLogo id={SERVICE_LOGOS[id]} size={18} />
        : <TerminalSquare size={15} strokeWidth={1.7} />}
      <span className="sr-only">{name}</span>
    </span>
  );
}

function AgentRow({ agent, refresh }: { agent: any; refresh: () => void }) {
  const [busy, setBusy] = useState(false);
  const run = async (work: () => Promise<unknown>) => {
    setBusy(true);
    try { await work(); }
    catch (e: any) { await dialog({ title: t("无法修改 %@ 的配置", agent.name), message: e.message }); }
    setBusy(false);
    refresh();
  };
  return (
    <div className="agent-row" title={agent.details} onContextMenu={(e) => {
      e.preventDefault();
      if (agent.configPath) openMenu([{ label: t("在资源管理器中显示配置文件"), action: () => call("ai.revealConfig", { path: agent.configPath }) }], e.clientX, e.clientY);
    }}>
      <AgentLogo id={agent.id} name={agent.name} />
      <div style={{ flex: 1, minWidth: 0 }}>
        <div>{agent.name}</div>
        {agent.location && <div className="secondary ellipsis" style={{ fontSize: 11 }}>{agent.version ? `${agent.location} · ${agent.version}` : agent.location}</div>}
        {agent.inline && <div className="secondary" style={{ fontSize: 11, whiteSpace: "pre-line" }}>{agent.inline}</div>}
      </div>
      {busy && <span className="spinner" />}
      <span className="sw">MCP <Switch on={agent.mcp} disabled={busy || !agent.mcpAvailable} onChange={(v) => run(() => call("ai.setMcp", { id: agent.id, on: v }))} /></span>
      <span className="sw" title={agent.skillAvailable ? undefined : agent.skillNote}>{t("技能")} <Switch on={agent.skill} disabled={busy || !agent.skillAvailable} onChange={(v) => run(async () => {
        if (!v) {
          const losing = await call("ai.losingSkill", { id: agent.id });
          if (losing && !(await confirm(losing.title, losing.message, t("移除")))) return;
        }
        await call("ai.setSkill", { id: agent.id, on: v });
      })} /></span>
    </div>
  );
}

/** 智能体: the agents to talk about papers with, and what they share (as on the Mac: AISettingsPane). */
function Ai() {
  return <ChatSettings />;
}

/** MCP: Folio for agents outside it (as on the Mac: MCPSettingsPane). */
function Mcp() {
  const s = useStore((x) => x.settings);
  const [info, setInfo] = useState<any>(null);
  const [agents, setAgents] = useState<any[] | null>(null);
  const [detecting, setDetecting] = useState(false);
  const [check, setCheck] = useState<{ message: string; state: string } | null>(null);
  const [checking, setChecking] = useState(false);
  const detect = async (user: boolean) => {
    setDetecting(true);
    if (user) setAgents(null);
    const started = Date.now();
    const result = await call<any[]>("ai.detect");
    // A check that ends in an instant reads as "nothing happened".
    if (user && Date.now() - started < 600) await new Promise((r) => setTimeout(r, 600));
    setAgents(result);
    setDetecting(false);
    if (user) call("toast.show", { message: result.length === 0 ? t("未找到智能体") : t("找到 %lld 个智能体", result.length), icon: "refresh" });
  };
  useEffect(() => { call("ai.info").then(setInfo); detect(false); }, []);
  return (
    <>
      <Header>{t("Folio 的 AI 接口")}</Header>
      <Card>
        <Row title={t("允许 AI 修改文献库")} detail={t("关闭后智能体只能检索和读取，不能添加、整理或修改文献")}><Switch on={s.aiAllowWrites} onChange={(v) => setSetting("aiAllowWrites", v)} /></Row>
        <Row title={t("MCP 服务器")} detail={check ? <span className={check.state === "ok" ? "status-ok" : check.state === "warn" ? "status-warn" : check.state === "bad" ? "status-bad" : ""}>{check.message}</span> : t("32 个工具：检索、读取全文与批注、生成引用、整理文献库")}>
          <button className="btn" disabled={checking} title={t("像智能体一样启动 folio-cli，完成握手并读取文献库")} onClick={async () => {
            setChecking(true);
            setCheck({ message: t("正在检查…"), state: "" });
            try { const r = await call("ai.check"); setCheck({ message: r.message, state: r.ok ? "ok" : "warn" }); }
            catch (e: any) { setCheck({ message: e.message, state: "bad" }); }
            setChecking(false);
          }}>{t("检查")}</button>
        </Row>
        <Row title={t("命令行工具 folio-cli")} detail={info && <span className="mono selectable">{info.cliPath}</span>}><button className="btn" onClick={() => info && call("shell.reveal", { path: info.cliPath })}>{t("在资源管理器中显示")}</button></Row>
      </Card>
      {info && !info.cliExists && <Note><AlertTriangle size={11} /> {t("找不到 folio-cli：%@", info.cliPath)}</Note>}
      <Header action={<button className="btn small" disabled={detecting} title={t("重新查找已安装的智能体（安装或卸载后使用）")} onClick={() => detect(true)}><RefreshCw size={12} />{t("重新检测")}</button>}>{t("这台电脑上的智能体")}</Header>
      <Card>
        {agents === null && <div className="set-row"><span className="spinner" /><span className="secondary">{t("正在检测…")}</span></div>}
        {agents?.length === 0 && <div className="set-row"><div><div>{t("没有在这台电脑上找到可用的智能体")}</div><div className="detail">{t("支持 %@\n安装后点\"重新检测\"", info?.catalog ?? "")}</div></div></div>}
        {agents?.map((a) => <AgentRow key={a.id} agent={a} refresh={() => detect(false)} />)}
      </Card>
      <Header>{t("手动配置")}</Header>
      <Card>
        <Row title={t("其他支持 MCP 的应用")}><button className="btn" onClick={() => call("ai.copyConfig")}>{t("拷贝 MCP 配置")}</button></Row>
        <Row title={t("Folio 技能")}><button className="btn" onClick={() => call("ai.exportFolder")}>{t("导出技能文件夹…")}</button><button className="btn" onClick={() => call("ai.exportZip")}>{t("导出技能包（.zip）…")}</button></Row>
      </Card>
    </>
  );
}

/** The sidebar's width, as on the Mac (SettingsSidebarResizer): dragged at the seam, double-click puts it back. The seam
 *  is out of the window's drag region all the way up: there it would move the window instead (as on the Mac). */
const SIDEBAR = { standard: 212, min: 170, max: 320 };
const clampWidth = (w: number) => Math.min(Math.max(w, SIDEBAR.min), SIDEBAR.max);

function Seam({ width, setWidth }: { width: number; setWidth: (w: number, done: boolean) => void }) {
  return (
    <div className="settings-seam no-drag" aria-hidden onDoubleClick={() => setWidth(SIDEBAR.standard, true)} onPointerDown={(e) => {
      if (e.button !== 0) return;
      e.preventDefault();
      const handle = e.currentTarget, start = e.clientX, from = width;
      handle.setPointerCapture(e.pointerId);
      const move = (m: PointerEvent) => setWidth(clampWidth(from + m.clientX - start), false);
      const up = (u: PointerEvent) => {
        handle.removeEventListener("pointermove", move);
        handle.removeEventListener("pointerup", up);
        setWidth(clampWidth(from + u.clientX - start), true);
      };
      handle.addEventListener("pointermove", move);
      handle.addEventListener("pointerup", up);
    }} />
  );
}

export function SettingsApp() {
  const stored = useStore((s) => s.settings.settingsPane);
  const storedWidth = useStore((s) => s.settings.settingsSidebarWidth ?? SIDEBAR.standard);
  const [pane, setPane] = useState<string>(PANES.some((p) => p.key === paneKey(stored)) ? paneKey(stored)! : "general");
  const [query, setQuery] = useState("");
  const [width, setWidth] = useState<number | null>(null);
  useEffect(() => on("settings.page", (p) => { if (p) setPane(paneKey(p)!); if (p === "toolbar") showToolbarSection(); }), []);
  useEffect(() => { if (stored === "toolbar") showToolbarSection(); }, []);
  // The caption buttons stand over the page: its colour.
  useEffect(() => { setCaption(getState().dark ? "#353535" : "#f5f5f7", getState().dark ? "#ffffff" : "#000000"); });
  const choose = (key: string) => { setPane(key); setSetting("settingsPane", key); };
  const found = PANES.filter((p) => matches(p, query));
  const ordered = [...found.filter((p) => !p.service), ...found.filter((p) => p.service)];
  const row = (p: (typeof PANES)[number]) => {
    const Icon = p.icon;
    return (
      <button key={p.key} className={`pane no-drag${pane === p.key ? " on" : ""}`} aria-current={pane === p.key ? "page" : undefined} onClick={() => choose(p.key)}>
        <span className="icon"><Icon size={16} /></span>{t(p.title)}
      </button>
    );
  };
  const shownWidth = clampWidth(width ?? storedWidth);
  return (
    <div className="settings">
      <nav className="settings-nav drag" style={{ width: shownWidth }}>
        <label className="settings-search no-drag">
          <Search size={14} strokeWidth={1.8} />
          <input type="search" value={query} placeholder={t("搜索设置")} aria-label={t("搜索设置")} spellCheck={false}
            onChange={(e) => setQuery(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === "Enter" && ordered[0]) choose(ordered[0].key);
              if (e.key === "Escape") setQuery("");
              e.stopPropagation();
            }} />
        </label>
        <div className="settings-nav-list no-drag" tabIndex={-1} onKeyDown={(e) => {
          // The arrow keys go through the panes.
          const step = e.key === "ArrowDown" ? 1 : e.key === "ArrowUp" ? -1 : 0;
          const index = ordered.findIndex((p) => p.key === pane);
          if (!step || index < 0) return;
          e.preventDefault();
          const next = ordered[Math.min(Math.max(index + step, 0), ordered.length - 1)];
          choose(next.key);
          requestAnimationFrame(() => (e.currentTarget.querySelector(".pane.on") as HTMLElement | null)?.focus());
        }}>
          {found.filter((p) => !p.service).map(row)}
          {found.some((p) => p.service) && <div className="settings-nav-group" role="heading" aria-level={2}>{t("服务与集成")}</div>}
          {found.filter((p) => p.service).map(row)}
          {found.length === 0 && <div className="settings-nav-none">{t("没有匹配的设置")}</div>}
        </div>
        <Seam width={shownWidth} setWidth={(w, done) => { setWidth(w); if (done) setSetting("settingsSidebarWidth", w); }} />
      </nav>
      <div className="settings-main">
        <div className="settings-title drag" />
        <div className="settings-page" key={pane}>
          {pane === "general" && <General />}
          {pane === "reader" && <Reader />}
          {pane === "markdown" && <MarkdownSettings />}
          {pane === "library" && <LibraryPane />}
          {pane === "translation" && <TranslationPane />}
          {pane === "browser" && <Browser />}
          {pane === "word" && <WordPane />}
          {pane === "ai" && <Ai />}
          {pane === "mcp" && <Mcp />}
        </div>
      </div>
    </div>
  );
}
