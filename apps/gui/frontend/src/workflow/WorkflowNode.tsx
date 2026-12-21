import { Handle, Position, type NodeProps } from "@xyflow/react";
import { Tooltip } from "@fluentui/react-components";
import {
  ArrowMove20Regular,
  ArrowSync20Regular,
  Box20Regular,
  Cube20Regular,
  DocumentAdd20Regular,
  Grid20Regular,
  Layer20Regular,
  Play20Regular,
  ShieldCheckmark20Regular,
  Options20Regular,
  Tag20Regular,
  Target20Regular
} from "@fluentui/react-icons";
import type { WorkflowNodeData, WorkflowNodeKind } from "../api/types";
import { PORT_KIND_META } from "../theme/cadTheme";
import { NODE_CATALOG_BY_KIND } from "./nodeCatalog";

export function renderNodeIcon(kind: WorkflowNodeKind) {
  switch (kind) {
    case "import_mesh":
      return <DocumentAdd20Regular />;
    case "patch_rename":
      return <Tag20Regular />;
    case "mesh_assembly":
      return <Layer20Regular />;
    case "coordinate_transform":
      return <ArrowMove20Regular />;
    case "periodic_interfaces":
      return <ArrowSync20Regular />;
    case "define_2d_ffd":
      return <Grid20Regular />;
    case "define_3d_ffd":
      return <Cube20Regular />;
    case "surface_projection":
      return <Box20Regular />;
    case "define_reference":
      return <Target20Regular />;
    case "define_design_variables":
      return <Options20Regular />;
    case "define_constraints":
      return <ShieldCheckmark20Regular />;
    case "deform_mesh":
      return <Play20Regular />;
  }
}

export function WorkflowNodeCard(props: NodeProps) {
  const data = props.data as unknown as WorkflowNodeData;
  const spec = NODE_CATALOG_BY_KIND[data.nodeType];
  const status = data.status ?? "ready";
  const statusDotClass =
    status === "error" ? "err" : status === "warning" ? "warn" : "ok";

  const inputs = spec?.inputs ?? [];
  const outputs = spec?.outputs ?? [];
  const maxPorts = Math.max(inputs.length, outputs.length, 1);

  return (
    <div
      className={`wf-node-card ${props.selected ? "selected" : ""} status-${status}`}
      data-node-kind={data.nodeType}
    >
      <div className="wf-node-header">
        <span className="wf-node-icon">{renderNodeIcon(data.nodeType)}</span>
        <span className="wf-node-title" title={data.label}>
          {data.label}
        </span>
        <Tooltip
          content={data.statusMessage || (status === "ready" ? "Ready" : status)}
          relationship="label"
        >
          <span className={`status-dot ${statusDotClass}`} />
        </Tooltip>
      </div>

      <div className="wf-node-ports" style={{ minHeight: Math.max(24, maxPorts * 20) }}>
        <div className="wf-port-col left">
          {inputs.map((port) => {
            const meta = PORT_KIND_META[port.kind] ?? { label: port.kind, color: "#64748b" };
            return (
              <div key={port.id} className="wf-port-row left">
                <Handle
                  type="target"
                  position={Position.Left}
                  id={port.id}
                  className="wf-handle"
                  style={{ background: meta.color }}
                  title={`${port.label} (${meta.label})`}
                />
                <span className="wf-port-label">{port.label}</span>
              </div>
            );
          })}
        </div>
        <div className="wf-port-col right">
          {outputs.map((port) => {
            const meta = PORT_KIND_META[port.kind] ?? { label: port.kind, color: "#64748b" };
            return (
              <div key={port.id} className="wf-port-row right">
                <span className="wf-port-label">{port.label}</span>
                <Handle
                  type="source"
                  position={Position.Right}
                  id={port.id}
                  className="wf-handle"
                  style={{ background: meta.color }}
                  title={`${port.label} (${meta.label})`}
                />
              </div>
            );
          })}
        </div>
      </div>

      <div className="wf-node-footer">
        <span className="wf-node-category">{spec?.category ?? "Component"}</span>
        <span className="wf-node-hint">
          {spec?.opensDialog ? "Double-click to configure" : "Double-click to open"}
        </span>
      </div>
    </div>
  );
}
