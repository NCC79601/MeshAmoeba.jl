import dagre from "@dagrejs/dagre";
import type { WorkflowEdge, WorkflowNode } from "../api/types";

const DEFAULT_NODE_WIDTH = 228;
const DEFAULT_NODE_HEIGHT = 104;

/**
 * Compute a crisp left-to-right layered DAG layout using Dagre.
 */
export function computeAutoLayout(
  nodes: WorkflowNode[],
  edges: WorkflowEdge[]
): WorkflowNode[] {
  if (nodes.length === 0) return [];

  const g = new dagre.graphlib.Graph();
  g.setDefaultEdgeLabel(() => ({}));
  g.setGraph({
    rankdir: "LR",
    nodesep: 42,
    ranksep: 88,
    marginx: 32,
    marginy: 32
  });

  for (const n of nodes) {
    g.setNode(n.id, { width: DEFAULT_NODE_WIDTH, height: DEFAULT_NODE_HEIGHT });
  }
  for (const e of edges) {
    if (g.hasNode(e.source) && g.hasNode(e.target)) {
      g.setEdge(e.source, e.target);
    }
  }

  dagre.layout(g);

  return nodes.map((n) => {
    const pos = g.node(n.id);
    if (!pos || !Number.isFinite(pos.x) || !Number.isFinite(pos.y)) {
      return n;
    }
    return {
      ...n,
      position: {
        x: Math.round(pos.x - DEFAULT_NODE_WIDTH / 2),
        y: Math.round(pos.y - DEFAULT_NODE_HEIGHT / 2)
      }
    };
  });
}
