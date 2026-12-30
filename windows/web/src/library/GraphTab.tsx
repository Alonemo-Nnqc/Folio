import { useEffect, useMemo, useRef, useState } from "react";
import { BookOpen, ChevronDown, ChevronLeft, FileText, Folder, Library, ListFilter, Maximize, ScanSearch, Waypoints } from "lucide-react";
import { mountPaperGraph, type GraphData, type GraphScope, type PaperGraphView, type ViewOptions } from "@folio/paper-graph";
import { call, on } from "../rpc";
import { t } from "../i18n";
import { getState, groupsForMenus, setState, useStore } from "../store";
import { linkEntries, revealInLibrary } from "../commands";
import { openSheet } from "../ui/sheet";
import { openMenu, openMenuAt, sep, type MenuEntry } from "../ui/menu";
import { SearchBox, Segmented } from "../ui/controls";
import { graphName, SettingsButton, TabBar } from "./LibraryPage";
import { FindLinkedSheet } from "./LinkSheets";
import { detached, ReturnToTabsButton } from "../ui/detach";

const parse = (scope: string): GraphScope => scope.startsWith("group:") ? { kind: "group", id: scope.slice(6) } : scope.startsWith("paper:") ? { kind: "paper", id: scope.slice(6) } : { kind: "library" };
const written = (scope: GraphScope) => (scope.kind === "library" ? "library" : `${scope.kind}:${scope.id}`);

/** How far from the paper in the middle: the choices in the title row, and the names of the circles. */
const levelNames = () => [t("直接关联"), t("二级关联"), t("三级关联")];

const labels = () => ({
  circles: levelNames(),
  open: t("打开"), center: t("以它为中心"), reveal: t("在文献库中显示"), close: t("关闭"), noFile: t("没有 PDF"), find: t("查找参考文献与相关论文…"),
  empty: t("还没有相互关联的论文"), emptyDetail: t("互相引用或已关联的论文会显示在这里"),
  emptyPaper: t("这篇论文还没有关联其他论文"), emptyPaperDetail: t("添加参考文献或相关论文后，会围绕它显示"),
  references: t("参考文献"), citedBy: t("被引自"), related: t("相关论文"), count: t("%d 篇论文"),
  thisCites: t("本文引用的论文"), citesThis: t("引用本文的论文"), chosenCites: t("所选论文引用的论文"), citesChosen: t("引用所选论文的论文"),
  arrows: t("箭头由引用方指向被引用的论文"),
});

/** The tab shows this now. */
function turnTab(scope: string) {
  if (getState().tabs.some((tab) => tab.graph && tab.graph !== scope)) setState({ tabs: getState().tabs.map((tab) => (tab.graph ? { ...tab, graph: scope } : tab)) });
}

/** 关联图 (REF-09): the library's papers and who cites whom, drawn by the page shared with macOS (shared/paper-graph);
 *  what it shows is chosen in the title row, as on the Mac. */
export function GraphTab({ scope, visible }: { scope: string; visible: boolean }) {
  const captionWidth = useStore((s) => s.captionWidth);
  const dark = useStore((s) => s.dark);
  const name = useStore((s) => graphName(s, scope));
  const root = useRef<HTMLDivElement>(null);
  const field = useRef<HTMLInputElement>(null);
  const view = useRef<PaperGraphView | null>(null);
  const [count, setCount] = useState<number | null>(null);
  const [options, setOptions] = useState<ViewOptions>({ levels: 1, auto: true, related: true, unlinked: false });
  const [query, setQuery] = useState("");
  /** What was looked at before, for the back button. */
  const [history, setHistory] = useState<string[]>([]);
  /** The scope the graph shows, so that its own changes are not given back to it. */
  const given = useRef("");
  const shown = useRef("");
  const seen = useRef(visible);
  const stale = useRef(false);

  const load = async (opened = false) => {
    stale.current = false;
    const result = await call<(GraphData & { status?: string; busy?: boolean }) | null>("graph.data", { opened }).catch(() => null);
    if (!result || !view.current) return;
    const { status, busy, ...data } = result, text = JSON.stringify(data);
    const first = !shown.current;
    if (text !== shown.current) {
      shown.current = text;
      if (first) view.current.setScope(parse(given.current), data); else view.current.setData(data);
    }
    view.current.setStatus(status ?? null, busy);
  };

  useEffect(() => {
    given.current = scope;
    const graph = view.current = mountPaperGraph(root.current!, labels(), (message) => {
      switch (message.type) {
        case "shown": setCount(message.count); return;
        case "scope": {
          // (Told of while the graph is being given its scope: the tab has it already then.)
          const next = written(message.scope), last = given.current;
          if (next === last) return;
          given.current = next;
          setHistory((list) => [...list, last]);
          turnTab(next);
          return;
        }
        case "menu": {
          const item = getState().items.get(message.id);
          if (!item) return;
          openMenu([
            ...(item.defaultFileId ? [{ label: t("打开"), icon: <BookOpen size={15} />, action: () => open(item.id) }] : []),
            ...(given.current === `paper:${item.id}` ? [] : [{ label: t("以它为中心"), icon: <Waypoints size={15} />, action: () => turnTab(`paper:${item.id}`) }]),
            { label: t("在文献库中显示"), icon: <ScanSearch size={15} />, action: () => reveal(item.id) },
            sep,
            // (Without the last two: a line, and the graph.)
            ...linkEntries(item),
          ], message.x, message.y);
          return;
        }
        case "find": openSheet((close) => <FindLinkedSheet itemId={message.id} close={close} />); return;
        case "open": open(message.id); return;
        case "reveal": reveal(message.id);
      }
    }, { wheel: "zoom" });
    const open = (id: string) => { call("item.open", { id }); if (detached) call("window.showMain"); };
    const reveal = (id: string) => { revealInLibrary(id); if (detached) call("window.showMain"); };
    load(true);
    let timer = 0;
    // The library changed: papers, links, groups. Drawn anew only if what it shows did, and only while it is seen.
    const reload = () => { clearTimeout(timer); if (seen.current) timer = window.setTimeout(() => load(), 250); else stale.current = true; };
    const stops = [
      on("library", reload),
      on("graph.changed", ({ status, busy, citations }: { status?: string; busy?: boolean; citations: boolean }) => { graph.setStatus(status ?? null, busy); if (citations) reload(); }),
      on("graph.command", (command: "find" | "in" | "out" | "fit" | "back") => {
        if (command === "find") { field.current?.focus(); field.current?.select(); }
        else if (command === "fit") graph.fit();
        else if (command === "back") back.current();
        else graph.zoom(command === "in" ? 1.35 : 1 / 1.35);
      }),
    ];
    return () => { clearTimeout(timer); stops.forEach((stop) => stop()); graph.destroy(); view.current = null; };
  }, []);

  // Chosen here or elsewhere (以它为中心, the menu, 显示关联图 in the library): what was shown can be gone back to.
  const returning = useRef(false);
  useEffect(() => {
    if (scope === given.current) return;
    const last = given.current;
    given.current = scope;
    if (!returning.current) setHistory((list) => [...list, last]);
    returning.current = false;
    view.current?.setScope(parse(scope));
  }, [scope]);
  useEffect(() => { seen.current = visible; if (visible) { if (stale.current) load(); root.current?.focus({ preventScroll: true }); } }, [visible]);
  useEffect(() => { view.current?.setOptions(options); }, [options]);
  useEffect(() => { view.current?.search(query); }, [query]);

  const back = useRef(() => {});
  back.current = () => {
    // (A group or a paper deleted meanwhile is passed over.)
    const list = [...history];
    let last = list.pop();
    while (last !== undefined && (last === scope || !graphName(getState(), last))) last = list.pop();
    setHistory(list);
    if (last !== undefined) { returning.current = true; turnTab(last); }
  };

  const isPaper = scope.startsWith("paper:");
  const scopes = (): MenuEntry[] => [
    { label: t("整个文献库"), icon: <Library size={15} />, checked: scope === "library", action: () => turnTab("library") },
    ...(isPaper ? [{ label: name.length > 48 ? name.slice(0, 47) + "…" : name, icon: <FileText size={15} />, checked: true, action: () => {} }] : []),
    sep,
    ...groupsForMenus(getState()).map(({ group, depth }) => ({ label: group.name, icon: <Folder size={15} />, indent: depth, checked: scope === `group:${group.id}`, action: () => turnTab(`group:${group.id}`) })),
  ];
  const toggle = (key: "auto" | "related" | "unlinked") => () => setOptions((now) => ({ ...now, [key]: !now[key] }));
  const shows = (): MenuEntry[] => [
    { label: t("自动补全的引用"), checked: options.auto, action: toggle("auto") },
    { label: t("相关论文"), checked: options.related, action: toggle("related") },
    ...(isPaper ? [] : [{ label: t("没有关联的论文"), checked: options.unlinked, action: toggle("unlinked") }]),
  ];
  const levels = useMemo(() => {
    const tips = [t("只显示与它直接关联的论文"), t("加上与直接关联的论文有关联的论文"), t("再加上与二级关联的论文有关联的论文")];
    return levelNames().map((label, index) => ({ value: index + 1, label, title: tips[index] }));
  }, []);
  const subtitle = count === null ? name : t("%@ · %lld 篇", name, count);

  return (
    <div className="graph-tab window" style={{ display: visible ? "flex" : "none" }}>
      <div className="titlebar-row drag" style={{ paddingLeft: 10, paddingRight: captionWidth + 8 }}>
        <SettingsButton />
        <ReturnToTabsButton tabKey="graph" />
        {history.length > 0 && <button className="glass-button" title={t("返回上一个关联图")} aria-label={t("返回上一个关联图")} onClick={() => back.current()}><ChevronLeft size={18} strokeWidth={1.8} /></button>}
        <div className="list-title doc-title">
          <div className="name ellipsis">{t("关联图")}</div>
          <div className="count ellipsis" title={name}>{subtitle}</div>
        </div>
        {isPaper && <Segmented className="graph-levels" value={options.levels} onChange={(n) => setOptions((now) => ({ ...now, levels: n }))} options={levels} />}
        <div className="glass-group graph-tools">
          <button className="wide" title={t("选择显示哪些论文")} aria-label={t("范围")} onClick={(e) => openMenuAt(e.currentTarget, scopes())}><Library size={16} strokeWidth={1.7} /><ChevronDown size={11} strokeWidth={2} /></button>
          <button className="wide" title={t("显示内容")} aria-label={t("显示内容")} onClick={(e) => openMenuAt(e.currentTarget, shows())}><ListFilter size={16} strokeWidth={1.7} /><ChevronDown size={11} strokeWidth={2} /></button>
          <button title={t("适合窗口")} aria-label={t("适合窗口")} onClick={() => view.current?.fit()}><Maximize size={15} strokeWidth={1.8} /></button>
        </div>
        <SearchBox inputRef={field} value={query} onChange={setQuery} placeholder={t("查找论文")} onKeyDown={(e) => { if (e.key === "Enter") view.current?.next(); }} />
      </div>
      <TabBar />
      <div ref={root} className="graph-page" data-theme={dark ? "dark" : "light"} />
    </div>
  );
}
