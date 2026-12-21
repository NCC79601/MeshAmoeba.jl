import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import type { MouseEvent as ReactMouseEvent } from "react";
import {
  Background,
  BackgroundVariant,
  Controls,
  MarkerType,
  MiniMap,
  ReactFlow,
  ReactFlowProvider,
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
  Tooltip
} from "@fluentui/react-components";
import {
  Add16Regular,
  BranchFork16Regular,
  CheckmarkCircle16Regular,
  DocumentAdd16Regular,
  FolderOpen16Regular,
  FullScreenMaximize16Regular,
  OrganizationHorizontal16Regular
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
import { PORT_KIND_META } from "../theme/cadTheme";
import { computeAutoLayout } from "./autoLayout";
import { ComponentPicker } from "./ComponentPicker";
import { validateConnection } from "./dagValidation";
import { NODE_CATALOG_BY_KIND } from "./nodeCatalog";
import { WorkflowNodeCard } from "./WorkflowNode";

export interface WorkflowCanvasProps {
  graph: WorkflowGraph;
  theme: ThemeMode;
  pickerRequestSeq: number;
  autoLayoutRequestSeq: number;
  onGraphChange: (next: WorkflowGraph) => void;
  onOpenNode: (node: WorkflowNode) => void;
  onQuickImportMesh: () => void;
  onQuickOpenConfig: () => void;
  onValidateGraph: () => void;
  onNotify: (intent: "info" | "success" | "warning" | "error", title: string, body?: string) => void;
}

const NODE_TYPES: NodeTypes = {
  import_mesh: WorkflowNodeCard,
  patch_rename: WorkflowNodeCard,
  mesh_assembly: WorkflowNodeCard,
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

function toRfNodes(nodes: WorkflowNode[]): Node[] {
  return nodes.map((n) => ({
    id: n.id,
    type: n.type,
    position: { x: n.position.x, y: n.position.y },
    data: { ...n.data } as unknown as Record<string, unknown>
  }));
}

function toRfEdges(edges: WorkflowEdge[], edgeStyle: WorkflowEdgeStyle): Edge[] {
  return edges.map((e) => {
    const portKind = e.data?.portKind ?? "mesh";
    const color = PORT_KIND_META[portKind]?.color ?? "#2563eb";
    return {
      id: e.id,
      source: e.source,
      sourceHandle: e.sourceHandle,
      target: e.target,
      targetHandle: e.targetHandle,
      type: edgeStyle === "smoothstep" ? "smoothstep" : "default",
      animated: false,
      style: { stroke: color, strokeWidth: 2 },
      markerEnd: { type: MarkerType.ArrowClosed, color, width: 16, height: 16 },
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

function WorkflowCanvasInner(props: WorkflowCanvasProps) {
  const { graph, theme, onGraphChange, onOpenNode, onNotify } = props;
  const rf = useReactFlow();

  const [rfNodes, setRfNodes] = useState<Node[]>(() => toRfNodes(graph.nodes));
  const [rfEdges, setRfEdges] = useState<Edge[]>(() => toRfEdges(graph.edges, graph.edge_style));
  const [zoomPct, setZoomPct] = useState(100);
  const [pickerOpen, setPickerOpen] = useState(false);
  const [pendingPos, setPendingPos] = useState<{ x: number; y: number } | null>(null);
  const [nodeMenu, setNodeMenu] = useState<NodeMenuState | null>(null);
  const [renameTarget, setRenameTarget] = useState<{ id: string; label: string } | null>(null);
  const internalSyncRef = useRef(false);

  const fitViewPadding = useMemo(
    () => ({ top: "76px" as const, right: "10%" as const, bottom: "10%" as const, left: "10%" as const }),
    []
  );

  // Sync external graph changes (YAML load, compile status, menu auto-layout, edge style)
  useEffect(() => {
    if (internalSyncRef.current) {
      internalSyncRef.current = false;
      return;
    }
    setRfNodes(toRfNodes(graph.nodes));
    setRfEdges(toRfEdges(graph.edges, graph.edge_style));
  }, [graph]);

  useEffect(() => {
    if (props.pickerRequestSeq > 0) {
      setPendingPos(null);
      setPickerOpen(true);
    }
  }, [props.pickerRequestSeq]);

  const commitGraph = useCallback(
    (nextNodes: WorkflowNode[], nextEdges: WorkflowEdge[], nextStyle = graph.edge_style) => {
      internalSyncRef.current = true;
      setRfNodes(toRfNodes(nextNodes));
      setRfEdges(toRfEdges(nextEdges, nextStyle));
      onGraphChange({
        version: graph.version || 1,
        edge_style: nextStyle,
        nodes: nextNodes,
        edges: nextEdges
      });
    },
    [graph.edge_style, graph.version, onGraphChange]
  );

  const handleAutoLayout = useCallback(() => {
    const curNodes = fromRfNodes(rfNodes);
    const curEdges = fromRfEdges(rfEdges);
    const rawLaidOut = computeAutoLayout(curNodes, curEdges);
    const minY = rawLaidOut.reduce((acc, n) => Math.min(acc, n.position.y), Infinity);
    const yShift = Number.isFinite(minY) && minY < 88 ? 88 - minY : 0;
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
        void rf.fitView({ padding: fitViewPadding, duration: 220 });
      });
    });
  }, [rfNodes, rfEdges, commitGraph, graph.edge_style, rf, fitViewPadding]);

  useEffect(() => {
    if (props.autoLayoutRequestSeq > 0) {
      handleAutoLayout();
    }
  }, [props.autoLayoutRequestSeq, handleAutoLayout]);

  const handleNodesChange = useCallback(
    (changes: NodeChangeset<Node>) => {
      setRfNodes((prev) => {
        const updated = changes.applyTo(prev);
        let meaningful = false;
        for (const c of changes) {
          if (c.type === "remove" || (c.type === "position" && c.dragging === false)) {
            meaningful = true;
            break;
          }
        }
        if (meaningful) {
          internalSyncRef.current = true;
          onGraphChange({
            version: graph.version || 1,
            edge_style: graph.edge_style,
            nodes: fromRfNodes(updated),
            edges: fromRfEdges(rfEdges)
          });
        }
        return updated;
      });
    },
    [graph.edge_style, graph.version, onGraphChange, rfEdges]
  );

  const handleEdgesChange = useCallback(
    (changes: EdgeChangeset<Edge>) => {
      setRfEdges((prev) => {
        const updated = changes.applyTo(prev);
        let meaningful = false;
        for (const c of changes) {
          if (c.type === "remove") {
            meaningful = true;
            break;
          }
        }
        if (meaningful) {
          internalSyncRef.current = true;
          onGraphChange({
            version: graph.version || 1,
            edge_style: graph.edge_style,
            nodes: fromRfNodes(rfNodes),
            edges: fromRfEdges(updated)
          });
        }
        return updated;
      });
    },
    [graph.edge_style, graph.version, onGraphChange, rfNodes]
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
      commitGraph(curNodes, [...curEdges, nextEdge]);
    },
    [rfNodes, rfEdges, commitGraph, onNotify]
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
      const pos = pendingPos ?? {
        x: 80 + curNodes.length * 42,
        y: 90 + (curNodes.length % 4) * 48
      };
      const nextNode: WorkflowNode = {
        id,
        type: kind,
        position: { x: Math.round(pos.x), y: Math.round(pos.y) },
        data: {
          label: count === 0 ? spec.title : `${spec.title} ${count + 1}`,
          nodeType: kind,
          phase: spec.phase,
          status: "ready",
          statusMessage: ""
        }
      };
      commitGraph([...curNodes, nextNode], curEdges);
      setPendingPos(null);
    },
    [rfNodes, rfEdges, pendingPos, commitGraph]
  );

  const handlePaneClick = useCallback(() => {
    setNodeMenu(null);
  }, []);

  const handlePaneDoubleClick = useCallback(
    (e: ReactMouseEvent<HTMLDivElement>) => {
      const targetEl = e.target as HTMLElement | null;
      if (!targetEl?.closest(".react-flow__pane")) return;
      const flowPos = rf.screenToFlowPosition({ x: e.clientX, y: e.clientY });
      setPendingPos({ x: flowPos.x - 110, y: flowPos.y - 44 });
      setPickerOpen(true);
    },
    [rf]
  );

  const virtualMenuTarget = useMemo(() => {
    if (!nodeMenu) return undefined;
    const { x, y } = nodeMenu;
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
  }, [nodeMenu]);

  const handleDuplicateNode = (node: WorkflowNode) => {
    const curNodes = fromRfNodes(rfNodes);
    const curEdges = fromRfEdges(rfEdges);
    let idx = curNodes.length + 1;
    let id = `${node.type}_${idx}`;
    while (curNodes.some((n) => n.id === id)) {
      idx += 1;
      id = `${node.type}_${idx}`;
    }
    const copy: WorkflowNode = {
      ...node,
      id,
      position: { x: node.position.x + 36, y: node.position.y + 36 },
      data: { ...node.data, label: `${node.data.label} Copy` }
    };
    commitGraph([...curNodes, copy], curEdges);
  };

  const handleDeleteNode = (nodeId: string) => {
    const curNodes = fromRfNodes(rfNodes).filter((n) => n.id !== nodeId);
    const curEdges = fromRfEdges(rfEdges).filter((e) => e.source !== nodeId && e.target !== nodeId);
    commitGraph(curNodes, curEdges);
  };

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

  const nextEdgeStyle: WorkflowEdgeStyle = graph.edge_style === "bezier" ? "smoothstep" : "bezier";

  return (
    <div className="wf-canvas-shell" onDoubleClick={handlePaneDoubleClick}>
      {/* Floating Mica Workflow Toolbar */}
      <div className="wf-floating-bar mica-surface">
        <Button
          size="small"
          appearance="primary"
          icon={<Add16Regular />}
          onClick={() => {
            setPendingPos(null);
            setPickerOpen(true);
          }}
        >
          Add Component
        </Button>
        <Button
          size="small"
          appearance="subtle"
          icon={<OrganizationHorizontal16Regular />}
          disabled={rfNodes.length === 0}
          onClick={handleAutoLayout}
        >
          Auto-Layout
        </Button>
        <Tooltip
          content={`Switch connectors to ${nextEdgeStyle === "smoothstep" ? "Orthogonal SmoothStep" : "Curved Bezier"}`}
          relationship="label"
        >
          <Button
            size="small"
            appearance="subtle"
            icon={<BranchFork16Regular />}
            onClick={() => commitGraph(fromRfNodes(rfNodes), fromRfEdges(rfEdges), nextEdgeStyle)}
          >
            {graph.edge_style === "bezier" ? "Bezier" : "SmoothStep"}
          </Button>
        </Tooltip>
        <Button
          size="small"
          appearance="subtle"
          icon={<CheckmarkCircle16Regular />}
          onClick={props.onValidateGraph}
        >
          Validate
        </Button>
        <Button
          size="small"
          appearance="subtle"
          icon={<FullScreenMaximize16Regular />}
          disabled={rfNodes.length === 0}
          onClick={() => void rf.fitView({ padding: fitViewPadding, duration: 220 })}
        >
          Fit View
        </Button>
        <span className="wf-zoom-pill mono">{zoomPct}%</span>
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
        isValidConnection={handleIsValidConnection}
        onPaneClick={handlePaneClick}
        zoomOnDoubleClick={false}
        onNodeDoubleClick={(_, node) => {
          const found = fromRfNodes([node])[0];
          if (found) onOpenNode(found);
        }}
        onNodeContextMenu={(e, node) => {
          e.preventDefault();
          const found = fromRfNodes([node])[0];
          if (found) setNodeMenu({ x: e.clientX, y: e.clientY, node: found });
        }}
        onMoveEnd={(_, vp) => setZoomPct(Math.round(vp.zoom * 100))}
        fitView
        fitViewOptions={{ padding: fitViewPadding }}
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
        <Controls showInteractive={false} />
        <MiniMap
          pannable
          zoomable
          nodeColor={(n) => {
            const d = n.data as unknown as WorkflowNodeData | undefined;
            if (d?.status === "error") return "#c50f1f";
            if (d?.status === "warning") return "#b86b00";
            return theme === "dark" ? "#4f8df0" : "#1a5fb4";
          }}
        />
      </ReactFlow>

      {/* Empty Canvas Prompt */}
      {rfNodes.length === 0 && (
        <div className="wf-empty-overlay">
          <div className="wf-empty-card">
            <div className="wf-empty-title">Double-click anywhere to add a component</div>
            <div className="wf-empty-sub">
              Build a mesh deformation pipeline visually, or open an existing YAML configuration.
            </div>
            <div className="wf-empty-actions">
              <Button
                size="medium"
                appearance="primary"
                icon={<DocumentAdd16Regular />}
                onClick={props.onQuickImportMesh}
              >
                Import CGNS Mesh
              </Button>
              <Button
                size="medium"
                appearance="secondary"
                icon={<FolderOpen16Regular />}
                onClick={props.onQuickOpenConfig}
              >
                Open YAML Configuration
              </Button>
            </div>
          </div>
        </div>
      )}

      {/* Searchable Component Picker */}
      <ComponentPicker
        open={pickerOpen}
        onClose={() => setPickerOpen(false)}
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
            target: virtualMenuTarget,
            position: "below",
            align: "start",
            fallbackPositions: ["above-start", "below-end", "above-end"]
          }}
        >
          <MenuPopover>
            <MenuList>
              <MenuItem
                onClick={() => {
                  const target = nodeMenu.node;
                  setNodeMenu(null);
                  onOpenNode(target);
                }}
              >
                Open Editor
              </MenuItem>
              <MenuItem
                onClick={() => {
                  const target = nodeMenu.node;
                  setNodeMenu(null);
                  setRenameTarget({ id: target.id, label: target.data.label });
                }}
              >
                Rename
              </MenuItem>
              <MenuItem
                onClick={() => {
                  const target = nodeMenu.node;
                  setNodeMenu(null);
                  handleDuplicateNode(target);
                }}
              >
                Duplicate
              </MenuItem>
              <MenuDivider />
              <MenuItem
                onClick={() => {
                  const id = nodeMenu.node.id;
                  setNodeMenu(null);
                  handleDeleteNode(id);
                }}
              >
                Delete
              </MenuItem>
            </MenuList>
          </MenuPopover>
        </Menu>
      )}

      {/* Rename Node Dialog */}
      <Dialog
        open={renameTarget !== null}
        onOpenChange={(_, data) => {
          if (!data.open) setRenameTarget(null);
        }}
      >
        <DialogSurface style={{ maxWidth: 380, width: "90vw" }}>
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
