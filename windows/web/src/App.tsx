import { openPackage } from "./settings/PackageSheets";
import { UpdateCorner } from "./ui/update";
import { useEffect, useRef } from "react";
import { call, emitLocal, on } from "./rpc";
import { addByIdentifier, addFiles, closeTab, importReferences, newGroup, newMarkdownDocument, openGraph, openNote, openReader, revealFirstFile, selectNextTab, showNotes, translate } from "./commands";
import { getState, setSetting, setState, useStore, type ReaderTabState } from "./store";
import { LibraryPage } from "./library/LibraryPage";
import { ReaderTab, readers } from "./reader/ReaderTab";
import { MarkdownTab } from "./notes/MarkdownTab";
import { GraphTab } from "./library/GraphTab";
import { Guard } from "./ui/guard";
import { useEvent } from "./ui/util";
import { setCaption } from "./ui/caption";
import { detached } from "./ui/detach";

interface Key { key: string; code: string; ctrl: boolean; alt: boolean; shift: boolean }

/** The window's keys, the same as the macOS menu bar's where Windows has them free. True when used. */
function globalKey({ code, ctrl, alt, shift }: Key): boolean {
  const s = getState();
  const ids = s.selection;
  const library = s.activeTab === "library";
  const reader = readers.get(s.activeTab);
  if (code === "F11") { call("window.fullScreen"); return true; }
  if (code === "Escape" && !ctrl && !alt && !shift && library && s.multiSelect) { setState({ multiSelect: false }); return true; }
  if (alt && !ctrl && !shift && code === "ArrowLeft" && s.activeTab === "graph") { emitLocal("graph.command", "back"); return true; }
  if (!ctrl) return false;
  if (!alt && !shift) {
    switch (code) {
      case "KeyO": addFiles(); return true;
      case "KeyW": if (!library) closeTab(s.activeTab); return true;
      case "Digit1": if (!detached) setState({ activeTab: "library" }); return true;
      case "Tab": selectNextTab(false); return true;
      case "Comma": call("window.settings"); return true;
      case "KeyF": if (library) { emitLocal("focusSearch", null); return true; } if (s.activeTab === "graph") { emitLocal("graph.command", "find"); return true; } return false;
      case "Equal": case "NumpadAdd": case "Minus": case "NumpadSubtract": case "Digit0": case "Numpad0": case "Digit9":
        if (s.activeTab !== "graph") return false;
        emitLocal("graph.command", code === "Equal" || code === "NumpadAdd" ? "in" : code === "Minus" || code === "NumpadSubtract" ? "out" : "fit");
        return true;
    }
  }
  if (shift && !alt) {
    switch (code) {
      case "KeyO": addByIdentifier(); return true;
      case "KeyN": newGroup(); return true;
      case "KeyI": importReferences(); return true;
      case "KeyE": if (ids.length) { call("references.export", { ids, format: "bibtex" }); return true; } return false;
      case "KeyC": if (ids.length) { call("cite.copy", { ids }); return true; } return false;
      case "KeyR": if (ids.length === 1) { revealFirstFile(ids); return true; } return false;
      case "KeyL": if (!detached) setState({ activeTab: "library" }); return true;
      case "Tab": selectNextTab(true); return true;
    }
  }
  if (alt && !shift) {
    switch (code) {
      case "KeyS": if (reader) reader.toggleSidebar(); else setSetting("sidebarVisible", !s.settings.sidebarVisible); return true;
      case "KeyI": if (reader) reader.toggleNotes(); else setSetting("inspectorVisible", !s.settings.inspectorVisible); return true;
      case "KeyR": if (ids.length) { call("items.retrieve", { ids }); return true; } return false;
      case "KeyN": if (library) { showNotes(); return true; } return false;
      case "KeyM": newMarkdownDocument(); return true;
      // (In a reader it is 前往页面.)
      case "KeyG": if (reader) return false; openGraph("library"); return true;
      case "KeyT": if (library && ids.length) { translate(ids); return true; } return false;
    }
  }
  return false;
}

/** The keys and browser behaviour every window of papers shares. */
function useWindowKeys() {
  const dispatch = (k: Key, e?: Event) => {
    const reader = readers.get(getState().activeTab);
    if (globalKey(k) || reader?.handleKey(k)) e?.preventDefault();
  };
  useEvent(window, "folio-key", (e: CustomEvent) => dispatch(e.detail));
  useEvent(window, "keydown", (e: KeyboardEvent) => {
    if (document.querySelector(".scrim") || document.querySelector(".menu")) return;
    const typing = (e.target as Element)?.closest?.("input, textarea, select, .cm-editor");
    if (typing && !e.ctrlKey && !e.altKey && !e.key.startsWith("F")) return;
    if (typing && e.ctrlKey && !e.altKey && !e.shiftKey && ["KeyA", "KeyC", "KeyV", "KeyX", "KeyZ", "KeyY"].includes(e.code)) return;
    // Ctrl+Shift+Z is the field's redo; and AltGr, which types ("@" on many keyboards), comes as Ctrl+Alt.
    if (typing && ((e.ctrlKey && e.shiftKey && !e.altKey && e.code === "KeyZ") || e.getModifierState("AltGraph"))) return;
    if (e.altKey && !e.ctrlKey && (e.key === "F4" || e.key === " ")) return;
    if (["Control", "Alt", "Shift", "Meta"].includes(e.key)) return;
    dispatch({ key: e.key, code: e.code, ctrl: e.ctrlKey, alt: e.altKey, shift: e.shiftKey }, e);
  });
  useEvent(window, "contextmenu", (e: Event) => { if (!(e.target as Element).closest?.("input, textarea, .selectable, .cm-editor")) e.preventDefault(); });
  useEvent(window, "wheel", (e: WheelEvent) => { if (e.ctrlKey) e.preventDefault(); }, { passive: false });
  useEvent(window, "dragover", (e: DragEvent) => e.preventDefault());
  useEvent(window, "drop", (e: DragEvent) => e.preventDefault());
}

function TabPage({ tab, markdown, visible }: { tab: ReaderTabState; markdown: boolean; visible: boolean }) {
  return (
    <Guard visible={visible}>
      {tab.graph ? <GraphTab scope={tab.graph} visible={visible} />
        : tab.note ? <MarkdownTab noteItemId={tab.note} visible={visible} />
        : markdown ? <MarkdownTab fileId={tab.fileId} visible={visible} />
        : <ReaderTab tabKey={tab.key} fileId={tab.fileId} page={tab.page} quote={tab.quote} cite={tab.cite} visible={visible} />}
    </Guard>
  );
}

/** A tab dragged out of the main window: its paper or document, and the tabs opened from it (a note enlarged there), each
 *  with 放回主窗口 at the start of its toolbar; the tab bar shows once there are two. */
export function DetachedApp() {
  const tabs = useStore((s) => s.tabs);
  const files = useStore((s) => s.files);
  const activeTab = useStore((s) => s.activeTab);
  useEffect(() => {
    const first = detached!;
    const key = first.graph ? "graph" : first.note ? `note:${first.note}` : first.fileId ?? "";
    setState({ tabs: [{ key, fileId: first.fileId ?? "", note: first.note, graph: first.graph, page: first.page }], activeTab: key });
  }, []);
  useWindowKeys();
  useEffect(() => on("app.willClose", () => {
    (document.activeElement as HTMLElement | null)?.blur?.();
    readers.forEach((r) => r.flush());
  }), []);
  const dark = useStore((s) => s.dark);
  const panelOpen = useStore((s) => s.readerNotes[s.activeTab] ?? false);
  const panelFloats = useStore((s) => !!s.settings.inspectorFloating) && panelOpen;
  useEffect(() => {
    setCaption(dark ? (panelFloats ? "#19191b" : panelOpen ? "#212123" : "#1d1d1f") : panelFloats ? "#f1f1f4" : panelOpen ? "#f7f7f9" : "#fcfcfd", dark ? "#ffffff" : "#000000", false, panelFloats);
  }, [dark, panelOpen, panelFloats]);
  return (
    <>
      {tabs.map((tab) => (tab.graph || tab.note || files.has(tab.fileId)) && <TabPage key={tab.key} tab={tab} markdown={!!files.get(tab.fileId)?.isMarkdown} visible={activeTab === tab.key} />)}
      <UpdateCorner />
    </>
  );
}

export function MainApp() {
  const tabs = useStore((s) => s.tabs);
  const files = useStore((s) => s.files);
  const activeTab = useStore((s) => s.activeTab);
  const dark = useStore((s) => s.dark);
  const panelUnderButtons = useStore((s) => (s.activeTab === "library" ? s.settings.inspectorVisible : s.readerNotes[s.activeTab] ?? false));
  const panelFloats = useStore((s) => !!s.settings.inspectorFloating) && panelUnderButtons;
  const captionShown = useRef({ activeTab, dark });

  useWindowKeys();

  useEffect(() => on("reader.open", ({ fileId, page, quote }) => openReader(fileId, page ?? undefined, quote)), []);
  useEffect(() => on("note.open", (itemId: string) => openNote(itemId)), []);
  useEffect(() => on("graph.open", (scope: string) => openGraph(scope)), []);
  useEffect(() => on("library.willChange", () => {
    const tabs = getState().tabs;
    tabs.forEach((tab) => closeTab(tab.key));
  }), []);
  useEffect(() => on("package.open", (path: string) => openPackage(path)), []);
  useEffect(() => on("reveal", () => setState({ activeTab: "library" })), []);
  useEffect(() => on("library.activate", () => setState({ activeTab: "library" })), []);
  // What is still in flight: a note being typed saves when its box loses focus, the readers save their place.
  useEffect(() => on("app.willClose", () => {
    (document.activeElement as HTMLElement | null)?.blur?.();
    readers.forEach((r) => r.flush());
  }), []);

  // What is under Windows' buttons follows what the page shows there.
  useEffect(() => {
    // (The floating panel's glass, over a reader's toolbar or over the list.)
    const light = panelFloats ? (activeTab === "library" ? "#f9f9fb" : "#f1f1f4") : panelUnderButtons ? "#f7f7f9" : "#fcfcfd";
    const night = panelFloats ? (activeTab === "library" ? "#28282a" : "#19191b") : panelUnderButtons ? "#212123" : "#1d1d1f";
    // A panel sliding in fades the colour with it; a change of tab or theme is immediate.
    const animate = captionShown.current.activeTab === activeTab && captionShown.current.dark === dark;
    captionShown.current = { activeTab, dark };
    setCaption(dark ? night : light, dark ? "#ffffff" : "#000000", animate, panelFloats);
  }, [activeTab, panelUnderButtons, panelFloats, dark]);

  useEffect(() => { call("window.title", { title: "Folio" }); emitLocal("focusList", null); }, []);
  useEffect(() => { if (activeTab === "library") emitLocal("focusList", null); }, [activeTab]);

  return (
    <>
      <Guard visible={activeTab === "library"}><LibraryPage visible={activeTab === "library"} /></Guard>
      {tabs.map((tab) => <TabPage key={tab.key} tab={tab} markdown={!!files.get(tab.fileId)?.isMarkdown} visible={activeTab === tab.key} />)}
      <UpdateCorner />
    </>
  );
}
