import type { WorkflowEdge, WorkflowNode, WorkflowNodeKind, WorkflowPortKind } from "../api/types";
import { getPortSpec } from "./nodeCatalog";

export interface ConnectionValidationResult {
  valid: boolean;
  reason?: string;
  portKind?: WorkflowPortKind;
}

const FFD_KINDS = new Set<WorkflowNodeKind>(["define_2d_ffd", "define_3d_ffd"]);

function hasPath(
  edges: WorkflowEdge[],
  startId: string,
  goalId: string
): boolean {
  const adj = new Map<string, string[]>();
  for (const e of edges) {
    const list = adj.get(e.source) ?? [];
    list.push(e.target);
    adj.set(e.source, list);
  }
  const visited = new Set<string>();
  const stack = [startId];
  while (stack.length > 0) {
    const cur = stack.pop()!;
    if (cur === goalId) return true;
    if (visited.has(cur)) continue;
    visited.add(cur);
    for (const next of adj.get(cur) ?? []) {
      if (!visited.has(next)) stack.push(next);
    }
  }
  return false;
}

function hasUpstreamKind(
  nodesById: Map<string, WorkflowNode>,
  edges: WorkflowEdge[],
  nodeId: string,
  targetKinds: Set<WorkflowNodeKind>
): boolean {
  const rev = new Map<string, string[]>();
  for (const e of edges) {
    const list = rev.get(e.target) ?? [];
    list.push(e.source);
    rev.set(e.target, list);
  }
  const visited = new Set<string>();
  const stack = [nodeId];
  while (stack.length > 0) {
    const cur = stack.pop()!;
    if (visited.has(cur)) continue;
    visited.add(cur);
    const n = nodesById.get(cur);
    if (n && targetKinds.has(n.type)) return true;
    for (const prev of rev.get(cur) ?? []) {
      if (!visited.has(prev)) stack.push(prev);
    }
  }
  return false;
}

/**
 * Pure DAG connection validator enforcing:
 * 1. No self-loops or duplicate edges
 * 2. Exact typed port compatibility (mesh, ffd, ref_geom, design_vars, constraints)
 * 3. Acyclicity (DAG invariant)
 * 4. Coordinate Transform must stay strictly upstream of all FFD nodes
 */
export function validateConnection(
  nodes: WorkflowNode[],
  edges: WorkflowEdge[],
  candidate: {
    source: string;
    sourceHandle?: string | null;
    target: string;
    targetHandle?: string | null;
  }
): ConnectionValidationResult {
  if (!candidate.source || !candidate.target) {
    return { valid: false, reason: "Connection requires both source and target nodes." };
  }
  if (candidate.source === candidate.target) {
    return { valid: false, reason: "Cannot connect a component to itself." };
  }

  const byId = new Map(nodes.map((n) => [n.id, n]));
  const srcNode = byId.get(candidate.source);
  const dstNode = byId.get(candidate.target);
  if (!srcNode || !dstNode) {
    return { valid: false, reason: "Source or target component no longer exists." };
  }

  const srcPort = getPortSpec(srcNode.type, candidate.sourceHandle, "output");
  const dstPort = getPortSpec(dstNode.type, candidate.targetHandle, "input");
  if (!srcPort || !dstPort) {
    return { valid: false, reason: "Selected port handle is not valid for this component." };
  }

  if (srcPort.kind !== dstPort.kind) {
    return {
      valid: false,
      reason: `Port type mismatch: cannot connect ${srcPort.label} (${srcPort.kind}) to ${dstPort.label} (${dstPort.kind}).`
    };
  }

  if (dstNode.type === "define_2d_ffd" && dstPort.kind === "ffd") {
    return {
      valid: false,
      reason: "2D meridional FFD blocks must be root nodes and cannot accept a parent FFD input."
    };
  }

  const duplicate = edges.some(
    (e) =>
      e.source === candidate.source &&
      e.target === candidate.target &&
      e.sourceHandle === srcPort.id &&
      e.targetHandle === dstPort.id
  );
  if (duplicate) {
    return { valid: false, reason: "This connection already exists." };
  }

  // Check DAG acyclicity: adding source -> target creates a cycle iff target reaches source.
  if (hasPath(edges, candidate.target, candidate.source)) {
    return {
      valid: false,
      reason: "Connection would create a cycle. Workflows must remain acyclic (DAG)."
    };
  }

  // Check coordinate_transform strictly upstream of FFD rule on the augmented graph.
  const augmented: WorkflowEdge[] = [
    ...edges,
    {
      id: "__candidate__",
      source: candidate.source,
      sourceHandle: srcPort.id,
      target: candidate.target,
      targetHandle: dstPort.id,
      data: { portKind: srcPort.kind }
    }
  ];
  for (const n of nodes) {
    if (
      n.type === "coordinate_transform" ||
      n.type === "mesh_transform" ||
      n.type === "coordinate_system"
    ) {
      if (hasUpstreamKind(byId, augmented, n.id, FFD_KINDS)) {
        return {
          valid: false,
          reason:
            "Mesh Transform and Coordinate System must be placed strictly upstream of FFD nodes."
        };
      }
    }
  }
  return { valid: true, portKind: srcPort.kind };
}
