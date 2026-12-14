/** A pending PDF can be abandoned without destroying the PDF still on screen. */
export class LatestPdfOpen {
  current = null;
  displayed = null;

  start() {
    if (this.current) {
      this.current.controller.abort();
      this.discard(this.current);
    }
    const controller = new AbortController();
    return this.current = { controller, signal: controller.signal, task: null };
  }

  owns(load) { return this.current === load && !load.signal.aborted; }

  display(load) {
    if (!this.owns(load)) return;
    const old = this.displayed;
    this.displayed = load.task;
    if (old && old !== this.displayed) dispose(old);
  }

  clear(load) {
    if (this.displayed === load.task) this.displayed = null;
    this.discard(load);
  }

  discard(load) {
    if (load.task && load.task !== this.displayed) {
      const task = load.task;
      load.task = null;
      dispose(task);
    }
  }
}

export async function untilAborted(promise, signal) {
  signal.throwIfAborted();
  let abort;
  try {
    return await Promise.race([promise, new Promise((_, reject) => {
      abort = () => reject(signal.reason);
      signal.addEventListener("abort", abort, { once: true });
    })]);
  } finally { signal.removeEventListener("abort", abort); }
}

/** `pagesinit` isn't guaranteed: PDF.js can reject initialization instead. Unsubscribe on every exit. */
export function waitForPages(viewer, bus, doc, signal, mount, timeout = 15000) {
  signal.throwIfAborted();
  return new Promise((resolve, reject) => {
    const clean = () => {
      bus.off("pagesinit", init);
      signal.removeEventListener("abort", abort);
      clearTimeout(timer);
    };
    const fail = (error) => { clean(); reject(error); };
    const init = (event) => {
      if (event.source !== viewer || viewer.pdfDocument !== doc) return;
      clean(); resolve();
    };
    const abort = () => fail(signal.reason);
    const timer = setTimeout(() => fail(new Error("PDF page initialization timed out")), timeout);
    bus.on("pagesinit", init);
    signal.addEventListener("abort", abort, { once: true });
    try {
      mount();
      viewer.pagesPromise?.catch(fail);
    } catch (error) { fail(error); }
  });
}

function dispose(task) {
  // Some PDF.js versions reject destroy() while their worker is still starting up.
  Promise.resolve().then(() => task.destroy()).catch(() => {});
}
