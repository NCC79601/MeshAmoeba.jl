import { Handle, Position, type NodeProps } from "@xyflow/react";
import { Spinner, Tooltip } from "@fluentui/react-components";
import {
  ArrowClockwise16Regular,
  ArrowMove20Regular,
  ArrowSync20Regular,
  Box20Regular,
  CheckmarkCircle16Filled,
  Circle16Regular,
  CompassNorthwest20Regular,
  Cube20Regular,
  DocumentAdd20Regular,
  ErrorCircle16Filled,
  Grid20Regular,
  Layer20Regular,
  Options20Regular,
  Play20Regular,
  ShieldCheckmark20Regular,
  Tag20Regular,
  Target20Regular
} from "@fluentui/react-icons";
import type { WorkflowNodeData, WorkflowNodeKind, WorkflowNodeStatus } from "../api/types";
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
    case "coordinate_system":
      return <CompassNorthwest20Regular />;
    case "mesh_transform":
    case "coordinate_transform":
      return <ArrowMove20Regular />;
    case "boundary_conditions":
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

function renderStatusIcon(status: WorkflowNodeStatus) {
  switch (status) {
    case "ready":
      return <CheckmarkCircle16Filled />;
    case "outdated":
    case "warning":
      return <ArrowClockwise16Regular />;
    case "updating":
      return <Spinner size="extra-tiny" />;
    case "error":
      return <ErrorCircle16Filled />;
    case "unconnected":
    default:
      return <Circle16Regular />;
  }
}

function defaultStatusLabel(status: WorkflowNodeStatus): string {
  switch (status) {
    case "ready":
      return "Up to date";
    case "outdated":
      return "Outdated — upstream changed";
    case "warning":
      return "Warning";
    case "updating":
      return "Updating stage...";
    case "error":
      return "Stage error";
    case "unconnected":
    default:
      return "Unconnected";
  }
}

export function WorkflowNodeCard(props: NodeProps) {
  const data = props.data as unknown as WorkflowNodeData;
  const spec = NODE_CATALOG_BY_KIND[data.nodeType];
  const status: WorkflowNodeStatus = data.status ?? "unconnected";
  const borderStatusClass =
    status === "error"
      ? "status-error"
      : status === "outdated" || status === "warning"
        ? "status-warning"
        : "";

  const inputs = spec?.inputs ?? [];
  const outputs = spec?.outputs ?? [];
  const maxPorts = Math.max(inputs.length, outputs.length, 1);

  return (
    <div
      className={`wf-node-card ${props.selected ? "selected" : ""} ${borderStatusClass}`.trim()}
      data-node-kind={data.nodeType}
    >
      <div className="wf-node-header">
        <span className="wf-node-icon">{renderNodeIcon(data.nodeType)}</span>
        <span className="wf-node-title" title={data.label}>
          {data.label}
        </span>
        <Tooltip
          content={data.statusMessage || defaultStatusLabel(status)}
          relationship="label"
        >
          <span className={`wf-node-status-icon status-${status}`} aria-label={defaultStatusLabel(status)}>
            {renderStatusIcon(status)}
          </span>
        </Tooltip>
      </div>

      <div className="wf-node-ports" style={{ minHeight: Math.max(26, maxPorts * 20) }}>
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
      {status === "error" && (
        <Tooltip
          content={data.statusMessage || defaultStatusLabel(status)}
          relationship="description"
        >
          <div className="wf-node-error-snippet" role="note">
            {data.statusMessage || defaultStatusLabel(status)}
          </div>
        </Tooltip>
      )}
    </div>
  );
}
