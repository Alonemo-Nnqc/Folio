import assert from "node:assert/strict";
import { test } from "node:test";
import { circles, rings, selectView, shortLabel, sideOf, type GraphData, type GraphNode } from "./view.ts";

const node = (id: string, groups: string[] = []): GraphNode => ({ id, title: id, authors: "", venue: "", groups, status: 0, hasFile: true });
const data: GraphData = {
  nodes: [node("a", ["g"]), node("b", ["h"]), node("c"), node("d"), node("e", ["g"])],
  edges: [
    { from: "a", to: "b", kind: "reference", auto: false },
    { from: "b", to: "c", kind: "reference", auto: true },
    { from: "c", to: "d", kind: "related", auto: false },
  ],
  groups: [{ id: "g", name: "G", depth: 0 }, { id: "h", name: "H", depth: 1, parentId: "g" }],
};
const all = { levels: 1, auto: true, related: true, unlinked: false };
const ids = (view: { nodes: GraphNode[] }) => view.nodes.map((n) => n.id).join("");

test("a paper's surroundings, level by level", () => {
  assert.equal(ids(selectView(data, { kind: "paper", id: "a" }, all)), "ab");
  assert.equal(ids(selectView(data, { kind: "paper", id: "a" }, { ...all, levels: 2 })), "abc");
  assert.equal(ids(selectView(data, { kind: "paper", id: "a" }, { ...all, levels: 9 })), "abcd");
  assert.equal(ids(selectView(data, { kind: "paper", id: "a" }, { ...all, levels: 9, auto: false })), "ab");
  assert.equal(ids(selectView(data, { kind: "paper", id: "e" }, all)), "e");
});

test("the library and a group with its subgroups", () => {
  assert.equal(ids(selectView(data, { kind: "library" }, all)), "abcd");
  assert.equal(ids(selectView(data, { kind: "library" }, { ...all, related: false })), "abc");
  assert.equal(ids(selectView(data, { kind: "library" }, { ...all, unlinked: true })), "abcde");
  const group = selectView(data, { kind: "group", id: "g" }, all);
  assert.equal(ids(group), "ab");
  assert.equal(group.edges.length, 1);
});

test("a short name for a paper", () => {
  assert.equal(shortLabel({ ...node("x"), authors: "Vaswani", year: 2017 }), "Vaswani 2017");
  assert.equal(shortLabel({ ...node("x"), authors: "He, Kaiming et al.", year: 2016 }), "He 2016");
  assert.equal(shortLabel({ ...node("x"), authors: "\u5f20\u4e09 \u7b49", year: 2020 }), "\u5f20\u4e09 2020");
  assert.equal(shortLabel({ ...node("x"), title: "Untitled", year: 2020 }), "Untitled");
  assert.equal(shortLabel({ ...node("x"), title: "A title without any author at all" }).length, 26);
});

test("around a paper the others stand on rings by their distance, what it cites first", () => {
  const near = selectView(data, { kind: "paper", id: "b" }, { levels: 3, auto: true, related: true, unlinked: false });
  const places = rings(near, "b"), far = (id: string) => Math.round(Math.hypot(places.get(id)!.x, places.get(id)!.y));
  assert.equal(places.size, 4);
  assert.equal(far("b"), 0);
  assert.equal(far("a"), far("c"));
  assert.ok(far("d") > far("c"));
  const around = circles(places);
  assert.deepEqual(around.map(({ radius }) => radius), [far("c"), far("d")]);
  // b cites c: at the top; a cites b: opposite.
  assert.ok(places.get("c")!.y < 0 && places.get("a")!.y > 0);
  assert.equal(sideOf(near.edges[0], "b"), "cited");
});
