import { useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import { Circle, CircleCheck, CircleHelp, FileSearch, WifiOff } from "lucide-react";
import { call } from "../rpc";
import { t } from "../i18n";
import { getState, groupsForMenus, linkedPapers, scopeGroupId, useStore, type Item, type LinkKind } from "../store";
import { SearchBox, Segmented, Select } from "../ui/controls";
import { Sheet } from "../ui/sheet";

/** A work OpenAlex lists for a paper (links.find). `known`: the paper of the library it is. */
interface Work { id: string; title: string; authors: string; year?: number; source?: string; pdf: boolean; known?: string }
type Found = { state: "loading" | "notFound" | "offline" } | { state: "found"; references: Work[]; related: Work[] };

const matches = (query: string, text: string) => {
  const lower = text.toLowerCase();
  return query.toLowerCase().split(/\s+/).filter(Boolean).every((word) => lower.includes(word));
};
const toggled = (set: ReadonlySet<string>, id: string) => { const next = new Set(set); if (!next.delete(id)) next.add(id); return next; };

/** How many rows are drawn at first, and how many more each time the end comes into sight. */
const PAGE = 100;

/** Papers to tick. A long list is drawn as far as it is scrolled. */
function CheckList<T extends { id: string }>({ rows, empty, render }: { rows: T[]; empty: string; render: (row: T) => ReactNode }) {
  const [limit, setLimit] = useState(PAGE);
  if (rows.length === 0) return <div className="check-list"><Empty icon={<FileSearch size={30} strokeWidth={1.4} />} text={empty} /></div>;
  return (
    <div className="check-list" role="listbox" aria-multiselectable
      onScroll={(e) => { const el = e.currentTarget; if (el.scrollTop + el.clientHeight > el.scrollHeight - 300 && limit < rows.length) setLimit(limit + PAGE); }}>
      {rows.slice(0, limit).map(render)}
    </div>
  );
}

/** A paper to tick: the whole row is the target. */
function CheckRow({ on, title, detail, mark, disabled, onToggle }: { on: boolean; title: string; detail: string; mark?: { text: string; tone: string }; disabled?: boolean; onToggle: () => void }) {
  return (
    <button type="button" className={`check-row${on ? " on" : ""}`} role="option" aria-selected={on} disabled={disabled} onClick={onToggle}>
      {on ? <CircleCheck size={16} strokeWidth={2} /> : <Circle size={16} strokeWidth={1.5} />}
      <span className="text"><span className="title">{title}</span>{detail && <span className="detail ellipsis">{detail}</span>}</span>
      {mark && <span className={`check-mark ${mark.tone}`}>{mark.text}</span>}
    </button>
  );
}

function Empty({ icon, text, detail, children }: { icon?: ReactNode; text: string; detail?: string; children?: ReactNode }) {
  return <div className="check-empty">{icon}<div className="big">{text}</div>{detail && <div>{detail}</div>}{children}</div>;
}

const paperDetail = (item: Item) => [item.authorsList, item.year, item.source].filter(Boolean).join(" · ");

/** "从文献库选择…": papers of the library noted as another's references, or as related to it (REF-04). */
export function LinkExistingSheet({ itemId, close }: { itemId: string; close: () => void }) {
  const items = useStore((s) => s.items);
  const paper = items.get(itemId);
  const [kind, setKind] = useState<LinkKind>("reference");
  const [query, setQuery] = useState("");
  const [picked, setPicked] = useState<ReadonlySet<string>>(new Set());
  const field = useRef<HTMLInputElement>(null);
  useEffect(() => field.current?.focus(), []);
  // Newest first; what is linked already is left out.
  const candidates = useMemo(() => {
    const linked = new Set(linkedPapers(getState(), itemId, kind));
    return [...items.values()].filter((i) => !i.trashed && i.id !== itemId && !linked.has(i.id) && i.tracksReading
      && matches(query, `${i.title} ${i.authors.map((a) => `${a.given ?? ""} ${a.family}`).join(" ")} ${i.year ?? ""} ${i.source ?? ""}`))
      .sort((a, b) => b.dateAdded - a.dateAdded);
  }, [items, itemId, kind, query]);
  const choose = (next: LinkKind) => {
    const linked = new Set(linkedPapers(getState(), itemId, next));
    setKind(next);
    setPicked(new Set([...picked].filter((id) => !linked.has(id))));
  };
  return (
    <Sheet title={t("从文献库选择")} width={600} onEscape={close} actions={
      <>
        {picked.size > 0 && <span className="left secondary" style={{ alignSelf: "center" }}>{t("已选 %lld 篇", picked.size)}</span>}
        <button className="btn" onClick={close}>{t("取消")}</button>
        <button className="btn primary" disabled={picked.size === 0} onClick={() => { close(); call("links.add", { item: itemId, kind, ids: [...picked] }); }}>{t("关联")}</button>
      </>}>
      <div className="secondary ellipsis">{paper?.title}</div>
      <div className="link-bar">
        <Segmented value={kind} onChange={choose} options={[{ value: "reference", label: t("参考文献") }, { value: "related", label: t("相关论文") }]} />
        <SearchBox inputRef={field} value={query} onChange={setQuery} placeholder={t("搜索标题、作者或年份")} />
      </div>
      <div className="link-find existing">
        <CheckList key={kind + query} rows={candidates} empty={query.trim() ? t("没有找到结果") : t("没有可关联的论文")} render={(i) => <CheckRow key={i.id} on={picked.has(i.id)} title={i.title} detail={paperDetail(i)} onToggle={() => setPicked((now) => toggled(now, i.id))} />} />
      </div>
    </Sheet>
  );
}

/** "查找参考文献与相关论文…": what a paper cites and what is related to it, from OpenAlex, to be saved with their free PDFs
 *  (REF-06/07). Nothing is ticked at first, as in the browser extension. */
export function FindLinkedSheet({ itemId, close }: { itemId: string; close: () => void }) {
  const paper = useStore((s) => s.items.get(itemId));
  const references = useStore((s) => s.references[itemId]);
  const related = useStore((s) => s.related[itemId]);
  const [found, setFound] = useState<Found>({ state: "loading" });
  const [kind, setKind] = useState<LinkKind>("reference");
  const [query, setQuery] = useState("");
  const [picked, setPicked] = useState<Record<LinkKind, ReadonlySet<string>>>({ reference: new Set(), related: new Set() });
  // The group shown, else where the paper is filed.
  const [group, setGroup] = useState(() => {
    const s = getState(), own = s.itemGroups[itemId] ?? [];
    return scopeGroupId(s.scope) ?? groupsForMenus(s).find((g) => own.includes(g.group.id))?.group.id ?? "";
  });
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState("");

  const load = async () => {
    setFound({ state: "loading" });
    try {
      const result = await call<Found>("links.find", { item: itemId });
      setFound(result);
      if (result.state === "found" && result.references.length === 0 && result.related.length > 0) setKind("related");
    } catch { setFound({ state: "offline" }); }
  };
  useEffect(() => { load(); }, []);

  const isLinked = (work: Work) => !!work.known && (work.known === itemId || !!(kind === "reference" ? references : related)?.includes(work.known));
  const list = found.state === "found" ? (kind === "reference" ? found.references : found.related) : [];
  const detail = (w: Work) => [w.authors, w.year, w.source].filter(Boolean).join(" · ");
  // What is linked already comes last.
  const shown = [...list.filter((w) => !isLinked(w)), ...list.filter(isLinked)].filter((w) => matches(query, `${w.title} ${detail(w)}`));
  const free = shown.filter((w) => !isLinked(w)), withPdf = free.filter((w) => w.pdf), all = free.length > 0 && free.every((w) => picked[kind].has(w.id));
  const count = picked.reference.size + picked.related.size;
  const pick = (change: (set: Set<string>) => void) => setPicked((now) => { const next = new Set(now[kind]); change(next); return { ...now, [kind]: next }; });
  const mark = (w: Work) => isLinked(w) ? { text: t("已关联"), tone: "" } : w.known ? { text: t("已在文献库"), tone: "blue" } : w.pdf ? { text: t("免费 PDF"), tone: "green" } : undefined;

  const save = async () => {
    if (found.state !== "found") return;
    setSaving(true);
    setError("");
    const ids = (works: Work[], set: ReadonlySet<string>) => works.filter((w) => set.has(w.id)).map((w) => w.id);
    try {
      await call("links.save", { item: itemId, group: group || null, references: ids(found.references, picked.reference), related: ids(found.related, picked.related) });
      close();
    } catch (e) { setError(e instanceof Error ? e.message : String(e)); }
    setSaving(false);
  };

  return (
    <Sheet title={t("查找参考文献与相关论文")} width={680} onEscape={close} actions={
      <>
        {found.state === "found" && (
          <label className="left link-group" title={t("放进所选分组下的「参考文献」子分组")}>
            <span className="secondary">{t("添加到")}</span>
            <Select value={group} onChange={setGroup} options={[{ value: "", label: t("未分组") }, ...groupsForMenus(getState()).map(({ group: g, depth }) => ({ value: g.id, label: "\u00a0\u00a0\u00a0".repeat(depth) + g.name }))]} />
          </label>
        )}
        {error && <span className="link-error" role="alert">{error}</span>}
        {saving && <span className="spinner" style={{ alignSelf: "center" }} />}
        <button className="btn" onClick={close}>{t("取消")}</button>
        <button className="btn primary" disabled={count === 0 || saving} onClick={save}>{count === 0 ? t("添加") : t("添加 %lld 篇", count)}</button>
      </>}>
      <div className="secondary ellipsis">{paper?.title}</div>
      <div className="link-find">
        {found.state === "loading" && <div className="check-empty"><span className="spinner" /><div>{t("正在查找…")}</div></div>}
        {found.state === "notFound" && <Empty icon={<CircleHelp size={30} strokeWidth={1.4} />} text={t("没有找到这篇论文的引用信息")} detail={t("OpenAlex 中没有收录它，可以改为手动添加参考文献 PDF。")} />}
        {found.state === "offline" && <Empty icon={<WifiOff size={30} strokeWidth={1.4} />} text={t("网络不可用")}><button className="btn" style={{ marginTop: 6 }} onClick={load}>{t("重试")}</button></Empty>}
        {found.state === "found" && <>
          <div className="link-bar">
            <Segmented value={kind} onChange={setKind} options={[{ value: "reference", label: t("参考文献（%lld）", found.references.length) }, { value: "related", label: t("相关论文（%lld）", found.related.length) }]} />
            <SearchBox value={query} onChange={setQuery} placeholder={t("筛选")} />
          </div>
          <CheckList key={kind + query} rows={shown} empty={query.trim() ? t("没有找到结果") : t("没有列出论文")} render={(w) => <CheckRow key={w.id} on={picked[kind].has(w.id)} title={w.title} detail={detail(w)} mark={mark(w)} disabled={isLinked(w)} onToggle={() => setPicked((now) => ({ ...now, [kind]: toggled(now[kind], w.id) }))} />} />
          <div className="link-picks">
            <span className="secondary">{t("其中 %lld 篇有免费 PDF", withPdf.length)}</span>
            <button className="link-button" disabled={withPdf.every((w) => picked[kind].has(w.id))} onClick={() => pick((set) => withPdf.forEach((w) => set.add(w.id)))}>{t("选有免费 PDF 的")}</button>
            <button className="link-button" disabled={free.length === 0} onClick={() => pick((set) => free.forEach((w) => (all ? set.delete(w.id) : set.add(w.id))))}>{all ? t("全不选") : t("全选")}</button>
          </div>
        </>}
      </div>
    </Sheet>
  );
}
