// The macOS app's side of the graph: Swift calls window.folio.*, the graph posts to webkit.messageHandlers.folio.
(function () {
  const post = (message) => window.webkit.messageHandlers.folio.postMessage(message);
  window.addEventListener("error", (event) => post({ type: "log", message: String(event.message) + " @" + event.lineno }));
  // The app has menus of its own; the web view's (Reload) is none of them.
  document.addEventListener("contextmenu", (event) => event.preventDefault());
  let graph = null;
  window.folio = {
    show: (data, scope, labels) => {
      graph ??= FolioGraph.mountPaperGraph(document.getElementById("graph"), labels, post, { wheel: "pan" });
      if (scope) graph.setScope(scope, data); else graph.setData(data);
    },
    setStatus: (text, busy) => graph?.setStatus(text, busy),
    setOptions: (options) => graph?.setOptions(options),
    search: (text) => graph?.search(text),
    next: () => graph?.next(),
    fit: () => graph?.fit(),
    zoom: (by) => graph?.zoom(by),
  };
  post({ type: "ready" });
})();
