import test from "node:test";
import assert from "node:assert/strict";
import { EventEmitter } from "node:events";
import { LatestPdfOpen, untilAborted, waitForPages } from "../public/reader/pdf-open.mjs";

function task(load) {
  return load.task = { destroyed: 0, async destroy() { this.destroyed++; } };
}

test("overlapping reload cancels the pending task without destroying the visible one", async () => {
  const opens = new LatestPdfOpen();
  const original = opens.start(), shown = task(original);
  opens.display(original);
  const oldReload = opens.start(), oldTask = task(oldReload);
  const notReady = untilAborted(new Promise(() => {}), oldReload.signal);
  const newest = opens.start(), newTask = task(newest);
  await assert.rejects(notReady, { name: "AbortError" });
  opens.discard(oldReload);
  opens.display(oldReload);
  assert.equal(oldTask.destroyed, 1);
  assert.equal(shown.destroyed, 0);
  assert.equal(opens.displayed, shown);
  opens.display(newest);
  await Promise.resolve();
  assert.equal(shown.destroyed, 1);
  assert.equal(newTask.destroyed, 0);
  assert.equal(opens.displayed, newTask);
});

test("page readiness ignores stale events and only completes for the mounted document", async () => {
  const bus = new EventEmitter(), controller = new AbortController();
  const doc = {}, older = {};
  const viewer = { pdfDocument: older };
  let completed = false;
  const ready = waitForPages(viewer, bus, doc, controller.signal, () => {}).then(() => { completed = true; });
  bus.emit("pagesinit", { source: viewer });
  viewer.pdfDocument = doc;
  bus.emit("pagesinit", { source: {} });
  await Promise.resolve();
  assert.equal(completed, false);
  bus.emit("pagesinit", { source: viewer });
  await ready;
  assert.equal(bus.listenerCount("pagesinit"), 0);
});

test("failed, superseded and stalled page initialization all release listeners", async () => {
  const bus = new EventEmitter(), doc = {};
  const viewer = { pdfDocument: doc };
  const failed = waitForPages(viewer, bus, doc, new AbortController().signal, () => {
    viewer.pagesPromise = Promise.reject(new Error("page stream is broken"));
  });
  await assert.rejects(failed, /page stream is broken/);
  assert.equal(bus.listenerCount("pagesinit"), 0);

  viewer.pagesPromise = null;
  const controller = new AbortController();
  const aborted = waitForPages(viewer, bus, doc, controller.signal, () => {});
  controller.abort();
  await assert.rejects(aborted, { name: "AbortError" });
  assert.equal(bus.listenerCount("pagesinit"), 0);

  await assert.rejects(waitForPages(viewer, bus, doc, new AbortController().signal, () => {}, 10), /timed out/);
  assert.equal(bus.listenerCount("pagesinit"), 0);
});
