// A figure tour on a canvas over the whole window (CHAT-20), as macOS opens one in a window of its own: the shared
// canvas (figureCanvas.ts in @folio/agent-chat) on a layer above everything, closed by Esc or its ✕.
import { defaultLabels, mountFigureCanvas, type FigureData, type Outgoing, type Paper } from "@folio/agent-chat";
import { t } from "../i18n";

let open: { close: () => void } | null = null;

export function openFigureCanvas(data: FigureData, index: number, papers: Paper[], post: (message: Outgoing) => void) {
  open?.close();
  const layer = document.createElement("div");
  layer.className = "figure-canvas-layer";
  const host = document.createElement("div");
  host.className = "figure-canvas-host";
  // The canvas takes the app's appearance (the system's may differ from the one chosen in Folio).
  host.setAttribute("data-theme", document.documentElement.dataset.theme === "dark" ? "dark" : "light");
  host.setAttribute("data-skin", document.documentElement.dataset.skin || "default");
  const close = document.createElement("button");
  close.className = "figure-canvas-close";
  close.title = t("关闭");
  close.textContent = "✕";
  layer.append(host, close);
  document.body.appendChild(layer);
  const labels = { ...defaultLabels, page: t("第 %@ 页"), figureExpand: t("在画布中展开"), figureWhole: t("整张图"), figureOpen: t("在阅读器中打开这一页"),
    figureAdjust: t("拖动方框或它的四角可调整范围"), figureReset: t("恢复自动识别的范围") };
  const canvas = mountFigureCanvas(host, data, labels, papers, (message) => {
    if (message.type === "figureClose") { done(); return; }
    // A citation opens the paper behind the canvas, which steps aside.
    if (message.type === "cite") done();
    post(message);
  }, index);
  const done = () => { canvas.destroy(); layer.remove(); open = null; };
  close.onclick = done;
  open = { close: done };
}
