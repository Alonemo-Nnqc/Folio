import { useEffect, useRef, useState } from "react";
import { AlertTriangle, CheckCircle2, ChevronDown, Ellipsis, Info, Trash2 } from "lucide-react";
import { call, on } from "../rpc";
import { t } from "../i18n";
import { getState, setSetting, useStore, type FileRec } from "../store";
import { Field, SearchBox, Select, Switch } from "../ui/controls";
import { askText, confirm, openSheet, Sheet } from "../ui/sheet";
import { openMenuAt, type MenuEntry } from "../ui/menu";
import { ServiceLogo } from "../ui/serviceLogo";
import { Card, Header, Note, Row } from "./parts";

interface Detail { id: string; name: string; note?: string; category: string; isAgent: boolean; supportsProfiles: boolean; profiles: { id: string; name: string }[]; selectedProfile?: string; fields: FieldDef[]; advanced: FieldDef[]; reasoning?: any }
interface FieldDef { option: string; title: string; kind: string; placeholder: string; value: string; models: boolean; remembered?: string[]; check?: { saved: string; replacement?: string } | null }

function FieldRow({ service, field, onDetail }: { service: string; field: FieldDef; onDetail: (d: Detail) => void }) {
  if (field.kind === "toggle") {
    return <Row title={field.title}><Switch on={field.value === "true"} onChange={(on) => call("translation.setField", { service, option: field.option, value: on ? "true" : "" }).then(onDetail)} /></Row>;
  }
  if (field.kind === "secret") {
    return <Row title={field.title}><Field className="set-field" secret value={field.value} placeholder={field.placeholder} onCommit={(value) => call("translation.setSecret", { service, option: field.option, value })} /></Row>;
  }
  if (field.models) return <ModelRow service={service} field={field} onDetail={onDetail} />;
  return <Row title={field.title}><Field className="set-field" value={field.value} placeholder={field.placeholder} onCommit={(value) => call("translation.setField", { service, option: field.option, value }).then(onDetail)} /></Row>;
}

/** The model: typed, or picked from the whole list the service offers (a combo box, as on macOS: the list is never
 *  narrowed to what the box already holds). */
function ModelRow({ service, field, onDetail }: { service: string; field: FieldDef; onDetail: (d: Detail) => void }) {
  const [models, setModels] = useState<string[]>(field.remembered ?? []);
  const [status, setStatus] = useState("");
  const fetchModels = async (): Promise<string[]> => {
    setStatus(t("正在获取模型列表…"));
    try { const list: string[] = await call("translation.fetchModels", { service }); setModels(list); setStatus(""); return list; }
    catch (e: any) { setStatus(e.message); return []; }
  };
  const choose = (value: string) => { if (value !== field.value) call("translation.setField", { service, option: field.option, value }).then(onDetail); };
  const showList = async (anchor: HTMLElement) => {
    const list = models.length ? models : await fetchModels();
    if (!list.length) return;
    openMenuAt(anchor, [...new Set(list)].map((m) => ({ label: m, checked: m === field.value, action: () => choose(m) })));
  };
  return (
    <>
    <Row title={field.title} detail={status || undefined}>
      <div style={{ width: 280, display: "flex", gap: 6 }}>
        <div className="combo">
          <input className="field" defaultValue={field.value} key={field.value} placeholder={field.placeholder} spellCheck={false}
            onBlur={(e) => choose(e.target.value.trim())}
            onKeyDown={(e) => {
              e.stopPropagation();
              if (e.key === "Enter") e.currentTarget.blur();
              if (e.key === "ArrowDown" && e.altKey) showList(e.currentTarget.parentElement as HTMLElement);
            }} />
          <button className="combo-arrow" title={t("模型")} onMouseDown={(e) => e.preventDefault()}
            onClick={(e) => showList(e.currentTarget.parentElement as HTMLElement)}><ChevronDown size={13} /></button>
        </div>
        <button className="btn" onClick={() => fetchModels()} title={t("刷新")}>↻</button>
      </div>
    </Row>
    {field.check && (
      // The saved model is checked against what the service offers now (as on the Mac).
      <Row title={<span className="model-check"><AlertTriangle size={14} /> {t("“%@”已不在可用模型中", field.check.saved)}</span>}
        detail={field.check.replacement ? t("翻译时会改用 %@。", field.check.replacement) : t("翻译时会使用默认模型。")}>
        {field.check.replacement && <button className="btn" onClick={() => choose(field.check!.replacement!)}>{t("改用 %@", field.check.replacement)}</button>}
      </Row>
    )}
    </>
  );
}

function StatusRow({ detail, canTest }: { detail: Detail; canTest: boolean }) {
  const [state, setState] = useState<{ message: string; icon?: "ok" | "warn" | "info"; busy?: boolean; action?: string }>({ message: t("测试服务是否可用") });
  const [testing, setTesting] = useState(false);
  const [installing, setInstalling] = useState(false);
  const [installError, setInstallError] = useState("");
  const [search, setSearch] = useState(0);
  useEffect(() => {
    let live = true;
    if (detail.isAgent) {
      setState({ message: "", busy: true });
      call("translation.status", { service: detail.id }).then((r) => { if (live && r) setState({ message: r.message, icon: r.ok ? "ok" : r.info ? "info" : "warn", action: r.action ?? undefined }); });
    } else setState({ message: t("测试服务是否可用") });
    return () => { live = false; };
  }, [detail.id, search]);
  // Signing in happens in a console window: looked at again when Folio comes back to the front.
  useEffect(() => {
    if (state.action !== "loginCodeBuddy") return;
    const again = () => setSearch((n) => n + 1);
    window.addEventListener("focus", again);
    return () => window.removeEventListener("focus", again);
  }, [state.action]);
  // CodeBuddy: WorkBuddy is here, its command line is not. npm installs it, then a sign-in in a console window.
  const install = async () => {
    setInstalling(true);
    setInstallError("");
    const r = await call("translation.installCodeBuddy").catch((e: any) => ({ ok: false, message: e.message }));
    setInstalling(false);
    if (r?.ok) setSearch((n) => n + 1); else setInstallError(r?.message ?? "");
  };
  return (
    <div className={`set-row${state.action === "installCodeBuddy" ? " stack" : ""}`}>
      <div className="main selectable" style={{ display: "flex", gap: 8, alignItems: "center", overflowWrap: "anywhere" }}>
        {state.busy && <span className="spinner" />}
        {state.icon === "ok" && <CheckCircle2 size={14} color="var(--green)" style={{ flex: "none" }} />}
        {state.icon === "warn" && <AlertTriangle size={14} color="var(--orange)" style={{ flex: "none" }} />}
        {state.icon === "info" && <Info size={14} color="var(--accent)" style={{ flex: "none", alignSelf: "flex-start", marginTop: 2 }} />}
        <span>{state.message}</span>
      </div>
      {state.action === "installCodeBuddy" && (
        <div className="ctl" style={{ justifyContent: "flex-start", flexDirection: "column", alignItems: "flex-start" }}>
          <div style={{ display: "flex", gap: 8, alignItems: "center" }}>
            <button className="btn primary" disabled={installing} onClick={install}>{installing ? t("正在安装…") : t("安装 CodeBuddy 命令行")}</button>
            {installing && <span className="spinner" />}
          </div>
          {installError && <div className="detail selectable" style={{ color: "var(--red)" }}>{installError}</div>}
        </div>
      )}
      {(state.action === "loginCodeBuddy" || canTest) && <div className="ctl">
        {state.action === "loginCodeBuddy" && <button className="btn" title={t("在终端打开 codebuddy，选择中国站并用 WorkBuddy 的腾讯账号登录")} onClick={() => call("translation.loginCodeBuddy")}>{t("在终端登录")}</button>}
        {canTest && <button className="btn" disabled={testing} onClick={async () => {
        setTesting(true);
        setState({ message: t("正在翻译一句话…"), busy: true });
        try { const r = await call("translation.test", { service: detail.id }); setState({ message: r.message, icon: r.ok ? "ok" : "warn" }); }
        catch (e: any) { setState({ message: e.message, icon: "warn" }); }
        setTesting(false);
      }}>{testing ? t("测试中…") : t("测试")}</button>}
      </div>}
    </div>
  );
}

export function ServiceSection({ compact }: { compact: boolean }) {
  const [data, setData] = useState<any>(null);
  const [detail, setDetail] = useState<Detail | null>(null);
  const load = async () => {
    const d = await call("translation.services");
    setData(d);
    setDetail(d.detail);
  };
  useEffect(() => { load(); return on("translation.servicesChanged", load); }, []);
  if (!data || !detail) return <div className="set-card"><div className="set-row"><span className="spinner" /></div></div>;
  const groups: any[] = data.groups;
  const reasoning = detail.reasoning;
  const profileValue = detail.selectedProfile ?? "";
  return (
    <>
      <div className="set-card">
        <Row title={t("翻译服务")}>
          <button className="btn service-picker" onClick={(e) => openMenuAt(e.currentTarget, groups.flatMap((g: any) => [
            { kind: "title", label: g.title } as MenuEntry,
            ...g.services.map((sv: any) => ({ label: sv.label, icon: <ServiceLogo id={sv.id} />, checked: sv.id === detail.id, action: async () => { setDetail(await call("translation.setService", { id: sv.id })); load(); } }) as MenuEntry),
          ]))}>
            <ServiceLogo id={detail.id} size={17} />
            <span className="label">{groups.flatMap((g: any) => g.services).find((sv: any) => sv.id === detail.id)?.label ?? detail.name}</span>
            <ChevronDown size={13} className="secondary" />
          </button>
        </Row>
        {detail.supportsProfiles && (
          <Row title={t("配置")}>
            <Select value={profileValue} options={[{ value: "", label: t("未保存为配置") }, ...detail.profiles.map((p) => ({ value: p.id, label: p.name }))]} onChange={async (v) => { setDetail(await call("translation.selectProfile", { service: detail.id, profile: v })); }} />
            <button className="btn" onClick={async () => {
              const suggested = await call<string>("translation.suggestProfileName", { service: detail.id });
              const name = await askText(t("保存为配置"), t("配置名称"), suggested, t("保存"));
              if (name?.trim()) setDetail(await call("translation.saveProfile", { service: detail.id, name }));
            }}>{t("存为配置…")}</button>
            {profileValue && <button className="btn" onClick={async () => {
              const p = detail.profiles.find((x) => x.id === profileValue);
              if (p && await confirm(t("删除配置“%@”？", p.name), t("会删除这个配置保存的地址、模型和 Key。"), t("删除"), true)) setDetail(await call("translation.deleteProfile", { service: detail.id, profile: p.id }));
            }}>{t("删除")}</button>}
          </Row>
        )}
        {detail.fields.map((f) => <FieldRow key={detail.id + f.option + (detail.selectedProfile ?? "")} service={detail.id} field={f} onDetail={setDetail} />)}
        {reasoning?.kind === "choices" && (
          <Row title={reasoning.title}><Select value={reasoning.current} options={reasoning.choices.map((c: any) => ({ value: c.value, label: c.title }))} onChange={async (v) => setDetail(await call("translation.setReasoning", { service: detail.id, value: v }))} /></Row>
        )}
        {/* Shown as they are, as on the Mac: a disclosure for one or two options only hid them. */}
        {!compact && detail.advanced.map((f: any) => <FieldRow key={f.option} service={detail.id} field={f} onDetail={setDetail} />)}
        {(detail.isAgent || (!compact && detail.category !== "free")) && <StatusRow detail={detail} canTest={!compact} />}
      </div>
      {detail.note && <Note>{detail.note}</Note>}
      {reasoning?.kind === "decided" && <Note>{reasoning.note}</Note>}
    </>
  );
}

/** The pages of the run the 翻译全文 sheet starts (not a setting: see TranslateSheet). */
interface RunPages { value: string; problem: string | null; onChange: (v: string) => void }

export function OptionsSection({ compact, pages }: { compact: boolean; pages?: RunPages }) {
  const [data, setData] = useState<any>(null);
  useEffect(() => { call("translation.services").then(setData); }, []);
  if (!data) return null;
  const o = data.options;
  const languages = data.languages.map((l: any) => ({ value: l.code, label: l.name }));
  const update = (patch: Record<string, unknown>) => {
    const options = { ...o, ...patch };
    setData({ ...data, options });
    call("translation.setOptions", { options });
  };
  return (
    <>
      <Header>{compact ? t("选项") : t("语言")}</Header>
      <Card>
        <Row title={t("原文语言")}><Select value={o.langIn} options={languages} onChange={(v) => update({ langIn: v })} /></Row>
        <Row title={t("译文语言")}><Select value={o.langOut} options={languages} onChange={(v) => update({ langOut: v })} /></Row>
        {compact && <OutputRows o={o} update={update} compact pages={pages} />}
      </Card>
      {compact && <>
        <Header>{t("翻译内容")}</Header>
        <Card><ContentRows o={o} update={update} /></Card>
      </>}
      {!compact && <>
        <Header>{t("输出")}</Header>
        <Card><OutputRows o={o} update={update} compact={false} /></Card>
        <Header>{t("翻译内容")}</Header>
        <Card>
          <ContentRows o={o} update={update} />
          <Row title={t("术语表文件（选填）")}>
            <span className="secondary ellipsis" style={{ maxWidth: 160 }}>{o.glossaryFile ? o.glossaryFile.split(/[\\/]/).pop() : t("未选择")}</span>
            {o.glossaryFile && <button className="btn" onClick={() => update({ glossaryFile: null })}>{t("清除")}</button>}
            <button className="btn" onClick={async () => { const path = await call<string | null>("translation.pickGlossary"); if (path) setData({ ...data, options: { ...o, glossaryFile: path } }); }}>{t("选择…")}</button>
          </Row>
        </Card>
        <Header>{t("术语")}</Header>
        <Card>
          <GlossaryRow language={o.langOut} languages={languages} />
          <Row title={t("记住翻译时找到的术语")}>
            <Switch on={o.rememberTerms !== false} onChange={(v) => update({ rememberTerms: v })} />
          </Row>
        </Card>
        <Header>{t("速度")}</Header>
        <Card>
          <ParallelRows />
          <Row title={t("自动翻译新添加的论文")}>
            <AutoTranslateSwitch />
          </Row>
          <TranslationNotificationsRow />
          <Row title={t("同时请求数")}><Select value={o.concurrency ?? 0} options={[0, 1, 2, 4, 8, 12, 16].map((n) => ({ value: n, label: n === 0 ? t("自动") : String(n) }))} onChange={(v) => update({ concurrency: v === 0 ? null : v })} /></Row>
          <Row title={t("重新翻译（不使用缓存）")}><Switch on={o.ignoreCache} onChange={(v) => update({ ignoreCache: v })} /></Row>
        </Card>
      </>}
    </>
  );
}

function OutputRows({ o, update, compact, pages }: { o: any; update: (p: Record<string, unknown>) => void; compact: boolean; pages?: RunPages }) {
  return (
    <>
      <Row title={t("生成")}><Select value={o.outputs} options={[{ value: "both", label: t("纯译文和双语对照") }, { value: "mono", label: t("仅纯译文") }, { value: "dual", label: t("仅双语对照") }]} onChange={(v) => update({ outputs: v })} /></Row>
      {o.outputs !== "mono" && <Row title={t("双语排版")}><Select value={o.dualLayout} options={[{ value: "sideBySide", label: t("原文与译文左右并排") }, { value: "alternatingPages", label: t("原文页与译文页交替") }]} onChange={(v) => update({ dualLayout: v })} /></Row>}
      {!compact && <Row title={t("再次翻译")}><Select value={o.duplicates} options={[{ value: "keepBoth", label: t("保留两者") }, { value: "replace", label: t("替换旧的译文") }]} onChange={(v) => update({ duplicates: v })} /></Row>}
      {pages && <Row title={t("页码范围（选填）")} detail={pages.problem && <span className="status-bad">{pages.problem}</span>}>
        <input className="field set-field" value={pages.value} placeholder={t("全部，例如 1-3,5")} spellCheck={false}
          onChange={(e) => pages.onChange(e.target.value)} onKeyDown={(e) => e.stopPropagation()} />
      </Row>}
    </>
  );
}

/** What gets translated besides the body text: the same switches in 设置 and in the 翻译全文 sheet. */
function ContentRows({ o, update }: { o: any; update: (p: Record<string, unknown>) => void }) {
  // Words in pictures are read by Windows' own OCR, which may lack the paper's language.
  const [ocr, setOcr] = useState<{ missing: boolean; language: string } | null>(null);
  const [installing, setInstalling] = useState(false);
  const [ocrMessage, setOcrMessage] = useState("");
  useEffect(() => { if (o.translateImageText) call("translation.ocrStatus").then(setOcr).catch(() => setOcr(null)); }, [o.translateImageText, o.langIn]);
  return (
    <>
      <Row title={t("翻译表格")}><Switch on={o.translateTables} onChange={(v) => update({ translateTables: v })} /></Row>
      <Row title={t("翻译图片中的文字")}>
        <Switch on={!!o.translateImageText} onChange={(v) => update({ translateImageText: v })} />
      </Row>
      {o.translateImageText && ocr?.missing && (
        <Row title={<span style={{ display: "inline-flex", gap: 6, alignItems: "center" }}><AlertTriangle size={14} color="var(--orange)" />{t("Windows 没有安装%@的文字识别", ocr.language)}</span>}
          detail={ocrMessage || undefined}>
          <button className="btn" disabled={installing} onClick={async () => {
            setInstalling(true);
            const r = await call("translation.installOcr").catch((e: any) => ({ ok: false, message: e.message }));
            setInstalling(false);
            setOcrMessage(r?.message ?? "");
            if (r?.ok) call("translation.ocrStatus").then(setOcr);
          }}>{installing ? t("正在安装…") : t("安装…")}</button>
        </Row>
      )}
      <Row title={t("翻译参考文献")}><Switch on={o.translateReferences} onChange={(v) => update({ translateReferences: v })} /></Row>
    </>
  );
}

export function TranslationPane() {
  return (
    <>
      <ServiceSection compact={false} />
      <OptionsSection compact={false} />
      <Header>{t("翻译引擎")}</Header>
      <Card><Row title={t("翻译日志")}><button className="btn" onClick={() => call("translation.revealLogs")}>{t("在资源管理器中显示")}</button></Row></Card>
    </>
  );
}

interface Term { id: string; source: string; target: string; enabled: boolean; extracted: boolean; paper?: string | null }
type Language = { value: string; label: string };

/** Folio's glossary in a line: how many terms the language being translated into has, and the sheet that manages them. */
function GlossaryRow({ language, languages }: { language: string; languages: Language[] }) {
  const [count, setCount] = useState<number | null>(null);
  const load = () => { call("glossary.list", { language }).then((g) => setCount(g.terms.length)).catch(() => setCount(null)); };
  useEffect(load, [language]);
  return (
    <Row title={t("术语表")}>
      {count !== null && <span className="secondary" style={{ fontVariantNumeric: "tabular-nums" }}>{t("%lld 条术语", count)}</span>}
      <button className="btn" onClick={() => openSheet((close) => <GlossarySheet language={language} languages={languages} close={close} />).then(load)}>{t("管理…")}</button>
    </Row>
  );
}

/** The terms of a language: looked through, changed, switched off, removed, added, and moved as CSV. What is typed is
 *  saved when the field is left. */
export function GlossarySheet({ language: initial, languages, close }: { language: string; languages: Language[]; close: () => void }) {
  const [language, setLanguage] = useState(initial);
  const [terms, setTerms] = useState<Term[]>([]);
  const [query, setQuery] = useState("");
  const [source, setSource] = useState("");
  const [target, setTarget] = useState("");
  const sourceRef = useRef<HTMLInputElement>(null);
  // Bumped to put back what a field held when what was typed into it is not kept.
  const [revision, setRevision] = useState(0);
  const apply = (g: any) => { if (g?.terms) setTerms(g.terms); };
  useEffect(() => { call("glossary.list", { language }).then(apply); }, [language]);
  const needle = query.trim().toLowerCase();
  const shown = needle ? terms.filter((x) => x.source.toLowerCase().includes(needle) || x.target.toLowerCase().includes(needle)) : terms;
  const canAdd = !!source.trim() && !!target.trim();
  const add = async () => {
    if (!canAdd) return;
    apply(await call("glossary.save", { language, source, target }));
    setSource(""); setTarget("");
    sourceRef.current?.focus();
  };
  // An emptied field is not saved: the term stays as it was until it has both sides again.
  const change = (term: Term, patch: { source?: string; target?: string; enabled?: boolean }) => {
    if ((patch.source !== undefined && !patch.source.trim()) || (patch.target !== undefined && !patch.target.trim())) { setRevision((n) => n + 1); return; }
    call("glossary.save", { language, id: term.id, ...patch }).then(apply);
  };
  return (
    <Sheet className="glossary" width={680} onEscape={close} actions={
      <>
        {/* Import and export in one menu, as on the Mac; a term is deleted from its row. */}
        <button className="btn left icon-only" title={t("导入、导出或删除术语")} onClick={(e) => openMenuAt(e.currentTarget, [
          { label: t("导入 CSV…"), action: () => call("glossary.import", { language }).then(apply) },
          { label: t("导出 CSV…"), disabled: !terms.length, action: () => call("glossary.export", { language }) },
        ])}><Ellipsis size={15} /></button>
        <button className="btn primary" onClick={close}>{t("完成")}</button>
      </>}>
      <div className="glossary-top">
        <div className="main">
          <h2>{t("术语表")}</h2>
          <div className="secondary" style={{ fontVariantNumeric: "tabular-nums" }}>{t("%lld 条术语", terms.length)}</div>
        </div>
        <span className="secondary">{t("译文语言")}</span>
        <Select value={language} options={languages} onChange={setLanguage} />
        <SearchBox value={query} onChange={setQuery} placeholder={t("搜索")} />
      </div>
      <div className="glossary-list">
        <div className="glossary-row head"><span /><span>{t("原文")}</span><span>{t("译文")}</span><span>{t("来源")}</span><span /></div>
        <div className="glossary-rows">
          {shown.map((term) => (
            <div key={term.id + ":" + revision} className={`glossary-row${term.enabled ? "" : " off"}`}>
              <label className="checkbox" title={t("取消勾选后保留在列表中，但翻译时不使用")}><input type="checkbox" aria-label={t("启用")} checked={term.enabled} onChange={(e) => change(term, { enabled: e.target.checked })} /></label>
              <Field className="plain" value={term.source} onCommit={(v) => change(term, { source: v })} />
              <Field className="plain" value={term.target} onCommit={(v) => change(term, { target: v })} />
              <span className="secondary ellipsis" title={term.paper ?? undefined}>{term.extracted ? (term.paper ? t("自动提取 · %@", term.paper) : t("自动提取")) : t("手动添加")}</span>
              <button className="glossary-remove" title={t("删除")} onClick={() => call("glossary.remove", { language, ids: [term.id] }).then(apply)}><Trash2 size={13} /></button>
            </div>
          ))}
          {!terms.length && <div className="glossary-empty"><b>{t("还没有术语")}</b><span>{t("在下方添加术语，或用大模型翻译一篇论文：提取到的术语会出现在这里")}</span></div>}
          {terms.length > 0 && !shown.length && <div className="glossary-empty"><b>{t("没有找到结果")}</b></div>}
        </div>
      </div>
      <div className="glossary-add">
        <input ref={sourceRef} className="field" value={source} placeholder={t("原文术语")} spellCheck={false} onChange={(e) => setSource(e.target.value)} onKeyDown={(e) => { e.stopPropagation(); if (e.key === "Enter") add(); }} />
        <input className="field" value={target} placeholder={t("译文")} spellCheck={false} onChange={(e) => setTarget(e.target.value)} onKeyDown={(e) => { e.stopPropagation(); if (e.key === "Enter") add(); }} />
        <button className="btn" disabled={!canAdd} onClick={add}>{t("添加")}</button>
      </div>
    </Sheet>
  );
}

/** How many papers run at once: per service (rate limits, a local agent's load) and in all (this PC's work). */
function ParallelRows() {
  const perService = useStore((x) => x.settings.translationParallelJobs ?? 2);
  const total = useStore((x) => x.settings.translationParallelTotal ?? 6);
  return (
    <>
      <Row title={t("同一服务同时翻译")}>
        <Select value={perService} options={[1, 2, 3, 4].map((n) => ({ value: n, label: t("%lld 篇", n) }))} onChange={(v) => setSetting("translationParallelJobs", v)} />
      </Row>
      <Row title={t("同时翻译总数")}>
        <Select value={total} options={[2, 4, 6, 8].map((n) => ({ value: n, label: t("%lld 篇", n) }))} onChange={(v) => setSetting("translationParallelTotal", v)} />
      </Row>
    </>
  );
}

/** 自动翻译新添加的论文 (off by default). */
function AutoTranslateSwitch() {
  const on = useStore((x) => x.settings.autoTranslateImports === true);
  return <Switch on={on} onChange={(v) => setSetting("autoTranslateImports", v)} />;
}

function TranslationNotificationsRow() {
  const enabled = useStore((state) => state.settings.translationCompletionNotifications === true);
  const active = useStore((state) => state.active);
  const [blocked, setBlocked] = useState(false);
  const refresh = async () => setBlocked(await call<boolean>("translation.notificationsBlocked"));
  useEffect(() => {
    if (!enabled || !active) return;
    let current = true;
    call<boolean>("translation.notificationsBlocked").then((value) => { if (current) setBlocked(value); });
    return () => { current = false; };
  }, [enabled, active]);
  return <>
    <Row title={t("PDF 翻译完成通知")}>
      <Switch on={enabled} onChange={async (value) => {
        await setSetting("translationCompletionNotifications", value);
        if (value) await refresh();
      }} />
    </Row>
    {enabled && blocked && (
      <Row title={t("系统设置未允许 Folio 发送通知")}>
        <button className="btn" onClick={() => call("translation.openNotificationSettings")}>{t("打开系统通知设置")}</button>
      </Row>
    )}
  </>;
}

/** "Alt+D" for display: "Alt + D". */
const shortcutLabel = (value: string) => value.split("+").join(" + ");

/** A button that shows a shortcut and records a new one when clicked (Esc cancels, Backspace restores the default). */
export function ShortcutRecorder({ value, onChange }: { value: string; onChange: (v: string) => void }) {
  const [recording, setRecording] = useState(false);
  useEffect(() => {
    if (!recording) return;
    const key = (e: KeyboardEvent) => {
      e.preventDefault(); e.stopPropagation();
      if (["Control", "Alt", "Shift", "Meta"].includes(e.key)) return;
      if (e.key === "Escape") { setRecording(false); return; }
      if (e.key === "Backspace" && !e.ctrlKey && !e.altKey) { onChange("Alt+D"); setRecording(false); return; }
      const fn = /^F\d+$/.test(e.code);
      // A plain letter would get in the way of typing and of the reader's own keys.
      if (!e.ctrlKey && !e.altKey && !fn) return;
      onChange([e.ctrlKey && "Ctrl", e.altKey && "Alt", e.shiftKey && "Shift", e.code.replace(/^Key|^Digit/, "")].filter(Boolean).join("+"));
      setRecording(false);
    };
    window.addEventListener("keydown", key, true);
    return () => window.removeEventListener("keydown", key, true);
  }, [recording]);
  return <button className={`btn shortcut${recording ? " recording" : ""}`} title={t("点按后按下新的快捷键；Backspace 恢复默认")} onClick={() => setRecording((v) => !v)}>{recording ? t("请按下快捷键…") : shortcutLabel(value)}</button>;
}

/** What this run is expected to take, for services that charge: the tokens, and the cost where the model's public
 *  price is known. Worked out again whenever the service, the model or what is translated changes. */
function EstimateLine({ files, pages }: { files: FileRec[]; pages: string }) {
  const [text, setText] = useState<string | null>(null);
  useEffect(() => {
    let latest = 0, timer = 0;
    const load = () => {
      const mine = ++latest;
      call("translation.estimate", { files: files.map((f) => f.id), pages }).then((line) => { if (mine === latest) setText(line ?? null); }).catch(() => {});
    };
    // Pages being typed: once they are.
    timer = window.setTimeout(load, pages ? 400 : 0);
    // A moment after the last change: typing a model's name is several of them.
    const off = on("translation.estimateChanged", () => { window.clearTimeout(timer); timer = window.setTimeout(load, 400); });
    return () => { latest = -1; window.clearTimeout(timer); off(); };
  }, [files.map((f) => f.id).join(","), pages]);
  return text ? <Note>{text}</Note> : null;
}

/** "翻译…": confirm service, languages and outputs for this run (they become the new defaults; the pages do not). */
export function TranslateSheet({ files, close }: { files: FileRec[]; close: () => void }) {
  const s = getState();
  // This run's pages only: a range typed for one paper is not every later paper's.
  const [pages, setPages] = useState("");
  const [problem, setProblem] = useState<string | null>(null);
  const checked = useRef(0);
  const changePages = (value: string) => {
    setPages(value);
    const mine = ++checked.current;
    call<string | null>("translation.checkPages", { pages: value }).then((p) => { if (mine === checked.current) setProblem(p ?? null); }).catch(() => {});
  };
  const title = files.length > 1 ? t("%lld 篇文献", files.length) : s.items.get(files[0].itemId)?.title ?? files[0].fileName;
  return (
    <Sheet className="settings" title={t("翻译全文")} width={560} onEscape={close} actions={
      <>
        <button className="btn" onClick={close}>{t("取消")}</button>
        <button className="btn primary" disabled={problem != null} onClick={() => { close(); call("translation.start", { files: files.map((f) => f.id), pages }); }}>{t("开始翻译")}</button>
      </>}>
      <div className="secondary ellipsis" title={title} style={{ marginBottom: 8 }}>{title}</div>
      <div className="body" style={{ maxHeight: "72vh" }}>
        <ServiceSection compact />
        <OptionsSection compact pages={{ value: pages, problem, onChange: changePages }} />
        <EstimateLine files={files} pages={pages} />
      </div>
    </Sheet>
  );
}
