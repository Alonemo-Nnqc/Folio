// Development in a plain browser, around mock.ts (the app's own made-up data, left as it is): the calls it leaves
// without an answer, so that the reader, the list's scopes and its search can be previewed too. main.tsx loads this
// only when there is no host, as it does mock.ts: nothing here is part of what the app runs.
import { emitLocal } from "../rpc";
import { t } from "../i18n";

type Call = (method: string, params: any) => Promise<any>;

/** The sample paper (dev/sample.pdf, made by dev/make-sample-pdf.mjs), which vite.config.ts serves in development. */
const SAMPLE = "/__dev__/sample.pdf";

/** A look to start with, for screenshots and quick checks: /?theme=minimal&mode=dark (then #settings for its window). */
const query = new URLSearchParams(location.search);
/** Where the last theme and look stay between visits, as the app keeps them in its settings. */
const KEPT = "folio-dev-look";

/** What the reader shows in its own words, as Api/Reader.cs gives them. */
const labels = () => ({
  page: t("第 %lld 页", 0).replace("0", "%d"), thumbnails: t("缩略图"), outline: t("目录"), annotations: t("批注"), hits: t("查找结果"),
  noAnnotations: t("没有批注"), noAnnotationsDetail: t("选中文字后用工具栏添加高亮"), noOutline: t("没有目录"), noOutlineDetail: t("这份 PDF 没有内置目录"),
  noMatches: t("未找到"), searchHint: t("在工具栏搜索框中输入，结果会列在这里"), openFailed: t("无法打开这个 PDF"), encrypted: t("这个 PDF 需要密码"),
  Highlight: t("高亮"), Underline: t("下划线"), StrikeOut: t("删除线"), Text: t("便签"), FreeText: t("文本框"), Ink: t("手绘"), Square: t("方框"),
});

export function extendMock(next: Call): Call {
  // The list, as the app's library answers a scope, a search and a sort.
  let library: any = null, scope = "all", text = "", whole = false, sort: { column: string | null; ascending: boolean } = { column: null, ascending: true };

  const inScope = (id: string) => {
    const groups = (g: string): string[] => [g, ...(library.childGroups[g] ?? []).flatMap(groups)];
    const inGroup = (item: string, g: string) => (library.itemGroups[item] ?? []).some((x: string) => groups(g).includes(x));
    if (scope === "all" || scope === "recent") return true;
    if (scope === "trash") return false;
    if (scope === "unfiled") return !(library.itemGroups[id] ?? []).length;
    if (scope.startsWith("status:")) return library.items.find((i: any) => i.id === id)?.readStatus === Number(scope.slice(7));
    if (scope.startsWith("tag:")) return (library.itemTags[id] ?? []).includes(scope.slice(4));
    if (scope.startsWith("group:")) return inGroup(id, scope.slice(6));
    return true;
  };
  const rowsNow = () => {
    const q = text.trim().toLowerCase();
    const hit = (i: any) => !q || [i.title, i.authorsList, i.source, i.abstract ?? "", ...(library.itemTags[i.id] ?? []).map((id: string) => library.tags.find((x: any) => x.id === id)?.name ?? "")]
      .join(" ").toLowerCase().includes(q);
    const rows = library.items.filter((i: any) => (whole || inScope(i.id)) && hit(i));
    const column = sort.column;
    if (column) {
      const of = (i: any) => i[column] ?? "";
      rows.sort((a: any, b: any) => (typeof of(a) === "number" ? of(a) - of(b) : String(of(a)).localeCompare(String(of(b)), "zh")) * (sort.ascending ? 1 : -1));
    }
    return rows.map((i: any) => i.id);
  };
  const emitRows = () => emitLocal("rows", { rows: rowsNow(), scope, searchText: text, searchWholeLibrary: whole, includeFulltext: false, sortColumn: sort.column, sortAscending: sort.ascending });

  // Annotations are shown as made and given an id, but written nowhere: there is no paper behind the sample.
  let number = 1000;
  const resolved = (temp: string | undefined) => ({ cmd: "resolved", map: temp ? [{ temp, id: `${number++}R` }] : [] });

  return async (method, params) => {
    if (!library && method === "app.boot") {
      const boot = await next(method, params);
      library = boot.library;
      scope = boot.rows.scope; text = boot.rows.searchText;
      // The look of the last time, as the app keeps it in its settings; the address asks for one of its own.
      let kept: Record<string, string> = {};
      try { kept = JSON.parse(localStorage.getItem(KEPT) ?? "{}"); } catch { kept = {}; }
      for (const [key, param] of [["theme", query.get("theme") || null], ["appearance", query.get("mode") || null]] as const) {
        const value = param ?? kept[key];
        if (value) { await next("settings.set", { key, value }); boot.settings[key] = value; }
      }
      return boot;
    }
    const answer = await handle(method, params);
    if (method === "settings.set" && (params.key === "theme" || params.key === "appearance")) {
      try { localStorage.setItem(KEPT, JSON.stringify({ ...JSON.parse(localStorage.getItem(KEPT) ?? "{}"), [params.key]: params.value })); } catch { }
    }
    return answer;
  };

  /** The calls mock.ts leaves without an answer; the rest go on to it. */
  async function handle(method: string, params: any): Promise<any> {
    switch (method) {
      case "reader.labels": return labels();
      case "reader.openFile": return { session: `dev-${params.file}`, url: SAMPLE, state: null };
      case "reader.url": return SAMPLE;
      case "reader.changedOnDisk": return false;
      case "reader.markup": return resolved(undefined);
      case "reader.ink": case "reader.rectangle": case "reader.addText": return resolved(params.temp);
      case "reader.modify": case "reader.remove": case "reader.erase": return null;
      case "reader.close": case "reader.savePosition": case "reader.viewed": case "reader.seen": case "reader.undo": case "reader.redo":
      case "reader.exportHighlights": case "reader.textBlocks": case "reader.paragraphCommit": return null;
      case "library.scope": scope = params.scope; emitRows(); return null;
      case "library.search": text = params.text ?? ""; emitRows(); return null;
      case "library.searchWhole": whole = !!params.on; emitRows(); return null;
      case "library.sort": sort = { column: params.column ?? null, ascending: params.ascending !== false }; emitRows(); return null;
      case "library.select": case "library.fulltext": return null;
      default: return next(method, params);
    }
  }
}
