import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import type { MouseEvent as ReactMouseEvent } from "react";
import {
  Background,
  BackgroundVariant,
  MarkerType,
  MiniMap,
  PanOnScrollMode,
  ReactFlow,
  ReactFlowProvider,
  SelectionMode,
  reconnectEdge,
  useReactFlow,
  type Connection,
  type Edge,
  type EdgeChangeset,
  type Node,
  type NodeChangeset,
  type NodeTypes,
  type OnConnectEnd
} from "@xyflow/react";
import "@xyflow/react/dist/style.css";
import {
  Button,
  Dialog,
  DialogActions,
  DialogBody,
  DialogContent,
  DialogSurface,
  DialogTitle,
  Input,
  Menu,
  MenuDivider,
  MenuItem,
  MenuList,
  MenuPopover,
  Spinner,
  Tooltip
} from "@fluentui/react-components";
import {
  Add16Regular,
  ArrowClockwise16Regular,
  ArrowResetRegular,
  CheckmarkCircle16Regular,
  Delete16Regular,
  Edit16Regular,
  FullScreenMaximize16Regular,
  Open16Regular,
  OrganizationHorizontal16Regular,
  SelectObject16Regular,
  ZoomIn16Regular,
  ZoomOut16Regular
} from "@fluentui/react-icons";
import type {
  ThemeMode,
  WorkflowEdge,
  WorkflowEdgeStyle,
  WorkflowGraph,
  WorkflowNode,
  WorkflowNodeData,
  WorkflowNodeKind
} from "../api/types";
import { FluentDropdown } from "../components/FloatingMicaCard";
import { PORT_KIND_META } from "../theme/cadTheme";
import { computeAutoLayout } from "./autoLayout";
import { validateConnection } from "./dagValidation";
import { NODE_CATALOG_BY_KIND } from "./nodeCatalog";
import { QuickInsertPopover } from "./QuickInsertPopover";
import { WorkflowNodeCard } from "./WorkflowNode";

export interface WorkflowCanvasProps {
  graph: WorkflowGraph;
  theme: ThemeMode;
  openNodeIds: string[];
  updatingAll?: boolean;
  savedViewport?: { x: number; y: number; zoom: number } | null;
  onViewportChange?: (vp: { x: number; y: number; zoom: number }) => void;
  onGraphChange: (next: WorkflowGraph) => void;
  onOpenNode: (node: WorkflowNode) => void;
  onUpdateNode?: (node: WorkflowNode) => void;
  onResetNode?: (node: WorkflowNode) => void;
  onUpdateAll?: () => void;
  onNodeDeleted?: (node: WorkflowNode) => void;
  onValidateGraph: () => void;
  onNotify: (intent: "info" | "success" | "warning" | "error", title: string, body?: string) => void;
}

const NODE_TYPES: NodeTypes = {
  import_mesh: WorkflowNodeCard,
  patch_rename: WorkflowNodeCard,
  mesh_assembly: WorkflowNodeCard,
  coordinate_system: WorkflowNodeCard,
  mesh_transform: WorkflowNodeCard,
  coordinate_transform: WorkflowNodeCard,
  periodic_interfaces: WorkflowNodeCard,
  define_2d_ffd: WorkflowNodeCard,
  define_3d_ffd: WorkflowNodeCard,
  surface_projection: WorkflowNodeCard,
  define_reference: WorkflowNodeCard,
  define_design_variables: WorkflowNodeCard,
  define_constraints: WorkflowNodeCard,
  deform_mesh: WorkflowNodeCard
};

const EDGE_STYLE_OPTIONS = [
  { value: "bezier", label: "Bezier" },
  { value: "smoothstep", label: "SmoothStep" }
];

function toRfNodes(nodes: WorkflowNode[], prevNodes?: Node[]): Node[] {
  const prevById = new Map((prevNodes ?? []).map((p) => [p.id, p]));
  return nodes.map((n) => {
    const prev = prevById.get(n.id);
    return {
      id: n.id,
      type: n.type,
      position: { x: n.position.x, y: n.position.y },
      initialWidth: 228,
      initialHeight: 112,
      ...(prev?.measured ? { measured: prev.measured } : {}),
      data: { ...n.data } as unknown as Record<string, unknown>
    };
  });
}

function toRfEdges(
  edges: WorkflowEdge[],
  edgeStyle: WorkflowEdgeStyle,
  hoveredEdgeId: string | null = null,
  selectedEdgeIds?: Set<string>
): Edge[] {
  return edges.map((e) => {
    const portKind = e.data?.portKind ?? "mesh";
    const color = PORT_KIND_META[portKind]?.color ?? "#2563eb";
    const isSelected = selectedEdgeIds?.has(e.id) ?? false;
    const isHovered = hoveredEdgeId === e.id;
    const strokeWidth = isSelected ? 3.5 : isHovered ? 3.2 : 2;
    return {
      id: e.id,
      source: e.source,
      sourceHandle: e.sourceHandle,
      target: e.target,
      targetHandle: e.targetHandle,
      type: edgeStyle === "smoothstep" ? "smoothstep" : "default",
      animated: false,
      selectable: true,
      reconnectable: "target",
      interactionWidth: 20,
      selected: isSelected,
      className: isSelected ? "wf-edge-selected" : isHovered ? "wf-edge-hovered" : undefined,
      style: { stroke: color, strokeWidth },
      markerEnd: { type: MarkerType.ArrowClosed, color, width: isSelected || isHovered ? 18 : 16, height: isSelected || isHovered ? 18 : 16 },
      data: { portKind }
    };
  });
}

function fromRfNodes(rfNodes: Node[]): WorkflowNode[] {
  return rfNodes.map((n) => {
    const d = n.data as unknown as WorkflowNodeData;
    return {
      id: n.id,
      type: (n.type as WorkflowNodeKind) ?? d.nodeType,
      position: { x: Math.round(n.position.x), y: Math.round(n.position.y) },
      data: {
        label: d.label,
        nodeType: d.nodeType,
        phase: d.phase,
        status: d.status,
        statusMessage: d.statusMessage,
        configRef: d.configRef
      }
    };
  });
}

function fromRfEdges(rfEdges: Edge[]): WorkflowEdge[] {
  return rfEdges.map((e) => ({
    id: e.id,
    source: e.source,
    sourceHandle: e.sourceHandle ?? "",
    target: e.target,
    targetHandle: e.targetHandle ?? "",
    data: {
      portKind:
        ((e.data as { portKind?: WorkflowEdge["data"] extends infer D ? D extends { portKind: infer P } ? P : never : never })
          ?.portKind) ?? "mesh"
    }
  }));
}

interface NodeMenuState {
  x: number;
  y: number;
  node: WorkflowNode;
}

interface EdgeMenuState {
  x: number;
  y: number;
  edgeId: string;
}

interface QuickInsertState {
  screenX: number;
  screenY: number;
  flowPos: { x: number; y: number } | null;
}

function makeVirtualRect(x: number, y: number) {
  return {
    getBoundingClientRect: () => ({
      width: 0,
      height: 0,
      x,
      y,
      top: y,
      left: x,
      right: x,
      bottom: y,
      toJSON: () => ({})
    })
  };
}

function WorkflowCanvasInner(props: WorkflowCanvasProps) {
  const {
    graph,
    theme,
    openNodeIds,
    savedViewport,
    onViewportChange,
    onGraphChange,
    onOpenNode,
    onNodeDeleted,
    onNotify
  } = props;
  const rf = useReactFlow();
  const canvasShellRef = useRef<HTMLDivElement | null>(null);

  const [rfNodes, setRfNodes] = useState<Node[]>(() => toRfNodes(graph.nodes));
  const [rfEdges, setRfEdges] = useState<Edge[]>(() => toRfEdges(graph.edges, graph.edge_style));
  const [zoomPct, setZoomPct] = useState(() =>
    savedViewport ? Math.round(savedViewport.zoom * 100) : 100
  );
  const [boxSelectMode, setBoxSelectMode] = useState(false);
  const [hoveredEdgeId, setHoveredEdgeId] = useState<string | null>(null);
  const [quickInsert, setQuickInsert] = useState<QuickInsertState | null>(null);
  const [nodeMenu, setNodeMenu] = useState<NodeMenuState | null>(null);
  const [edgeMenu, setEdgeMenu] = useState<EdgeMenuState | null>(null);
  const [renameTarget, setRenameTarget] = useState<{ id: string; label: string } | null>(null);
  const [confirmDeleteNodes, setConfirmDeleteNodes] = useState<WorkflowNode[] | null>(null);
  const internalSyncRef = useRef(false);
  const edgeReconnectSuccessfulRef = useRef(true);

  const selectedNodes = useMemo(
    () => fromRfNodes(rfNodes.filter((n) => n.selected)),
    [rfNodes]
  );

  const fitViewPadding = useMemo(
    () => ({ top: "88px" as const, right: "8%" as const, bottom: "16%" as const, left: "8%" as const }),
    []
  );
  const fitViewOptions = useMemo(
    () => ({ padding: fitViewPadding, maxZoom: 1.0 }),
    [fitViewPadding]
  );

  // Sync external graph changes (YAML load, Undo/Redo, compile status)
  useEffect(() => {
    if (internalSyncRef.current) {
      internalSyncRef.current = false;
      return;
    }
    setRfNodes((prev) => toRfNodes(graph.nodes, prev));
    setRfEdges((prev) => {
      const selIds = new Set(prev.filter((e) => e.selected).map((e) => e.id));
      return toRfEdges(graph.edges, graph.edge_style, hoveredEdgeId, selIds);
    });
  }, [graph]);

  // Apply hover/selection emphasis to edges without resetting selection state.
  useEffect(() => {
    setRfEdges((prev) => {
      const selIds = new Set(prev.filter((e) => e.selected).map((e) => e.id));
      return toRfEdges(fromRfEdges(prev), graph.edge_style, hoveredEdgeId, selIds);
    });
  }, [hoveredEdgeId, graph.edge_style]);

  const commitGraph = useCallback(
    (nextNodes: WorkflowNode[], nextEdges: WorkflowEdge[], nextStyle = graph.edge_style) => {
      internalSyncRef.current = true;
      setRfNodes((prev) => toRfNodes(nextNodes, prev));
      setRfEdges(toRfEdges(nextEdges, nextStyle));
      onGraphChange({
        ...graph,
        version: graph.version || 1,
        edge_style: nextStyle,
        nodes: nextNodes,
        edges: nextEdges
      });
    },
    [graph, onGraphChange]
  );

  const executeDeleteNodes = useCallback(
    (targets: WorkflowNode[]) => {
      const idSet = new Set(targets.map((n) => n.id));
      const curNodes = fromRfNodes(rfNodes).filter((n) => !idSet.has(n.id));
      const curEdges = fromRfEdges(rfEdges).filter(
        (e) => !idSet.has(e.source) && !idSet.has(e.target)
      );
      commitGraph(curNodes, curEdges);
      for (const node of targets) {
        onNodeDeleted?.(node);
      }
    },
    [rfNodes, rfEdges, commitGraph, onNodeDeleted]
  );

  const requestDeleteNodes = useCallback(
    (targets: WorkflowNode[]) => {
      if (targets.length === 0) return;
      const openSet = new Set(openNodeIds);
      const affectsOpenTab = targets.some((n) => openSet.has(n.id));
      if (affectsOpenTab) {
        setConfirmDeleteNodes(targets);
      } else {
        executeDeleteNodes(targets);
      }
    },
    [openNodeIds, executeDeleteNodes]
  );

  const handleAutoLayout = useCallback(() => {
    const curNodes = fromRfNodes(rfNodes);
    const curEdges = fromRfEdges(rfEdges);
    const rawLaidOut = computeAutoLayout(curNodes, curEdges);
    const minY = rawLaidOut.reduce((acc, n) => Math.min(acc, n.position.y), Infinity);
    const yShift = Number.isFinite(minY) && minY < 96 ? 96 - minY : 0;
    const laidOut =
      yShift > 0
        ? rawLaidOut.map((n) => ({
            ...n,
            position: { x: n.position.x, y: n.position.y + yShift }
          }))
        : rawLaidOut;
    commitGraph(laidOut, curEdges, graph.edge_style);
    window.requestAnimationFrame(() => {
      window.requestAnimationFrame(() => {
        void rf.fitView({ padding: fitViewPadding, maxZoom: 1.0, duration: 220 });
      });
    });
  }, [rfNodes, rfEdges, commitGraph, graph.edge_style, rf, fitViewPadding]);

  const handleNodesChange = useCallback(
    (changes: NodeChangeset<Node>) => {
      const removedIds: string[] = [];
      for (const c of changes) {
        if (c.type === "remove") removedIds.push(c.id);
      }
      if (removedIds.length > 0) {
        const curNodes = fromRfNodes(rfNodes);
        const targets = curNodes.filter((n) => removedIds.includes(n.id));
        const openSet = new Set(openNodeIds);
        if (targets.some((n) => openSet.has(n.id))) {
          setConfirmDeleteNodes(targets);
          return;
        }
        executeDeleteNodes(targets);
        return;
      }

      const updated = changes.applyTo(rfNodes);
      setRfNodes(updated);
      let meaningful = false;
      for (const c of changes) {
        if (c.type === "position" && c.dragging === false) {
          meaningful = true;
          break;
        }
      }
      if (meaningful) {
        internalSyncRef.current = true;
        onGraphChange({
          ...graph,
          version: graph.version || 1,
          edge_style: graph.edge_style,
          nodes: fromRfNodes(updated),
          edges: fromRfEdges(rfEdges)
        });
      }
    },
    [graph, onGraphChange, rfNodes, rfEdges, openNodeIds, executeDeleteNodes]
  );

  const markAffectedStatuses = useCallback(
    (nodes: WorkflowNode[], edges: WorkflowEdge[], targetId: string): WorkflowNode[] => {
      const hasInputKind = (id: string, kind: string) =>
        edges.some((e) => e.target === id && e.data?.portKind === kind);
      const isConnected = (n: WorkflowNode) => {
        const t = n.data.nodeType;
        if (t === "import_mesh") return true;
        if (t === "define_2d_ffd" || t === "define_3d_ffd" || t === "surface_projection") {
          return hasInputKind(n.id, "mesh") || hasInputKind(n.id, "ffd");
        }
        if (t === "define_design_variables") return hasInputKind(n.id, "ffd");
        return hasInputKind(n.id, "mesh");
      };
      const visited = new Set<string>();
      const queue = [targetId];
      while (queue.length > 0) {
        const cur = queue.shift()!;
        if (visited.has(cur)) continue;
        visited.add(cur);
        for (const e of edges) {
          if (e.source === cur && !visited.has(e.target)) {
            queue.push(e.target);
          }
        }
      }
      return nodes.map((n) => {
        if (!visited.has(n.id)) return n;
        if (!isConnected(n)) {
          return {
            ...n,
            data: {
              ...n.data,
              status: "unconnected",
              statusMessage:
                n.data.nodeType === "define_design_variables"
                  ? "Connect an upstream FFD."
                  : n.data.nodeType === "define_2d_ffd" ||
                      n.data.nodeType === "define_3d_ffd" ||
                      n.data.nodeType === "surface_projection"
                    ? "Connect an upstream Mesh or FFD."
                    : "Connect an upstream Mesh."
            }
          };
        }
        return {
          ...n,
          data: {
            ...n.data,
            status: "outdated",
            statusMessage:
              n.id === targetId
                ? "Input changed — update required."
                : "Upstream changed — update required."
          }
        };
      });
    },
    []
  );

  const handleEdgesChange = useCallback(
    (changes: EdgeChangeset<Edge>) => {
      const removedTargets: string[] = [];
      for (const c of changes) {
        if (c.type === "remove") {
          const hit = rfEdges.find((e) => e.id === c.id);
          if (hit) removedTargets.push(hit.target);
        }
      }
      const updated = changes.applyTo(rfEdges);
      setRfEdges(updated);
      if (removedTargets.length > 0) {
        let nextNodes = fromRfNodes(rfNodes);
        const nextEdges = fromRfEdges(updated);
        for (const tid of removedTargets) {
          nextNodes = markAffectedStatuses(nextNodes, nextEdges, tid);
        }
        commitGraph(nextNodes, nextEdges);
      }
    },
    [rfNodes, rfEdges, markAffectedStatuses, commitGraph]
  );

  const handleDeleteEdge = useCallback(
    (edgeId: string) => {
      const curEdgesAll = fromRfEdges(rfEdges);
      const removed = curEdgesAll.find((e) => e.id === edgeId);
      const curEdges = curEdgesAll.filter((e) => e.id !== edgeId);
      const curNodes = removed
        ? markAffectedStatuses(fromRfNodes(rfNodes), curEdges, removed.target)
        : fromRfNodes(rfNodes);
      commitGraph(curNodes, curEdges);
    },
    [rfNodes, rfEdges, markAffectedStatuses, commitGraph]
  );

  const handleIsValidConnection = useCallback(
    (conn: Edge | Connection) => {
      const res = validateConnection(fromRfNodes(rfNodes), fromRfEdges(rfEdges), {
        source: conn.source ?? "",
        sourceHandle: conn.sourceHandle,
        target: conn.target ?? "",
        targetHandle: conn.targetHandle
      });
      return res.valid;
    },
    [rfNodes, rfEdges]
  );

  const handleConnect = useCallback(
    (conn: Connection) => {
      const curNodes = fromRfNodes(rfNodes);
      const curEdges = fromRfEdges(rfEdges);
      const res = validateConnection(curNodes, curEdges, {
        source: conn.source ?? "",
        sourceHandle: conn.sourceHandle,
        target: conn.target ?? "",
        targetHandle: conn.targetHandle
      });
      if (!res.valid || !res.portKind) {
        onNotify("error", "Invalid Connection", res.reason ?? "Incompatible workflow ports.");
        return;
      }
      const nextEdge: WorkflowEdge = {
        id: `e_${conn.source}_${conn.sourceHandle ?? "out"}_${conn.target}_${conn.targetHandle ?? "in"}_${Date.now()}`,
        source: conn.source!,
        sourceHandle: conn.sourceHandle ?? "",
        target: conn.target!,
        targetHandle: conn.targetHandle ?? "",
        data: { portKind: res.portKind }
      };
      const nextEdges = [...curEdges, nextEdge];
      const nextNodes = markAffectedStatuses(curNodes, nextEdges, conn.target!);
      commitGraph(nextNodes, nextEdges);
    },
    [rfNodes, rfEdges, markAffectedStatuses, commitGraph, onNotify]
  );

  const handleConnectEnd: OnConnectEnd = useCallback(
    (_ev, connState) => {
      if (connState.isValid || !connState.fromNode || !connState.toNode || !connState.toHandle) {
        return;
      }
      const fromType = connState.fromHandle?.type;
      const toType = connState.toHandle.type;
      if (fromType && toType && fromType === toType) {
        onNotify(
          "error",
          "Invalid Connection",
          fromType === "source"
            ? "Cannot connect two output ports together."
            : "Cannot connect two input ports together."
        );
        return;
      }
      const isReverse = fromType === "target";
      const source = isReverse ? connState.toNode.id : connState.fromNode.id;
      const sourceHandle = isReverse ? connState.toHandle.id : connState.fromHandle?.id;
      const target = isReverse ? connState.fromNode.id : connState.toNode.id;
      const targetHandle = isReverse ? connState.fromHandle?.id : connState.toHandle.id;
      const res = validateConnection(fromRfNodes(rfNodes), fromRfEdges(rfEdges), {
        source,
        sourceHandle,
        target,
        targetHandle
      });
      onNotify(
        "error",
        "Invalid Connection",
        res.reason || "Incompatible ports or invalid connection."
      );
    },
    [rfNodes, rfEdges, onNotify]
  );

  const handleReconnectStart = useCallback(() => {
    edgeReconnectSuccessfulRef.current = false;
  }, []);

  const handleReconnect = useCallback(
    (oldEdge: Edge, newConnection: Connection) => {
      const curNodes = fromRfNodes(rfNodes);
      const otherEdges = fromRfEdges(rfEdges).filter((e) => e.id !== oldEdge.id);
      const res = validateConnection(curNodes, otherEdges, {
        source: newConnection.source ?? "",
        sourceHandle: newConnection.sourceHandle,
        target: newConnection.target ?? "",
        targetHandle: newConnection.targetHandle
      });
      if (!res.valid || !res.portKind) {
        onNotify("error", "Invalid Connection", res.reason ?? "Incompatible workflow ports.");
        return;
      }
      edgeReconnectSuccessfulRef.current = true;
      const rewired = reconnectEdge(oldEdge, newConnection, rfEdges).map((e) =>
        e.id === oldEdge.id ? { ...e, data: { portKind: res.portKind! } } : e
      );
      const nextEdges = fromRfEdges(rewired);
      let nextNodes = markAffectedStatuses(curNodes, nextEdges, oldEdge.target);
      if (newConnection.target && newConnection.target !== oldEdge.target) {
        nextNodes = markAffectedStatuses(nextNodes, nextEdges, newConnection.target);
      }
      commitGraph(nextNodes, nextEdges);
    },
    [rfNodes, rfEdges, markAffectedStatuses, commitGraph, onNotify]
  );

  const handleReconnectEnd = useCallback(
    (_ev: MouseEvent | TouchEvent, edge: Edge) => {
      if (!edgeReconnectSuccessfulRef.current) {
        handleDeleteEdge(edge.id);
      }
      edgeReconnectSuccessfulRef.current = true;
    },
    [handleDeleteEdge]
  );

  const handleClearSelection = useCallback(() => {
    setRfNodes((prev) => prev.map((n) => (n.selected ? { ...n, selected: false } : n)));
    setRfEdges((prev) => prev.map((e) => (e.selected ? { ...e, selected: false } : e)));
  }, []);

  const handleUpdateSelected = useCallback(() => {
    if (!props.onUpdateNode || selectedNodes.length === 0) return;
    for (const node of selectedNodes) {
      props.onUpdateNode(node);
    }
  }, [props.onUpdateNode, selectedNodes]);

  const handleAddNode = useCallback(
    (kind: WorkflowNodeKind) => {
      const spec = NODE_CATALOG_BY_KIND[kind];
      const curNodes = fromRfNodes(rfNodes);
      const curEdges = fromRfEdges(rfEdges);
      const count = curNodes.filter((n) => n.type === kind).length;
      const baseId = `${kind}_${count + 1}`;
      let id = baseId;
      let suffix = count + 2;
      while (curNodes.some((n) => n.id === id)) {
        id = `${kind}_${suffix}`;
        suffix += 1;
      }
      const pos = quickInsert?.flowPos ?? {
        x: 88 + curNodes.length * 42,
        y: 96 + (curNodes.length % 4) * 48
      };
      const initialMsg =
        kind === "import_mesh"
          ? "No CGNS file selected."
          : kind === "define_design_variables"
            ? "Connect an upstream FFD."
            : kind === "define_2d_ffd" ||
                kind === "define_3d_ffd" ||
                kind === "surface_projection"
              ? "Connect an upstream Mesh or FFD."
              : "Connect an upstream Mesh.";
      const nextNode: WorkflowNode = {
        id,
        type: kind,
        position: { x: Math.round(pos.x), y: Math.round(pos.y) },
        data: {
          label: count === 0 ? spec.title : `${spec.title} ${count + 1}`,
          nodeType: kind,
          phase: spec.phase,
          status: "unconnected",
          statusMessage: initialMsg
        }
      };
      commitGraph([...curNodes, nextNode], curEdges);
      setQuickInsert(null);
    },
    [rfNodes, rfEdges, quickInsert, commitGraph]
  );

  const handlePaneClick = useCallback(() => {
    setNodeMenu(null);
    setEdgeMenu(null);
    setQuickInsert(null);
  }, []);

  const handlePaneDoubleClick = useCallback(
    (e: ReactMouseEvent<HTMLDivElement>) => {
      const targetEl = e.target as HTMLElement | null;
      if (!targetEl?.closest(".react-flow__pane")) return;
      const flowPos = rf.screenToFlowPosition({ x: e.clientX, y: e.clientY });
      setQuickInsert({
        screenX: e.clientX,
        screenY: e.clientY,
        flowPos: { x: flowPos.x - 110, y: flowPos.y - 36 }
      });
    },
    [rf]
  );

  const virtualNodeTarget = useMemo(
    () => (nodeMenu ? makeVirtualRect(nodeMenu.x, nodeMenu.y) : undefined),
    [nodeMenu]
  );
  const virtualEdgeTarget = useMemo(
    () => (edgeMenu ? makeVirtualRect(edgeMenu.x, edgeMenu.y) : undefined),
    [edgeMenu]
  );

  const handleCommitRename = () => {
    if (!renameTarget || !renameTarget.label.trim()) {
      setRenameTarget(null);
      return;
    }
    const curNodes = fromRfNodes(rfNodes).map((n) =>
      n.id === renameTarget.id ? { ...n, data: { ...n.data, label: renameTarget.label.trim() } } : n
    );
    commitGraph(curNodes, fromRfEdges(rfEdges));
    setRenameTarget(null);
  };

  return (
    <div
      ref={canvasShellRef}
      tabIndex={-1}
      className="wf-canvas-shell"
      onDoubleClick={handlePaneDoubleClick}
    >
      {/* Files-Style Floating Acrylic Workflow Toolbar */}
      <div className="wf-floating-bar mica-surface">
        <Tooltip content="Insert Component" relationship="label" positioning="below">
          <Button
            size="small"
            appearance="primary"
            className="fluent-cta-btn"
            icon={<Add16Regular />}
            onClick={(e) => {
              const rect = e.currentTarget.getBoundingClientRect();
              setQuickInsert({
                screenX: rect.left,
                screenY: rect.bottom + 6,
                flowPos: null
              });
            }}
          >
            Add
          </Button>
        </Tooltip>

        <span className="menubar-divider" />

        <Tooltip content="Auto-Layout" relationship="label" positioning="below">
          <Button
            size="small"
            appearance="subtle"
            aria-label="Auto-Layout"
            icon={<OrganizationHorizontal16Regular />}
            disabled={rfNodes.length === 0}
            onClick={handleAutoLayout}
          />
        </Tooltip>

        <Tooltip content="Validate Graph" relationship="label" positioning="below">
          <Button
            size="small"
            appearance="subtle"
            aria-label="Validate Graph"
            icon={<CheckmarkCircle16Regular />}
            onClick={props.onValidateGraph}
          />
        </Tooltip>

        <Tooltip
          content={boxSelectMode ? "Exit Box Select (Pan Mode)" : "Box Select Multiple Nodes"}
          relationship="label"
          positioning="below"
        >
          <Button
            size="small"
            appearance={boxSelectMode ? "primary" : "subtle"}
            aria-label="Box Select"
            aria-pressed={boxSelectMode}
            icon={<SelectObject16Regular />}
            onClick={() => setBoxSelectMode((v) => !v)}
          >
            Box Select
          </Button>
        </Tooltip>

        {props.onUpdateAll && (
          <Tooltip content="Update Project" relationship="label" positioning="below">
            <Button
              size="small"
              appearance="subtle"
              icon={props.updatingAll ? <Spinner size="tiny" /> : <ArrowClockwise16Regular />}
              disabled={props.updatingAll || rfNodes.length === 0}
              onClick={props.onUpdateAll}
            >
              Update Project
            </Button>
          </Tooltip>
        )}

        <span className="menubar-divider" />

        <div className="wf-style-wrap">
          <FluentDropdown
            ariaLabel="Connector Edge Style"
            className="wf-edge-select"
            value={graph.edge_style}
            options={EDGE_STYLE_OPTIONS}
            onChange={(val) =>
              commitGraph(fromRfNodes(rfNodes), fromRfEdges(rfEdges), val as WorkflowEdgeStyle)
            }
          />
        </div>
      </div>

      {/* Fluent Bottom-Left Custom Zoom Control Bar */}
      <div className="wf-zoom-bar mica-surface" aria-label="Canvas Zoom Controls">
        <Tooltip content="Zoom Out" relationship="label">
          <Button
            size="small"
            appearance="subtle"
            aria-label="Zoom Out"
            icon={<ZoomOut16Regular />}
            onClick={() => void rf.zoomOut({ duration: 160 })}
          />
        </Tooltip>
        <span className="wf-zoom-value">{zoomPct}%</span>
        <Tooltip content="Zoom In" relationship="label">
          <Button
            size="small"
            appearance="subtle"
            aria-label="Zoom In"
            icon={<ZoomIn16Regular />}
            onClick={() => void rf.zoomIn({ duration: 160 })}
          />
        </Tooltip>
        <span className="menubar-divider" />
        <Tooltip content="Fit View" relationship="label">
          <Button
            size="small"
            appearance="subtle"
            aria-label="Fit View"
            icon={<FullScreenMaximize16Regular />}
            disabled={rfNodes.length === 0}
            onClick={() => void rf.fitView({ padding: fitViewPadding, maxZoom: 1.0, duration: 220 })}
          />
        </Tooltip>
      </div>

      <ReactFlow
        nodes={rfNodes}
        edges={rfEdges}
        nodeTypes={NODE_TYPES}
        className={theme === "dark" ? "dark" : "light"}
        onNodesChange={handleNodesChange}
        onEdgesChange={handleEdgesChange}
        onConnect={handleConnect}
        onConnectEnd={handleConnectEnd}
        edgesReconnectable={true}
        reconnectRadius={24}
        onReconnectStart={handleReconnectStart}
        onReconnect={handleReconnect}
        onReconnectEnd={handleReconnectEnd}
        onEdgeMouseEnter={(_, edge) => setHoveredEdgeId(edge.id)}
        onEdgeMouseLeave={() => setHoveredEdgeId(null)}
        panOnDrag={!boxSelectMode}
        selectionOnDrag={boxSelectMode}
        selectionMode={SelectionMode.Partial}
        isValidConnection={handleIsValidConnection}
        onPaneClick={handlePaneClick}
        zoomOnDoubleClick={false}
        panOnScroll={true}
        panOnScrollMode={PanOnScrollMode.Free}
        zoomOnPinch={true}
        zoomOnScroll={false}
        onNodeDoubleClick={(_, node) => {
          const found = fromRfNodes([node])[0];
          if (found) onOpenNode(found);
        }}
        onNodeContextMenu={(e, node) => {
          e.preventDefault();
          setEdgeMenu(null);
          const found = fromRfNodes([node])[0];
          if (found) setNodeMenu({ x: e.clientX, y: e.clientY, node: found });
        }}
        onEdgeContextMenu={(e, edge) => {
          e.preventDefault();
          setNodeMenu(null);
          setEdgeMenu({ x: e.clientX, y: e.clientY, edgeId: edge.id });
        }}
        onMoveEnd={(_, vp) => {
          setZoomPct(Math.round(vp.zoom * 100));
          onViewportChange?.({ x: vp.x, y: vp.y, zoom: vp.zoom });
        }}
        defaultViewport={savedViewport ?? undefined}
        fitView={!savedViewport}
        fitViewOptions={fitViewOptions}
        minZoom={0.25}
        maxZoom={2.0}
        deleteKeyCode={["Backspace", "Delete"]}
        proOptions={{ hideAttribution: true }}
      >
        <Background
          variant={BackgroundVariant.Dots}
          gap={20}
          size={1.2}
          color={theme === "dark" ? "#363c46" : "#c7d0dc"}
        />
        <MiniMap
          pannable
          zoomable
          className="wf-minimap"
          nodeColor={(n) => {
            const d = n.data as unknown as WorkflowNodeData | undefined;
            if (d?.status === "error") return "#c50f1f";
            if (d?.status === "warning") return "#b86b00";
            return theme === "dark" ? "#4f8df0" : "#1a5fb4";
          }}
        />
      </ReactFlow>

      {/* Floating Multi-Node Selection Batch Action Bar */}
      {selectedNodes.length >= 2 && (
        <div className="wf-batch-bar mica-surface" role="toolbar" aria-label="Selected Nodes Actions">
          <span className="wf-batch-count">{selectedNodes.length} selected</span>
          <span className="menubar-divider" />
          {props.onUpdateNode && (
            <Button
              size="small"
              appearance="subtle"
              icon={<ArrowClockwise16Regular />}
              onClick={handleUpdateSelected}
            >
              Update Selected
            </Button>
          )}
          <Button
            size="small"
            appearance="subtle"
            icon={<Delete16Regular />}
            onClick={() => requestDeleteNodes(selectedNodes)}
          >
            Delete Selected
          </Button>
          <Button size="small" appearance="subtle" onClick={handleClearSelection}>
            Clear
          </Button>
        </div>
      )}

      {/* Clean Minimal Empty Canvas Hint (Zero Box Card or Duplicate Buttons) */}
      {rfNodes.length === 0 && (
        <div className="wf-empty-overlay">
          <div className="wf-empty-hint">Double-click anywhere to add a component</div>
        </div>
      )}

      {/* Simulink-Style Inline Quick-Insert Popover */}
      <QuickInsertPopover
        open={quickInsert !== null}
        anchor={quickInsert ? { x: quickInsert.screenX, y: quickInsert.screenY } : null}
        onClose={() => setQuickInsert(null)}
        onReturnFocus={() => canvasShellRef.current?.focus({ preventScroll: true })}
        onPick={handleAddNode}
      />

      {/* Right-Click Node Context Menu */}
      {nodeMenu && (
        <Menu
          open={true}
          onOpenChange={(_, data) => {
            if (!data.open) setNodeMenu(null);
          }}
          positioning={{
            target: virtualNodeTarget,
            position: "below",
            align: "start",
            fallbackPositions: ["above-start", "below-end", "above-end"]
          }}
        >
          <MenuPopover className="acrylic-popover">
            <MenuList>
              <MenuItem
                icon={<Open16Regular />}
                onClick={() => {
                  const target = nodeMenu.node;
                  setNodeMenu(null);
                  onOpenNode(target);
                }}
              >
                Open
              </MenuItem>
              {props.onUpdateNode && (
                <MenuItem
                  icon={<ArrowClockwise16Regular />}
                  onClick={() => {
                    const target = nodeMenu.node;
                    setNodeMenu(null);
                    props.onUpdateNode?.(target);
                  }}
                >
                  Update
                </MenuItem>
              )}
              {props.onResetNode && (
                <MenuItem
                  icon={<ArrowResetRegular fontSize={16} />}
                  onClick={() => {
                    const target = nodeMenu.node;
                    setNodeMenu(null);
                    props.onResetNode?.(target);
                  }}
                >
                  Reset
                </MenuItem>
              )}
              <MenuDivider />
              <MenuItem
                icon={<Edit16Regular />}
                onClick={() => {
                  const target = nodeMenu.node;
                  setNodeMenu(null);
                  setRenameTarget({ id: target.id, label: target.data.label });
                }}
              >
                Rename
              </MenuItem>
              <MenuItem
                icon={<Delete16Regular />}
                onClick={() => {
                  const target = nodeMenu.node;
                  setNodeMenu(null);
                  requestDeleteNodes([target]);
                }}
              >
                Delete
              </MenuItem>
            </MenuList>
          </MenuPopover>
        </Menu>
      )}

      {/* Right-Click Edge Context Menu */}
      {edgeMenu && (
        <Menu
          open={true}
          onOpenChange={(_, data) => {
            if (!data.open) setEdgeMenu(null);
          }}
          positioning={{
            target: virtualEdgeTarget,
            position: "below",
            align: "start",
            fallbackPositions: ["above-start", "below-end", "above-end"]
          }}
        >
          <MenuPopover className="acrylic-popover">
            <MenuList>
              <MenuItem
                icon={<Delete16Regular />}
                onClick={() => {
                  const edgeId = edgeMenu.edgeId;
                  setEdgeMenu(null);
                  handleDeleteEdge(edgeId);
                }}
              >
                Delete Connection
              </MenuItem>
            </MenuList>
          </MenuPopover>
        </Menu>
      )}

      {/* Confirm Delete Node with Open Tab Dialog */}
      <Dialog
        open={confirmDeleteNodes !== null}
        onOpenChange={(_, data) => {
          if (!data.open) setConfirmDeleteNodes(null);
        }}
      >
        <DialogSurface className="mica-dialog-surface" style={{ maxWidth: 400, width: "90vw" }}>
          <DialogBody>
            <DialogTitle>Remove Component</DialogTitle>
            <DialogContent>
              {confirmDeleteNodes && confirmDeleteNodes.length === 1
                ? `Remove "${confirmDeleteNodes[0].data.label}" from the workflow and close its open editor tab?`
                : `Remove ${confirmDeleteNodes?.length ?? 0} selected components and close their open editor tabs?`}
            </DialogContent>
            <DialogActions>
              <Button size="small" appearance="secondary" onClick={() => setConfirmDeleteNodes(null)}>
                Cancel
              </Button>
              <Button
                size="small"
                appearance="primary"
                onClick={() => {
                  if (confirmDeleteNodes) executeDeleteNodes(confirmDeleteNodes);
                  setConfirmDeleteNodes(null);
                }}
              >
                Remove
              </Button>
            </DialogActions>
          </DialogBody>
        </DialogSurface>
      </Dialog>

      {/* Rename Node Dialog */}
      <Dialog
        open={renameTarget !== null}
        onOpenChange={(_, data) => {
          if (!data.open) setRenameTarget(null);
        }}
      >
        <DialogSurface className="mica-dialog-surface" style={{ maxWidth: 380, width: "90vw" }}>
          <DialogBody>
            <DialogTitle>Rename Component</DialogTitle>
            <DialogContent>
              <Input
                autoFocus
                style={{ width: "100%" }}
                value={renameTarget?.label ?? ""}
                onChange={(_, d) =>
                  setRenameTarget((prev) => (prev ? { ...prev, label: d.value } : null))
                }
                onKeyDown={(e) => {
                  if (e.key === "Enter") handleCommitRename();
                }}
              />
            </DialogContent>
            <DialogActions>
              <Button size="small" appearance="secondary" onClick={() => setRenameTarget(null)}>
                Cancel
              </Button>
              <Button size="small" appearance="primary" onClick={handleCommitRename}>
                Save
              </Button>
            </DialogActions>
          </DialogBody>
        </DialogSurface>
      </Dialog>
    </div>
  );
}

export function WorkflowCanvas(props: WorkflowCanvasProps) {
  return (
    <ReactFlowProvider>
      <WorkflowCanvasInner {...props} />
    </ReactFlowProvider>
  );
}
