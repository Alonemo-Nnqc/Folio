import { UpdateButton } from "../ui/update";
import { useEffect, useRef, useState } from "react";
import { Folder, Inbox, PanelLeft, PanelRight, Plus, Settings, Trash2 } from "lucide-react";
import { call, droppedPaths } from "../rpc";
import { t } from "../i18n";
import { closeTab, appMenu, revealInLibrary } from "../commands";
import { docName, getState, setSetting, setState, useStore } from "../store";
import { openMenu, sep } from "../ui/menu";
import { detached, detachTab, returnTab } from "../ui/detach";
import { readers } from "../reader/ReaderTab";
import { dragPointer } from "../ui/util";
import { isShown, SlidePanel, useMoving, usePanelPhase } from "../ui/slide";
import { nativeDrag, Sidebar } from "./Sidebar";
import { ItemList } from "./ItemList";
import { Inspector } from "./Inspector";
import { QuickLook } from "./QuickLook";

/** What a toolbar leaves free for the two buttons at the top left when the sidebar is hidden: 10 of margin, two buttons and the gap between. */
const SIDEBAR_BUTTONS = 84;
export const LEAD_ROOM = SIDEBAR_BUTTONS + 6;
/** What a toolbar leaves free for the panel button beside Windows' buttons, when no panel is open. */
export const TOGGLE_ROOM = 40;

export function TabBar() {
  const tabs = useStore((s) => s.tabs);
  const active = useStore((s) => s.activeTab);
  const files = useStore((s) => s.files);
  const items = useStore((s) => s.items);
  if (tabs.length === 0 || (detached && tabs.length < 2)) return null;
  /** The item a tab shows: the note's item, or the file's. */
  const itemOf = (tab: { fileId: string; note?: string }) => tab.note ?? files.get(tab.fileId)?.itemId ?? null;
  const titleOf = (fileId: string, note?: string) => {
    if (note) return `${t("笔记")} · ${items.get(note)?.title ?? ""}`;
    const file = files.get(fileId);
    return file?.isMarkdown ? docName(file) : file?.tabTitle ?? "";
  };
  return (
    <div className="tabbar">
      {!detached && <div className={`tab${active === "library" ? " active" : ""}`} onClick={() => setState({ activeTab: "library" })}><span className="ellipsis">{t("文献库")}</span></div>}
      {tabs.map((tab) => {
        const file = files.get(tab.fileId);
        return (
          <div key={tab.key} className={`tab${active === tab.key ? " active" : ""}`} title={tab.note ? undefined : file?.tabTip} onClick={() => setState({ activeTab: tab.key })}
            onMouseDown={(e) => { if (e.button === 1) { e.preventDefault(); closeTab(tab.key); } }}
            onPointerDown={(e) => {
              // Dragged out of the window, the tab becomes a window of its own (as browsers' tabs do).
              if (e.button !== 0 || (e.target as Element).closest(".close")) return;
              const el = e.currentTarget;
              const start = { x: e.clientX, y: e.clientY };
              let moved = false;
              el.setPointerCapture(e.pointerId);
              const move = (m: PointerEvent) => {
                if (!moved && Math.hypot(m.clientX - start.x, m.clientY - start.y) > 6) { moved = true; el.classList.add("dragging"); }
                if (moved) el.style.transform = `translate(${m.clientX - start.x}px, ${m.clientY - start.y}px)`;
              };
              const up = (u: PointerEvent) => {
                el.removeEventListener("pointermove", move);
                el.removeEventListener("pointerup", up);
                el.classList.remove("dragging");
                el.style.transform = "";
                const outside = u.clientX < 0 || u.clientY < 0 || u.clientX > window.innerWidth || u.clientY > window.innerHeight
                  || (moved && Math.abs(u.clientY - start.y) > 90);
                if (moved && outside) moveToWindow(tab.key, u.screenX, u.screenY);
              };
              el.addEventListener("pointermove", move);
              el.addEventListener("pointerup", up);
            }}
            onContextMenu={(e) => {
              e.preventDefault();
              openMenu([
                { label: t("关闭标签页"), key: "Ctrl+W", action: () => closeTab(tab.key) },
                { label: t("关闭其他标签页"), action: () => getState().tabs.filter((x) => x.key !== tab.key).forEach((x) => closeTab(x.key)) },
                sep,
                ...(itemOf(tab) ? [{ label: t("在文献库中显示"), action: () => revealInLibrary(itemOf(tab)!) }, sep] : []),
                ...(detached ? [{ label: t("放回主窗口"), action: () => returnTab(tab.key, readers.get(tab.key)?.currentPage?.()) }] : []),
                { label: t("移到新窗口"), action: () => moveToWindow(tab.key) },
              ], e.clientX, e.clientY);
            }}>
            <button className="close" title={t("关闭标签页")} onClick={(e) => { e.stopPropagation(); closeTab(tab.key); }}><XSmall /></button>
            <span className="ellipsis">{titleOf(tab.fileId, tab.note)}</span>
            {/* Where the paper is in the library; a click shows it there. */}
            {(() => {
              const id = itemOf(tab);
              const place = id ? libraryLocation(id) : null;
              if (!place) return null;
              const Icon = place.kind === "trash" ? Trash2 : place.kind === "unfiled" ? Inbox : Folder;
              return (
                <button className="tab-place" title={t("在文献库中显示：%@", place.path)} aria-label={t("在文献库中显示：%@", place.path)}
                  onPointerDown={(e) => e.stopPropagation()} onClick={(e) => { e.stopPropagation(); revealInLibrary(id!); }}>
                  <Icon size={11} /><span className="ellipsis">{place.name}</span>
                </button>
              );
            })()}
          </div>
        );
      })}
    </div>
  );
}

/** Where an item is in the library, as 在文献库中显示 goes there: its first group in the sidebar's order (with the
 *  groups above it), else 未分组, or 回收站. */
function libraryLocation(itemId: string): { name: string; path: string; kind: "group" | "unfiled" | "trash" } | null {
  const s = getState();
  const item = s.items.get(itemId);
  if (!item) return null;
  if (item.trashed) return { name: t("回收站"), path: t("回收站"), kind: "trash" };
  const mine = new Set(s.itemGroups[itemId] ?? []);
  let found: string | undefined;
  const walk = (ids: string[]) => { for (const id of ids) { if (found) return; if (mine.has(id)) { found = id; return; } walk(s.childGroups[id] ?? []); } };
  walk(s.topGroups);
  if (!found) return { name: t("未分组"), path: t("未分组"), kind: "unfiled" };
  const names: string[] = [];
  for (let id: string | undefined = found; id; id = s.groups.get(id)?.parentId) names.unshift(s.groups.get(id)?.name ?? "");
  const extra = mine.size > 1 ? t("（另在 %lld 个分组中）", mine.size - 1) : "";
  return { name: s.groups.get(found)?.name ?? "", path: names.join(" › ") + extra, kind: "group" };
}

/** A tab out of this window into a window of its own (put back with its 放回标签页 button). */
function moveToWindow(key: string, x?: number, y?: number) {
  const tab = getState().tabs.find((t) => t.key === key);
  if (!tab) return;
  // The reader saves where it is first, so the new window opens at the same page.
  readers.get(key)?.flush();
  const page = readers.get(key)?.currentPage?.() ?? tab.page;
  closeTab(key);
  detachTab({ ...tab, page }, x, y);
}

function XSmall() { return <svg width="9" height="9" viewBox="0 0 9 9"><path d="M1 1l7 7M8 1L1 8" stroke="currentColor" strokeWidth="1.4" strokeLinecap="round" /></svg>; }

/** Top left: opens Settings. A right click still offers the app's menu (help, about, quit…). */
export function SettingsButton() {
  return (
    <button className="glass-button" title={t("设置（Ctrl+,）")} onClick={() => call("window.settings")}
      onContextMenu={(e) => { e.preventDefault(); e.stopPropagation(); openMenu(appMenu(), e.clientX, e.clientY); }}>
      <Settings size={17} strokeWidth={1.7} />
    </button>
  );
}

export function SidebarToggle({ onClick }: { onClick: () => void }) {
  return <button className="glass-button" title={t("显示/隐藏边栏")} onClick={onClick}><PanelLeft size={17} strokeWidth={1.7} /></button>;
}

export function InspectorToggle({ onClick }: { onClick: () => void }) {
  return <button className="glass-button" title={t("显示/隐藏检查器")} onClick={onClick}><PanelRight size={17} strokeWidth={1.7} /></button>;
}

/**
 * The settings button, always in the same place, and the sidebar button, which rides along with the sidebar's edge.
 * The sidebar slides under them; a splitter drag moves the sidebar button directly.
 */
export function SidebarButtons({ visible, width, onToggle }: { visible: boolean; width: number; onToggle: () => void }) {
  return (
    <>
      <div className="sidebar-menu"><SettingsButton /></div>
      <div className="sidebar-toggle" style={{ left: visible ? width - 45 : SIDEBAR_BUTTONS - 34 }}><SidebarToggle onClick={onToggle} /></div>
    </>
  );
}

/** One button for the right panel, in the same place whether the panel is open or not: the panel slides under it. */
export function PanelToggle({ onClick }: { onClick: () => void }) {
  const captionWidth = useStore((s) => s.captionWidth);
  return <div className="panel-toggle" style={{ right: captionWidth + 6 }}><InspectorToggle onClick={onClick} /></div>;
}

export function Splitter({ side, width, min, max, onLive, onDone, offset }: { side: "left" | "right"; width: number; min: number; max: number; onLive: (w: number) => void; onDone: (w: number) => void; offset?: number }) {
  return <div className="splitter" style={side === "left" ? { right: offset ?? -5 } : { left: offset ?? -5 }} onPointerDown={(e) => {
    let latest = width;
    dragPointer(e, (dx) => { latest = Math.max(min, Math.min(max, width + (side === "left" ? dx : -dx))); onLive(latest); }, () => onDone(latest));
  }} />;
}

export function LibraryPage({ visible }: { visible: boolean }) {
  const sidebarVisible = useStore((s) => s.settings.sidebarVisible);
  const inspectorVisible = useStore((s) => s.settings.inspectorVisible);
  const storedSidebar = useStore((s) => s.settings.sidebarWidth);
  const storedInspector = useStore((s) => s.settings.inspectorWidth);
  const captionWidth = useStore((s) => s.captionWidth);
  const scope = useStore((s) => s.scope);
  const [sidebarWidth, setSidebarWidth] = useState<number | null>(null);
  const [inspectorWidth, setInspectorWidth] = useState<number | null>(null);
  const [dropping, setDropping] = useState(false);

  const toggleSidebar = () => setSetting("sidebarVisible", !getState().settings.sidebarVisible);
  // 多选 shows the right panel while it lasts: one that was closed closes again afterwards, however 多选 ends.
  const multi = useStore((s) => s.multiSelect);
  const openedForSelecting = useRef(false);
  useEffect(() => {
    if (multi && !getState().settings.inspectorVisible) { openedForSelecting.current = true; setSetting("inspectorVisible", true); }
    if (!multi && openedForSelecting.current) { openedForSelecting.current = false; setSetting("inspectorVisible", false); }
  }, [multi]);
  // 设置 ▸ 通用 ▸ 右侧栏样式: floating over the list, which keeps its width.
  const floating = useStore((s) => !!s.settings.inspectorFloating);
  const floatWidth = useStore((s) => (s.settings.floatingInspectorWidth as number | undefined) ?? 340);
  const floatPhase = usePanelPhase(floating && inspectorVisible);
  const toggleInspector = () => setSetting("inspectorVisible", !getState().settings.inspectorVisible);

  const moving = useMoving([sidebarVisible, inspectorVisible]);

  return (
    <div className={`window${moving ? " moving" : ""}`} style={{ display: visible ? "flex" : "none", position: "relative" }}
      onDragOver={(e) => {
        if (nativeDrag || !e.dataTransfer.types.includes("Files") || scope === "trash") return;
        e.preventDefault();
        e.dataTransfer.dropEffect = "copy";
        setDropping(true);
      }}
      onDragLeave={(e) => { if (!e.currentTarget.contains(e.relatedTarget as Node)) setDropping(false); }}
      onDrop={async (e) => {
        setDropping(false);
        if (nativeDrag) { e.preventDefault(); return; }
        if (!e.dataTransfer.types.includes("Files") || scope === "trash") return;
        e.preventDefault();
        const paths = await droppedPaths(e.dataTransfer.files);
        if (paths.length) { const group = await call<string | null>("files.import", { paths }); if (group) call("library.scope", { scope: `group:${group}` }); }
      }}>
      <SlidePanel open={sidebarVisible} width={sidebarWidth ?? storedSidebar} anchor="right">
        <div className="column column-sidebar" style={{ width: "100%" }}>
          <div className="titlebar-row drag" />
          <Sidebar />
          <UpdateButton />
          <Splitter side="left" width={sidebarWidth ?? storedSidebar} min={210} max={400} onLive={setSidebarWidth} onDone={(w) => { setSetting("sidebarWidth", w); setSidebarWidth(null); }} />
        </div>
      </SlidePanel>
      <div className="column column-center">
        <ItemList leadInset={sidebarVisible ? 0 : LEAD_ROOM} trailingInset={inspectorVisible && !floating ? 0 : captionWidth + TOGGLE_ROOM} tabs={<TabBar />} />
      </div>
      {floating && floatPhase !== "closed" && (
        <div className={`floating-inspector${isShown(floatPhase) ? " on" : ""}`} style={{ width: inspectorWidth ?? floatWidth }}>
          <div className="titlebar-row drag" />
          <Inspector />
          <Splitter side="right" width={inspectorWidth ?? floatWidth} min={270} max={Math.round(window.innerWidth * 0.8)} onLive={setInspectorWidth} onDone={(w) => { setSetting("floatingInspectorWidth", w); setInspectorWidth(null); }} />
        </div>
      )}
      <SlidePanel open={inspectorVisible && !floating} width={inspectorWidth ?? storedInspector} anchor="left">
        <div className="column column-inspector" style={{ width: "100%" }}>
          <div className="titlebar-row drag" />
          <Inspector />
          <Splitter side="right" width={inspectorWidth ?? storedInspector} min={270} max={520} onLive={setInspectorWidth} onDone={(w) => { setSetting("inspectorWidth", w); setInspectorWidth(null); }} />
        </div>
      </SlidePanel>
      <SidebarButtons visible={sidebarVisible} width={sidebarWidth ?? storedSidebar} onToggle={toggleSidebar} />
      <PanelToggle onClick={toggleInspector} />
      <QuickLook />
      {dropping && (
        <div className="drop-overlay">
          <div className="drop-card">
            <Plus size={36} color="var(--accent)" />
            <div className="big">{t("松开以添加文件")}</div>
            <div className="secondary">{t("PDF 会自动检索元数据并创建条目；文件夹成为分组")}</div>
          </div>
        </div>
      )}
    </div>
  );
}
