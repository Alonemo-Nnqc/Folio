import { openPackage } from "./settings/PackageSheets";
import { UpdateCorner } from "./ui/update";
import { useEffect, useRef } from "react";
import { call, emitLocal, on } from "./rpc";
import { addByIdentifier, addFiles, closeTab, importReferences, newGroup, newMarkdownDocument, openNote, openReader, revealFirstFile, selectNextTab, showNotes, translate } from "./commands";
import { getState, setSetting, setState, useStore } from "./store";
import { LibraryPage } from "./library/LibraryPage";
import { ReaderTab, readers } from "./reader/ReaderTab";
import { MarkdownTab } from "./notes/MarkdownTab";
import { useEvent } from "./ui/util";
import { setCaption, ground } from "./ui/caption";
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
  if (!ctrl) return false;
  if (!alt && !shift) {
    switch (code) {
      case "KeyO": addFiles(); return true;
      case "KeyW": if (!library) closeTab(s.activeTab); return true;
      case "Digit1": if (!detached) setState({ activeTab: "library" }); return true;
      case "Tab": selectNextTab(false); return true;
      case "Comma": call("window.settings"); return true;
      case "KeyF": if (library) { emitLocal("focusSearch", null); return true; } return false;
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
    if (e.altKey && !e.ctrlKey && (e.key === "F4" || e.key === " ")) return;
    if (["Control", "Alt", "Shift", "Meta"].includes(e.key)) return;
    dispatch({ key: e.key, code: e.code, ctrl: e.ctrlKey, alt: e.altKey, shift: e.shiftKey }, e);
  });
  useEvent(window, "contextmenu", (e: Event) => { if (!(e.target as Element).closest?.("input, textarea, .selectable, .cm-editor")) e.preventDefault(); });
  useEvent(window, "wheel", (e: WheelEvent) => { if (e.ctrlKey) e.preventDefault(); }, { passive: false });
  useEvent(window, "dragover", (e: DragEvent) => e.preventDefault());
  useEvent(window, "drop", (e: DragEvent) => e.preventDefault());
}

/** A tab dragged out of the main window: its paper or document, and the tabs opened from it (a note enlarged there), each
 *  with 放回主窗口 at the start of its toolbar; the tab bar shows once there are two. */
export function DetachedApp() {
  const tabs = useStore((s) => s.tabs);
  const files = useStore((s) => s.files);
  const activeTab = useStore((s) => s.activeTab);
  useEffect(() => {
    const first = detached!;
    const key = first.note ? `note:${first.note}` : first.fileId ?? "";
    setState({ tabs: [{ key, fileId: first.note ? "" : first.fileId ?? "", note: first.note, page: first.page }], activeTab: key });
  }, []);
  useWindowKeys();
  useEffect(() => on("app.willClose", () => {
    (document.activeElement as HTMLElement | null)?.blur?.();
    readers.forEach((r) => r.flush());
  }), []);
  const dark = useStore((s) => s.dark);
  const skin = useStore((s) => s.skin);
  const panelOpen = useStore((s) => s.readerNotes[s.activeTab] ?? false);
  const panelFloats = useStore((s) => !!s.settings.inspectorFloating) && panelOpen;
  // The colours are the theme's where it has its own (themes/), else the Default look's.
  useEffect(() => {
    setCaption(panelFloats ? ground("--cap-panel-reader", "#f1f1f4", "#19191b") : panelOpen ? ground("--cap-inspector", "#f7f7f9", "#212123") : ground("--cap-window", "#fcfcfd", "#1d1d1f"),
      ground("--cap-fg", "#000000", "#ffffff"), false, panelFloats);
  }, [dark, skin, panelOpen, panelFloats]);
  return (
    <>
      {tabs.map((tab) => tab.note
        ? <MarkdownTab key={tab.key} noteItemId={tab.note} visible={activeTab === tab.key} />
        : files.get(tab.fileId)?.isMarkdown
        ? <MarkdownTab key={tab.key} fileId={tab.fileId} visible={activeTab === tab.key} />
        : files.has(tab.fileId) ? <ReaderTab key={tab.key} tabKey={tab.key} fileId={tab.fileId} page={tab.page} quote={tab.quote} cite={tab.cite} visible={activeTab === tab.key} /> : null)}
      <UpdateCorner />
    </>
  );
}

export function MainApp() {
  const tabs = useStore((s) => s.tabs);
  const files = useStore((s) => s.files);
  const activeTab = useStore((s) => s.activeTab);
  const dark = useStore((s) => s.dark);
  const skin = useStore((s) => s.skin);
  const panelUnderButtons = useStore((s) => (s.activeTab === "library" ? s.settings.inspectorVisible : s.readerNotes[s.activeTab] ?? false));
  const panelFloats = useStore((s) => !!s.settings.inspectorFloating) && panelUnderButtons;
  const captionShown = useRef({ activeTab, dark, skin });

  useWindowKeys();

  useEffect(() => on("reader.open", ({ fileId, page, quote }) => openReader(fileId, page ?? undefined, quote)), []);
  useEffect(() => on("note.open", (itemId: string) => openNote(itemId)), []);
  useEffect(() => on("library.willChange", () => {
    const tabs = getState().tabs;
    tabs.forEach((tab) => closeTab(tab.key));
  }), []);
  useEffect(() => on("package.open", (path: string) => openPackage(path)), []);
  useEffect(() => on("reveal", () => setState({ activeTab: "library" })), []);
  // What is still in flight: a note being typed saves when its box loses focus, the readers save their place.
  useEffect(() => on("app.willClose", () => {
    (document.activeElement as HTMLElement | null)?.blur?.();
    readers.forEach((r) => r.flush());
  }), []);

  // What is under Windows' buttons follows what the page shows there (the theme's colours where it has its own, themes/).
  useEffect(() => {
    // (The floating panel's glass, over a reader's toolbar or over the list.)
    const under = panelFloats
      ? (activeTab === "library" ? ground("--cap-panel-library", "#f9f9fb", "#28282a") : ground("--cap-panel-reader", "#f1f1f4", "#19191b"))
      : panelUnderButtons ? ground("--cap-inspector", "#f7f7f9", "#212123") : ground("--cap-window", "#fcfcfd", "#1d1d1f");
    // A panel sliding in fades the colour with it; a change of tab or theme is immediate.
    const animate = captionShown.current.activeTab === activeTab && captionShown.current.dark === dark && captionShown.current.skin === skin;
    captionShown.current = { activeTab, dark, skin };
    setCaption(under, ground("--cap-fg", "#000000", "#ffffff"), animate, panelFloats);
  }, [activeTab, panelUnderButtons, panelFloats, dark, skin]);

  useEffect(() => { call("window.title", { title: "Folio" }); emitLocal("focusList", null); }, []);
  useEffect(() => { if (activeTab === "library") emitLocal("focusList", null); }, [activeTab]);

  return (
    <>
      <LibraryPage visible={activeTab === "library"} />
      {tabs.map((tab) => tab.note
        ? <MarkdownTab key={tab.key} noteItemId={tab.note} visible={activeTab === tab.key} />
        : files.get(tab.fileId)?.isMarkdown
        ? <MarkdownTab key={tab.key} fileId={tab.fileId} visible={activeTab === tab.key} />
        : <ReaderTab key={tab.key} tabKey={tab.key} fileId={tab.fileId} page={tab.page} quote={tab.quote} cite={tab.cite} visible={activeTab === tab.key} />)}
      <UpdateCorner />
    </>
  );
}
