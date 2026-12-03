// The macOS app's side of the transcript: Swift calls window.folio.*, the transcript posts to webkit.messageHandlers.folio.
(function () {
  const post = (message) => window.webkit.messageHandlers.folio.postMessage(message);
  // Script errors reach the app's log (Console, "FolioChat").
  window.addEventListener("error", (event) => post({ type: "log", message: String(event.message) + " @" + event.lineno }));
  const transcript = FolioChat.mountTranscript(document.getElementById("chat"), post);
  window.folio = {
    setMessages: (messages) => transcript.setMessages(messages),
    update: (message) => transcript.update(message),
    setPapers: (papers) => transcript.setPapers(papers),
    setLabels: (labels) => transcript.setLabels(labels),
    setStatus: (status) => transcript.setStatus(status),
    flash: (id, text) => transcript.flash(id, text),
    setInserted: (id, on) => transcript.setInserted(id, on),
    setFigure: (id, result) => transcript.setFigure(id, result),
    setFontSize: (size) => document.getElementById("chat").style.setProperty("--chat-size", size + "px"),
    scrollToBottom: () => transcript.scrollToBottom(),
  };
})();
