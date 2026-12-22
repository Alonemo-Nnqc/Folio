// The menu of a right click where one writes (the browser's own menu is off in the app's windows).
import { EditorView } from "@codemirror/view";
import { call } from "../rpc";
import { t } from "../i18n";
import { openMenu, sep } from "./menu";

const TEXT_INPUTS = new Set(["text", "search", "url", "email", "tel", "password", "number", ""]);

export function installEditMenu() {
  window.addEventListener("contextmenu", (e) => {
    if (e.defaultPrevented) return;
    const field = (e.target as Element).closest?.<HTMLElement>("input, textarea, .cm-content");
    if (!field) return;
    const input = field instanceof HTMLInputElement || field instanceof HTMLTextAreaElement ? field : null;
    if (input && (input.disabled || (input instanceof HTMLInputElement && !TEXT_INPUTS.has(input.type)))) return;
    e.preventDefault();
    const view = input ? null : EditorView.findFromDOM(field);
    const locked = input ? input.readOnly : !!view?.state.readOnly;
    // (An address or a number does not say what is selected in it.)
    const chosen = input ? input.selectionStart === null || input.selectionStart !== input.selectionEnd : !!view && view.state.selection.ranges.some((r) => !r.empty);
    const secret = input?.type === "password";
    // Run by the browser itself (the host asks it to), as the keys do: undo steps, pasted pictures and web pages included.
    const run = (command: string) => () => { if (view) view.focus(); else input!.focus(); call("edit.command", { command }); };
    openMenu([
      { label: t("撤销"), disabled: locked, action: run("undo") },
      sep,
      { label: t("剪切"), disabled: locked || !chosen || secret, action: run("cut") },
      { label: t("拷贝"), disabled: !chosen || secret, action: run("copy") },
      { label: t("粘贴"), disabled: locked, action: run("paste") },
      sep,
      { label: t("全选"), action: run("selectAll") },
    ], e.clientX, e.clientY);
  });
}
