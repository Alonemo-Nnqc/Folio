// What pdf.js's viewer components (its legacy build) and Folio's reader call that a WebView2 runtime older than the current
// one may lack: Folio supports runtimes from Chromium 112 (HostWindow.MinimumRuntime), where these came later.
// Loaded before pdf.js, in the reader's page only; each is added only where missing.

if (typeof Promise.withResolvers !== "function") {
  // Chromium 119.
  Promise.withResolvers = function () {
    let resolve, reject;
    const promise = new this((yes, no) => { resolve = yes; reject = no; });
    return { promise, resolve, reject };
  };
}

if (typeof AbortSignal.any !== "function") {
  // Chromium 116: a signal that aborts with the first of several.
  AbortSignal.any = function (signals) {
    const controller = new AbortController();
    for (const signal of signals) {
      if (signal.aborted) { controller.abort(signal.reason); break; }
      signal.addEventListener("abort", () => controller.abort(signal.reason), { once: true, signal: controller.signal });
    }
    return controller.signal;
  };
}

if (typeof ArrayBuffer.prototype.transferToFixedLength !== "function") {
  // Chromium 114: the buffer's bytes in a new one of the given length, the old one emptied (pdf.js hands fonts on so).
  const transfer = function (length = this.byteLength) {
    if (length === this.byteLength) return structuredClone(this, { transfer: [this] });
    const copy = new ArrayBuffer(length);
    new Uint8Array(copy).set(new Uint8Array(this, 0, Math.min(length, this.byteLength)));
    structuredClone(this, { transfer: [this] });
    return copy;
  };
  Object.defineProperty(ArrayBuffer.prototype, "transferToFixedLength", { value: transfer, writable: true, configurable: true });
  if (typeof ArrayBuffer.prototype.transfer !== "function")
    Object.defineProperty(ArrayBuffer.prototype, "transfer", { value: transfer, writable: true, configurable: true });
}

if (typeof Math.sumPrecise !== "function") {
  // Chromium 141 (pdf.js's build usually brings its own): a plain sum is precise enough for glyph sizes.
  Math.sumPrecise = function (values) {
    let sum = 0;
    for (const value of values) sum += value;
    return sum;
  };
}
