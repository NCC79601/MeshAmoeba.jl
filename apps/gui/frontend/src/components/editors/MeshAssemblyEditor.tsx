import { useEffect, useState } from "react";
import { Badge, Button, Input, Spinner, Tooltip } from "@fluentui/react-components";
import {
  Checkmark16Regular,
  Dismiss16Regular,
  Edit16Regular,
  Eye16Regular,
  EyeOff16Regular
} from "@fluentui/react-icons";
import type {
  AppStatePayload,
  Mag2SurfaceBundle,
  ProjectionMode,
  SurfaceColorMode,
  SurfaceRenderMode,
  TabCameraState,
  ThemeMode,
  ToolMode,
  ViewportContextTarget,
  VisibilityMode
} from "../../api/types";
import { SceneView } from "../../viewport/SceneView";
import { FloatingMicaCard, FloatingMicaRail } from "../FloatingMicaCard";
import { ViewportCommandBar } from "./ViewportCommandBar";

export interface MeshAssemblyEditorProps {
  tabId: string;
  nodeId?: string;
  upstreamLabels: string[];
  theme: ThemeMode;
  app: AppStatePayload | null;
  surface: Mag2SurfaceBundle | null;
  renderMode: SurfaceRenderMode;
  projectionMode: ProjectionMode;
  showGrid: boolean;
  showAxes: boolean;
  showFeatureEdges?: boolean;
  surfaceColorMode: SurfaceColorMode;
  toolMode: ToolMode;
  cameraFitKey: number;
  initialCamera?: TabCameraState;
  globalSurfaceMode: VisibilityMode;
  surfaceModes: Record<string, VisibilityMode>;
  hiddenKeys: Record<string, boolean>;
  evalMs: number;
  toastInfo: string | null;
  busy?: boolean;
  onToolMode: (m: ToolMode) => void;
  onRenderModeChange: (mode: SurfaceRenderMode) => void;
  onCameraChange: (cam: TabCameraState) => void;
  onFitView: () => void;
  onSetSurfaceMode: (key: string, mode: VisibilityMode) => void;
  onShowAllSurfaces: () => void;
  onRenameZone: (zoneIndex: number, newName: string) => Promise<boolean>;
  onViewportContextMenu: (target: ViewportContextTarget, x: number, y: number) => void;
}

const EMPTY_LIVE_COORDS: Record<number, Float32Array> = {};

function nextVis(m: VisibilityMode): VisibilityMode {
  return m === "solid" ? "ghost" : m === "ghost" ? "hidden" : "solid";
}

export function MeshAssemblyEditor(props: MeshAssemblyEditorProps) {
  const { app, surface, upstreamLabels, busy } = props;
  const zones = app?.zones ?? [];
  const [editingZoneIdx, setEditingZoneIdx] = useState<number | null>(null);
  const [nameDraft, setNameDraft] = useState("");
  const [savingIdx, setSavingIdx] = useState<number | null>(null);

  useEffect(() => {
    setEditingZoneIdx(null);
  }, [props.tabId]);

  const commitRename = async (zoneIndex: number, currentName: string) => {
    const trimmed = nameDraft.trim();
    setEditingZoneIdx(null);
    if (!trimmed || trimmed === currentName) return;
    setSavingIdx(zoneIndex);
    try {
      await props.onRenameZone(zoneIndex, trimmed);
    } finally {
      setSavingIdx(null);
    }
  };

  return (
    <div className="editor-workspace">
      <ViewportCommandBar
        toolMode={props.toolMode}
        renderMode={props.renderMode}
        showMeasureTool={false}
        onToolMode={props.onToolMode}
        onRenderModeChange={props.onRenderModeChange}
        onFitView={props.onFitView}
        rightSlot={
          <Button size="small" appearance="secondary" onClick={props.onShowAllSurfaces}>
            Show All
          </Button>
        }
      />

      <div className="editor-viewport-stage">
        <SceneView
          tabKey={props.tabId}
          theme={props.theme}
          surface={surface}
          liveCoords={EMPTY_LIVE_COORDS}
          obstacles={{}}
          refGeom={[]}
          ffd={null}
          cpCoords={[]}
          sliceData={null}
          sliceEnabled={false}
          renderMode={props.renderMode}
          projectionMode={props.projectionMode}
          showGrid={props.showGrid}
          showAxes={props.showAxes}
          showFeatureEdges={props.showFeatureEdges}
          surfaceColorMode={props.surfaceColorMode}
          cameraFitKey={props.cameraFitKey}
          ffdEditMode="deform"
          showFfd={false}
          showObstacles={false}
          globalSurfaceMode={props.globalSurfaceMode}
          surfaceModes={props.surfaceModes}
          hiddenKeys={props.hiddenKeys}
          selectedPatches={[]}
          toolMode={props.toolMode}
          selection={{ kind: "none" }}
          constraints={[]}
          anyViolated={false}
          readOnly={true}
          showFfdControls={false}
          initialCamera={props.initialCamera}
          onCameraChange={props.onCameraChange}
          onToolMode={props.onToolMode}
          onViewportContextMenu={props.onViewportContextMenu}
          lastPick={null}
          evalMs={props.evalMs}
          toastInfo={props.toastInfo}
        />

        <FloatingMicaRail railLabel="Mesh Assembly Panels" width={346}>
          <FloatingMicaCard title="Assembled Zones" defaultOpen={true} highlighted>
            {zones.length === 0 ? (
              <div className="hint-text">
                Connect two or more upstream mesh branches into this Mesh Assembly node and update
                the stage.
              </div>
            ) : (
              <div className="mica-scroll-list mica-scroll-fade">
                {zones.map((z) => {
                  const zKey = `zone:${z.zone_index}`;
                  const vis = props.hiddenKeys[zKey]
                    ? "hidden"
                    : (props.surfaceModes[zKey] ?? props.globalSurfaceMode);
                  const isEditing = editingZoneIdx === z.zone_index;
                  const isSaving = savingIdx === z.zone_index;
                  return (
                    <div key={z.zone_index} className="raw-section-row">
                      <div className="raw-section-top">
                        {isEditing ? (
                          <Input
                            size="small"
                            autoFocus
                            style={{ flex: 1 }}
                            value={nameDraft}
                            onChange={(_, d) => setNameDraft(d.value)}
                            onKeyDown={(e) => {
                              if (e.key === "Enter") void commitRename(z.zone_index, z.name);
                              else if (e.key === "Escape") setEditingZoneIdx(null);
                            }}
                            onBlur={() => void commitRename(z.zone_index, z.name)}
                          />
                        ) : (
                          <span
                            className="tree-label-text"
                            style={{ fontWeight: 600, flex: 1 }}
                            title={z.source_path || z.name}
                          >
                            {z.name}
                          </span>
                        )}
                        <span className="tree-actions">
                          {isSaving ? (
                            <Spinner size="tiny" />
                          ) : isEditing ? (
                            <>
                              <button
                                type="button"
                                className="vis-btn"
                                title="Save Zone Name"
                                onMouseDown={(e) => {
                                  e.preventDefault();
                                  void commitRename(z.zone_index, z.name);
                                }}
                              >
                                <Checkmark16Regular />
                              </button>
                              <button
                                type="button"
                                className="vis-btn"
                                title="Cancel"
                                onMouseDown={(e) => {
                                  e.preventDefault();
                                  setEditingZoneIdx(null);
                                }}
                              >
                                <Dismiss16Regular />
                              </button>
                            </>
                          ) : (
                            <>
                              <Tooltip content="Rename Zone" relationship="label">
                                <button
                                  type="button"
                                  className="vis-btn"
                                  disabled={busy}
                                  aria-label={`Rename ${z.name}`}
                                  onClick={() => {
                                    setEditingZoneIdx(z.zone_index);
                                    setNameDraft(z.name);
                                  }}
                                >
                                  <Edit16Regular />
                                </button>
                              </Tooltip>
                              <button
                                type="button"
                                className={`vis-btn mode-${vis}`}
                                title={`Visibility: ${vis}`}
                                onClick={() => props.onSetSurfaceMode(zKey, nextVis(vis))}
                              >
                                {vis === "solid" ? (
                                  <Eye16Regular />
                                ) : vis === "ghost" ? (
                                  <span>◐</span>
                                ) : (
                                  <EyeOff16Regular />
                                )}
                              </button>
                            </>
                          )}
                        </span>
                      </div>
                      <div className="raw-section-meta" style={{ paddingLeft: 0 }}>
                        <span className="hint-text tabular-num">
                          {z.n_nodes.toLocaleString()} nodes · {z.n_cells.toLocaleString()} cells ·{" "}
                          {z.patches.length} patches
                        </span>
                        {z.transformed && (
                          <Badge size="small" appearance="tint" color="warning">
                            Transformed
                          </Badge>
                        )}
                      </div>
                    </div>
                  );
                })}
              </div>
            )}
          </FloatingMicaCard>

          <FloatingMicaCard title="Connected Upstream Branches" defaultOpen={true}>
            {upstreamLabels.length === 0 ? (
              <div className="hint-text">No upstream mesh branches connected yet.</div>
            ) : (
              <div className="field-stack" style={{ marginBottom: 0 }}>
                {upstreamLabels.map((lbl, idx) => (
                  <div key={`${lbl}-${idx}`} className="field-row" style={{ marginBottom: 2 }}>
                    <span className="field-label">Branch {idx + 1}</span>
                    <span className="kv-v" style={{ fontWeight: 500 }}>
                      {lbl}
                    </span>
                  </div>
                ))}
              </div>
            )}
          </FloatingMicaCard>
        </FloatingMicaRail>
      </div>
    </div>
  );
}
