export interface GraphNode {
  id: string;
  title: string;
  authors: string;
  year?: number | null;
  venue: string;
  groups: string[];
  /** 0 unread, 1 reading, 2 read. */
  status: number;
  hasFile: boolean;
}
export interface GraphEdge {
  /** The paper that cites, for a reference. */
  from: string;
  to: string;
  kind: "reference" | "related";
  /** Found online rather than noted by the user. */
  auto: boolean;
}
export interface GraphGroup { id: string; name: string; depth: number; parentId?: string | null; color?: string | null }
export interface GraphData { nodes: GraphNode[]; edges: GraphEdge[]; groups: GraphGroup[] }

export type GraphScope = { kind: "library" } | { kind: "group"; id: string } | { kind: "paper"; id: string };

export interface ViewOptions {
  /** How many links away from the paper in the middle. */
  levels: number;
  auto: boolean;
  related: boolean;
  /** Papers with no link to another, in the library and in a group. */
  unlinked: boolean;
}

/** The papers and links a scope shows. */
export function selectView(data: GraphData, scope: GraphScope, options: ViewOptions): { nodes: GraphNode[]; edges: GraphEdge[] } {
  let edges = data.edges.filter((edge) => (options.auto || !edge.auto) && (options.related || edge.kind !== "related"));
  if (scope.kind === "paper") {
    const near = neighbours(edges);
    const reached = new Set([scope.id]);
    let edge = [scope.id];
    for (let level = 0; level < options.levels && edge.length; level++) {
      const next: string[] = [];
      for (const id of edge) for (const other of near.get(id) ?? []) if (!reached.has(other)) { reached.add(other); next.push(other); }
      edge = next;
    }
    return { nodes: data.nodes.filter((node) => reached.has(node.id)), edges: edges.filter((e) => reached.has(e.from) && reached.has(e.to)) };
  }
  let nodes = data.nodes;
  if (scope.kind === "group") {
    const groups = subgroups(data.groups, scope.id);
    nodes = nodes.filter((node) => node.groups.some((id) => groups.has(id)));
  }
  const shown = new Set(nodes.map((node) => node.id));
  edges = edges.filter((e) => shown.has(e.from) && shown.has(e.to));
  if (!options.unlinked) {
    const linked = new Set(edges.flatMap((e) => [e.from, e.to]));
    nodes = nodes.filter((node) => linked.has(node.id));
  }
  return { nodes, edges };
}

export function neighbours(edges: GraphEdge[]): Map<string, Set<string>> {
  const near = new Map<string, Set<string>>();
  const add = (a: string, b: string) => { const set = near.get(a); if (set) set.add(b); else near.set(a, new Set([b])); };
  for (const edge of edges) { add(edge.from, edge.to); add(edge.to, edge.from); }
  return near;
}

/** A group and all under it. */
export function subgroups(groups: GraphGroup[], id: string): Set<string> {
  const found = new Set([id]);
  // (Parents come before their subgroups.)
  for (const group of groups) if (group.parentId && found.has(group.parentId)) found.add(group.id);
  return found;
}

/** "Vaswani 2017": the first author's family name ("Vaswani, Ashish et al.", "Tan & Xu"), else the title. */
export function shortLabel(node: GraphNode): string {
  const first = node.authors.split(/[,\uff0c\u3001;&]| et al| and |\s*\u7b49$/)[0].trim();
  const lead = (first ? [first, node.year] : []).filter(Boolean).join(" ") || node.title;
  return lead.length > 26 ? lead.slice(0, 25) + "\u2026" : lead;
}

/** The circles the papers stand on around the one in the middle, inmost first; `angles`: where between them to say what each is, the best first. */
export function circles(places: Map<string, { x: number; y: number }>): { radius: number; angles: number[] }[] {
  const full = Math.PI * 2, byRadius = new Map<number, number[]>();
  for (const { x, y } of places.values()) {
    const radius = Math.round(Math.hypot(x, y));
    if (radius) byRadius.set(radius, [...(byRadius.get(radius) ?? []), Math.atan2(y, x)]);
  }
  return [...byRadius].sort((a, b) => a[0] - b[0]).map(([radius, angles]) => {
    angles.sort((a, b) => a - b);
    const gaps = angles.map((from, index) => ({ from, gap: (angles[index + 1] ?? angles[0] + full) - from }));
    // The widest gap first, the higher of two; not far from the paper before it, where it is in sight.
    const spots = gaps.map(({ from, gap }) => ({ gap: Math.round(gap * 50), angle: from + Math.min(gap / 2, 64 / radius) }));
    return { radius, angles: spots.sort((a, b) => b.gap - a.gap || Math.sin(a.angle) - Math.sin(b.angle)).map(({ angle }) => angle) };
  });
}

/** What a link is to the paper looked at: one it cites, one that cites it, or a related one. */
export type LinkSide = "reference" | "cited" | "related";
export function sideOf(edge: GraphEdge, id: string): LinkSide {
  return edge.kind === "related" ? "related" : edge.from === id ? "reference" : "cited";
}

/**
 * Where the papers stand around the one in the middle: on rings, one for each step away. On the first ring what it cites
 * comes first (from the top, clockwise, newest first), then what is related to it, then what cites it; on the rings
 * outside each paper stands near those it is linked to.
 */
export function rings(view: { nodes: GraphNode[]; edges: GraphEdge[] }, middle: string): Map<string, { x: number; y: number }> {
  const near = neighbours(view.edges), nodes = new Map(view.nodes.map((node) => [node.id, node]));
  const angles = new Map<string, number>(), places = new Map([[middle, { x: 0, y: 0 }]]);
  const order: LinkSide[] = ["reference", "related", "cited"], sides = new Map<string, number>();
  for (const edge of view.edges) {
    if (edge.from !== middle && edge.to !== middle) continue;
    const other = edge.from === middle ? edge.to : edge.from, side = order.indexOf(sideOf(edge, middle));
    sides.set(other, Math.min(sides.get(other) ?? 9, side));
  }
  const full = Math.PI * 2;
  let ring = [middle], radius = 0;
  const seen = new Set(ring);
  while (ring.length) {
    const next = [...new Set(ring.flatMap((id) => [...(near.get(id) ?? [])]))].filter((id) => !seen.has(id) && nodes.has(id));
    if (!next.length) break;
    next.forEach((id) => seen.add(id));
    // Room for a name beside each paper.
    radius = Math.max(radius + 135, (next.length * 74) / full, 165);
    if (ring[0] === middle) {
      next.sort((a, b) => sides.get(a)! - sides.get(b)! || (nodes.get(b)!.year ?? 0) - (nodes.get(a)!.year ?? 0) || (a < b ? -1 : 1));
      next.forEach((id, index) => angles.set(id, (index / next.length) * full - Math.PI / 2));
    } else {
      const wish = new Map(next.map((id) => {
        const parents = [...near.get(id)!].filter((other) => angles.has(other)).map((other) => angles.get(other)!);
        const x = parents.reduce((sum, angle) => sum + Math.cos(angle), 0), y = parents.reduce((sum, angle) => sum + Math.sin(angle), 0);
        return [id, Math.atan2(y, x)];
      }));
      next.sort((a, b) => wish.get(a)! - wish.get(b)! || (a < b ? -1 : 1));
      const at = next.map((id) => wish.get(id)!), gap = Math.min(74 / radius, full / next.length);
      for (let pass = 0; pass < 60; pass++) {
        for (let i = 0; i < at.length && at.length > 1; i++) {
          const j = (i + 1) % at.length, apart = at[j] - at[i] + (j === 0 ? full : 0);
          if (apart < gap) { at[i] -= (gap - apart) / 2; at[j] += (gap - apart) / 2; }
        }
      }
      next.forEach((id, index) => angles.set(id, at[index]));
    }
    for (const id of next) places.set(id, { x: Math.cos(angles.get(id)!) * radius, y: Math.sin(angles.get(id)!) * radius });
    ring = next;
  }
  return places;
}
