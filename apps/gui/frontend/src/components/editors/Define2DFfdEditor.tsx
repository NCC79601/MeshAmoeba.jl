import { useCallback, useEffect, useMemo, useState } from "react";
import {
  Button,
  Checkbox,
  Dialog,
  DialogActions,
  DialogBody,
  DialogContent,
  DialogSurface,
  DialogTitle,
  Input,
  Spinner,
  Switch,
  ToggleButton,
  Tooltip
} from "@fluentui/react-components";
import {
  Add16Regular,
  ArrowSync16Regular,
  Delete16Regular,
  Dismiss16Regular,
  FullScreenMaximize16Regular,
  LayerDiagonalAddRegular
} from "@fluentui/react-icons";
import { api } from "../../api/client";
import type {
  AppStatePayload,
  FFDBlockInfo,
  Ffd2dPreviewData,
  FlowpathResponse,
  Mag2SurfaceBundle,
  ProjectionMode,
  SelectionItem,
  SurfaceColorMode,
  SurfaceRenderMode,
  TabCameraState,
  ThemeMode,
  ToolMode,
  Vec3,
  ViewportContextTarget,
  VisibilityMode
} from "../../api/types";
import { computeMeshMidPitchDeg, sample2DBlockBoundaryCurves } from "../../viewport/bsplineEval";
import { SceneView } from "../../viewport/SceneView";
import { FfdHierarchyTree } from "../FfdHierarchyTree";
import { FloatingMicaCard, FloatingMicaRail, FluentDropdown } from "../FloatingMicaCard";
import { MeridionalPlaneBar } from "./MeridionalPlaneBar";

export interface Define2DFfdEditorProps {
  tabId?: string;
  app: AppStatePayload | null;
  surface?: Mag2SurfaceBundle | null;
  theme: ThemeMode;
  renderMode?: SurfaceRenderMode;
  projectionMode?: ProjectionMode;
  showGrid: boolean;
  showAxes: boolean;
  showFeatureEdges?: boolean;
  surfaceColorMode?: SurfaceColorMode;
  toolMode?: ToolMode;
  cameraFitKey?: number;
  initialCamera?: TabCameraState;
  globalSurfaceMode?: VisibilityMode;
  surfaceModes?: Record<string, VisibilityMode>;
  hiddenKeys?: Record<string, boolean>;
  selection?: SelectionItem;
  meridionalSliceThetaDeg?: number;
  onMeridionalSliceThetaChange?: (thetaDeg: number) => void;
  activeFfdBlockIndex: number;
  hubPatches: string[];
  shroudPatches: string[];
  busy?: boolean;
  onSelectFfdBlock: (index: number) => void;
  onSelectCp?: (idx: number) => void;
  onSelectCpIndices?: (idxs: number[]) => void;
  onFlowpathPatchesChange: (hubPatches: string[], shroudPatches: string[]) => void;
  onFfdAction: (body: Record<string, unknown>) => void;
  onToolMode?: (m: ToolMode) => void;
  onCameraChange?: (cam: TabCameraState) => void;
  onFitView?: () => void;
  onViewportContextMenu?: (target: ViewportContextTarget, x: number, y: number) => void;
  onNotify: (intent: "info" | "success" | "warning" | "error", title: string, body?: string) => void;
}

const CURVE_TYPE_OPTIONS = [
  { value: "bspline", label: "B-Spline" },
  { value: "bezier_hermite", label: "Cubic Bézier (C¹)" }
];

const ZONE_FLOWPATH_PALETTE: ReadonlyArray<readonly [string, string]> = [
  ["#0d9488", "#f59e0b"],
  ["#2563eb", "#ec4899"],
  ["#16a34a", "#ea580c"],
  ["#7c3aed", "#ca8a04"]
];

function intVal(raw: string, fallback: number, minVal = 0): number {
  const n = parseInt(raw, 10);
  return Number.isNaN(n) ? fallback : Math.max(minVal, n);
}

function numVal(raw: string, fallback: number): number {
  const n = parseFloat(raw);
  return Number.isFinite(n) ? n : fallback;
}

export function Define2DFfdEditor(props: Define2DFfdEditorProps) {
  const {
    app,
    surface = null,
    theme,
    showGrid,
    showAxes,
    activeFfdBlockIndex,
    hubPatches,
    shroudPatches,
    busy,
    onSelectFfdBlock,
    onFlowpathPatchesChange,
    onFfdAction,
    onNotify
  } = props;

  const blocks2d = useMemo(
    () => (app?.ffd_blocks ?? []).filter((b) => b.dim === 2),
    [app?.ffd_blocks]
  );
  const activeBlock: FFDBlockInfo | null = useMemo(
    () => blocks2d.find((b) => b.index === activeFfdBlockIndex) ?? blocks2d[0] ?? null,
    [blocks2d, activeFfdBlockIndex]
  );

  const [flowpath, setFlowpath] = useState<FlowpathResponse | null>(null);
  const [loadingFp, setLoadingFp] = useState(false);
  const [showFlowpath, setShowFlowpath] = useState(true);
  const [showAutoCurves, setShowAutoCurves] = useState(true);
  const [show3dMesh, setShow3dMesh] = useState(false);
  const [show3dFeatureEdges, setShow3dFeatureEdges] = useState(false);
  const [alignTrigger, setAlignTrigger] = useState(0);
  const [localToolMode, setLocalToolMode] = useState<ToolMode>("gizmo");
  const [localSelectedCpIndices, setLocalSelectedCpIndices] = useState<number[]>([]);
  const [layerEditMode, setLayerEditMode] = useState<"none" | "insert" | "delete">("none");
  const [highResConfirm, setHighResConfirm] = useState<{
    nCp: number[];
    run: () => void;
  } | null>(null);

  useEffect(() => {
    if (layerEditMode === "none") return;
    const onKey = (ev: KeyboardEvent) => {
      if (ev.key === "Escape") setLayerEditMode("none");
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [layerEditMode]);

  const confirmIfHighRes = (nCp: number[], run: () => void) => {
    if (nCp.some((n) => n > 20)) {
      setHighResConfirm({ nCp, run });
    } else {
      run();
    }
  };

  // Create form
  const [createOpen, setCreateOpen] = useState(false);
  const [newName, setNewName] = useState("");
  const [newNcp, setNewNcp] = useState<[string, string]>(["4", "3"]);
  const [newDeg, setNewDeg] = useState<[string, string]>(["3", "2"]);
  const [newCurveType, setNewCurveType] = useState<"bspline" | "bezier_hermite">("bspline");
  const [newBezierSegs, setNewBezierSegs] = useState("2");
  const [newTargetZones, setNewTargetZones] = useState<string[]>([]);

  // Active block edits
  const [editNcp, setEditNcp] = useState<[string, string]>(["4", "3"]);
  const [editDeg, setEditDeg] = useState<[string, string]>(["3", "2"]);
  const [editCurveType, setEditCurveType] = useState<"bspline" | "bezier_hermite">("bspline");
  const [editBezierSegs, setEditBezierSegs] = useState("2");
  const [editClamp, setEditClamp] = useState<[[string, string], [string, string]]>([
    ["0", "0"],
    ["0", "0"]
  ]);
  const [editTargetZones, setEditTargetZones] = useState<string[]>([]);

  const [selectedCp, setSelectedCp] = useState(1);
  const [zDraft, setZDraft] = useState("0");
  const [rDraft, setRDraft] = useState("0");

  const hasZones = Boolean(app && app.zones.length > 0);
  const multiZone = (app?.zones.length ?? 0) > 1;
  const allPatches = useMemo(
    () => Array.from(new Set((app?.zones ?? []).flatMap((z) => z.patches.map((p) => p.name)))),
    [app?.zones]
  );

  const cylindricalFrame = useMemo(() => {
    const cs = app?.coordinate_system;
    if (!cs || cs.type !== "cylindrical") return null;
    return { origin: cs.origin, axis: cs.axis };
  }, [app?.coordinate_system]);

  const thetaDeg = props.meridionalSliceThetaDeg ?? 90;
  const midPitchDeg = useMemo(
    () =>
      computeMeshMidPitchDeg(
        surface?.zones,
        cylindricalFrame?.origin ?? [0, 0, 0],
        cylindricalFrame?.axis ?? [0, 0, 1]
      ),
    [surface?.zones, cylindricalFrame]
  );

  const ffd2dPreviews = useMemo<Ffd2dPreviewData[]>(() => {
    const origin: Vec3 = cylindricalFrame?.origin ?? [0, 0, 0];
    const axis: Vec3 = cylindricalFrame?.axis ?? [0, 0, 1];
    return blocks2d.map((b) => {
      const cpFlat = b.cp_coords0.map((p) => [p[0] ?? 0, p[1] ?? 0] as [number, number]);
      const nuBlock = b.n_cp[0] ?? 2;
      const curves = sample2DBlockBoundaryCurves(
        cpFlat,
        [nuBlock, b.n_cp[1] ?? 2],
        [b.degrees[0] ?? 1, b.degrees[1] ?? 2],
        Math.max(64, (nuBlock - 1) * 16),
        b.curve_type ?? "bspline"
      ).map((curve) => curve.map((p) => [p[0] ?? 0, p[1] ?? 0] as [number, number]));
      return {
        blockName: b.name,
        nCp: [b.n_cp[0] ?? 2, b.n_cp[1] ?? 2],
        cpFlat,
        curves,
        origin,
        axis,
        thetaMin: ((thetaDeg - 30) * Math.PI) / 180,
        thetaMax: ((thetaDeg + 30) * Math.PI) / 180
      };
    });
  }, [blocks2d, cylindricalFrame, thetaDeg]);

  const toggleItem = (list: string[], item: string, checked: boolean) =>
    checked ? (list.includes(item) ? list : [...list, item]) : list.filter((x) => x !== item);

  const nodeId = props.tabId?.startsWith("node:") ? props.tabId.slice(5) : undefined;
  const loadFlowpath = useCallback(
    async (hubList = hubPatches, shroudList = shroudPatches) => {
      if (!hasZones) {
        setFlowpath(null);
        return;
      }
      setLoadingFp(true);
      try {
        const res = await api.fetchFlowpath({
          zone_index: 0,
          node_id: nodeId,
          hub_patches: hubList.length > 0 ? hubList : undefined,
          shroud_patches: shroudList.length > 0 ? shroudList : undefined
        });
        setFlowpath(res);
      } catch (err) {
        onNotify("warning", "Flowpath Unavailable", err instanceof Error ? err.message : String(err));
      } finally {
        setLoadingFp(false);
      }
    },
    [hasZones, nodeId, hubPatches, shroudPatches, onNotify]
  );

  useEffect(() => {
    void loadFlowpath(hubPatches, shroudPatches);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [hasZones, app?.zones.length, hubPatches.join("|"), shroudPatches.join("|")]);

  // Auto-align orthogonally once when the editor opens with a flowpath ready.
  useEffect(() => {
    if (flowpath && alignTrigger === 0) {
      setAlignTrigger(1);
    }
  }, [flowpath, alignTrigger]);

  useEffect(() => {
    if (!activeBlock) return;
    setEditNcp([String(activeBlock.n_cp[0] ?? 2), String(activeBlock.n_cp[1] ?? 2)]);
    setEditDeg([String(activeBlock.degrees[0] ?? 1), String(activeBlock.degrees[1] ?? 1)]);
    const ct = activeBlock.curve_type === "bezier_hermite" ? "bezier_hermite" : "bspline";
    setEditCurveType(ct);
    if (ct === "bezier_hermite") {
      setEditBezierSegs(String(Math.max(1, Math.floor(((activeBlock.n_cp[0] ?? 4) - 1) / 3))));
    }
    setEditClamp([
      [String(activeBlock.clamped_faces[0]?.[0] ?? 0), String(activeBlock.clamped_faces[0]?.[1] ?? 0)],
      [String(activeBlock.clamped_faces[1]?.[0] ?? 0), String(activeBlock.clamped_faces[1]?.[1] ?? 0)]
    ]);
    setEditTargetZones(activeBlock.target_zones ?? []);
    const nPts = activeBlock.cp_coords0.length;
    setSelectedCp((prev) => Math.min(Math.max(1, prev), Math.max(1, nPts)));
    setLocalSelectedCpIndices((prev) => prev.filter((i) => i >= 1 && i <= nPts));
  }, [activeBlock]);

  useEffect(() => {
    if (!activeBlock) return;
    const pt = activeBlock.cp_coords0[selectedCp - 1];
    if (!pt) return;
    setZDraft(String(Number((pt[0] ?? 0).toFixed(5))));
    setRDraft(String(Number((pt[1] ?? 0).toFixed(5))));
  }, [activeBlock, selectedCp]);

  const commitCp = (blockIndex: number, cpIdx: number, pt: [number, number]) => {
    onFfdAction({
      action: "set_baseline_cp",
      block_index: blockIndex,
      cp_index: cpIdx,
      position: pt
    });
  };

  const commitCpsBatch = (
    blockIndex: number,
    updates: Array<{ cp_index: number; position: [number, number] }>
  ) => {
    onFfdAction({
      action: "set_baseline_cps",
      block_index: blockIndex,
      updates
    });
  };

  const handleCreate2DBlock = () => {
    const segs = intVal(newBezierSegs, 2, 1);
    const ncp =
      newCurveType === "bezier_hermite"
        ? [3 * segs + 1, intVal(newNcp[1], 3, 2)]
        : [intVal(newNcp[0], 4, 2), intVal(newNcp[1], 3, 2)];
    const deg =
      newCurveType === "bezier_hermite"
        ? [3, Math.min(intVal(newDeg[1], 2, 1), Math.min(ncp[1] - 1, 3))]
        : [
            Math.min(intVal(newDeg[0], 3, 1), Math.min(ncp[0] - 1, 3)),
            Math.min(intVal(newDeg[1], 2, 1), Math.min(ncp[1] - 1, 3))
          ];
    const body: Record<string, unknown> = {
      action: "create_block",
      name: newName.trim(),
      kind: "meridional_2d",
      dim: 2,
      n_cp: ncp,
      degrees: deg,
      curve_type: newCurveType,
      parent: "",
      nesting_mode: "root",
      target_zones: [...newTargetZones]
    };
    if (flowpath) {
      body.bmin = [flowpath.bounds.z_min, flowpath.bounds.r_min];
      body.bmax = [flowpath.bounds.z_max, flowpath.bounds.r_max];
    }
    confirmIfHighRes(ncp, () => {
      onFfdAction(body);
      setNewName("");
      setNewTargetZones([]);
      setCreateOpen(false);
    });
  };

  const handleUpdateBlock = () => {
    if (!activeBlock) return;
    const segs = intVal(editBezierSegs, 2, 1);
    const ncp =
      editCurveType === "bezier_hermite"
        ? [3 * segs + 1, intVal(editNcp[1], 2, 2)]
        : [intVal(editNcp[0], 2, 2), intVal(editNcp[1], 2, 2)];
    const deg =
      editCurveType === "bezier_hermite"
        ? [3, Math.min(intVal(editDeg[1], 1, 1), Math.min(ncp[1] - 1, 3))]
        : [
            Math.min(intVal(editDeg[0], 1, 1), Math.min(ncp[0] - 1, 3)),
            Math.min(intVal(editDeg[1], 1, 1), Math.min(ncp[1] - 1, 3))
          ];
    const clamped = [
      [intVal(editClamp[0][0], 0, 0), intVal(editClamp[0][1], 0, 0)],
      [intVal(editClamp[1][0], 0, 0), intVal(editClamp[1][1], 0, 0)]
    ];
    const payload = {
      action: "update_block",
      block_index: activeBlock.index,
      name: activeBlock.name,
      bmin: activeBlock.bmin,
      bmax: activeBlock.bmax,
      reset_box: false,
      n_cp: ncp,
      degrees: deg,
      curve_type: editCurveType,
      clamped_faces: clamped,
      parent: "",
      nesting_mode: "root",
      target_zones: [...editTargetZones]
    };
    confirmIfHighRes(ncp, () => onFfdAction(payload));
  };

  const handleReinitBlock = () => {
    if (!activeBlock) return;
    const segs = intVal(editBezierSegs, 2, 1);
    const ncp =
      editCurveType === "bezier_hermite"
        ? [3 * segs + 1, intVal(editNcp[1], 2, 2)]
        : [intVal(editNcp[0], 2, 2), intVal(editNcp[1], 2, 2)];
    const deg =
      editCurveType === "bezier_hermite"
        ? [3, Math.min(intVal(editDeg[1], 1, 1), Math.min(ncp[1] - 1, 3))]
        : [
            Math.min(intVal(editDeg[0], 1, 1), Math.min(ncp[0] - 1, 3)),
            Math.min(intVal(editDeg[1], 1, 1), Math.min(ncp[1] - 1, 3))
          ];
    const clamped = [
      [intVal(editClamp[0][0], 0, 0), intVal(editClamp[0][1], 0, 0)],
      [intVal(editClamp[1][0], 0, 0), intVal(editClamp[1][1], 0, 0)]
    ];
    const payload = {
      action: "reinit_block",
      block_index: activeBlock.index,
      n_cp: ncp,
      degrees: deg,
      curve_type: editCurveType,
      clamped_faces: clamped,
      parent: "",
      nesting_mode: "root",
      target_zones: [...editTargetZones]
    };
    confirmIfHighRes(ncp, () => onFfdAction(payload));
  };

  const toggleHubPatch = (pn: string, checked: boolean) => {
    const next = checked
      ? hubPatches.includes(pn)
        ? hubPatches
        : [...hubPatches, pn]
      : hubPatches.filter((x) => x !== pn);
    onFlowpathPatchesChange(next, shroudPatches);
  };

  const toggleShroudPatch = (pn: string, checked: boolean) => {
    const next = checked
      ? shroudPatches.includes(pn)
        ? shroudPatches
        : [...shroudPatches, pn]
      : shroudPatches.filter((x) => x !== pn);
    onFlowpathPatchesChange(hubPatches, next);
  };

  const block2dOptions = useMemo(
    () => blocks2d.map((b) => ({ value: String(b.index), label: `${b.name} (${b.n_cp.join("×")})` })),
    [blocks2d]
  );

  const liveBlockCpCoords = useMemo(
    () => (app?.ffd_blocks ?? []).map((b) => b.cp_coords0),
    [app?.ffd_blocks]
  );

  return (
    <div className="editor-workspace">
      <div className="editor-cmdbar">
        <div className="editor-cmdbar-group">
          <ToggleButton
            size="small"
            appearance="subtle"
            checked={showFlowpath}
            onClick={() => setShowFlowpath((v) => !v)}
          >
            Flowpath Mesh
          </ToggleButton>
          <ToggleButton
            size="small"
            appearance="subtle"
            checked={showAutoCurves}
            onClick={() => setShowAutoCurves((v) => !v)}
          >
            Auto Hub &amp; Shroud
          </ToggleButton>
          <ToggleButton
            size="small"
            appearance="subtle"
            checked={show3dMesh}
            onClick={() => setShow3dMesh((v) => !v)}
          >
            Show 3D Mesh
          </ToggleButton>
          <ToggleButton
            size="small"
            appearance="subtle"
            checked={show3dFeatureEdges}
            onClick={() => setShow3dFeatureEdges((v) => !v)}
          >
            Feature Edges
          </ToggleButton>
          <Button
            size="small"
            appearance="subtle"
            icon={loadingFp ? <Spinner size="tiny" /> : <ArrowSync16Regular />}
            disabled={!hasZones || loadingFp}
            onClick={() => void loadFlowpath()}
          >
            Refresh
          </Button>
          <Button
            size="small"
            appearance="subtle"
            icon={<FullScreenMaximize16Regular />}
            onClick={() => setAlignTrigger((n) => n + 1)}
          >
            Align &amp; Fit
          </Button>
        </div>

        <div className="editor-cmdbar-group">
          <FfdHierarchyTree
            blocks={app?.ffd_blocks ?? []}
            activeBlockIndex={activeBlock?.index ?? activeFfdBlockIndex}
            onSelectBlock={onSelectFfdBlock}
          />
          {blocks2d.length > 0 && (
            <FluentDropdown
              ariaLabel="Active 2D Meridional Block"
              style={{ width: 168 }}
              value={String(activeBlock?.index ?? "")}
              options={block2dOptions}
              onChange={(v) => onSelectFfdBlock(parseInt(v, 10) || blocks2d[0].index)}
            />
          )}
        </div>
      </div>

      <div className="editor-viewport-stage">
        <SceneView
          tabKey={props.tabId ?? "define_2d_ffd"}
          theme={theme}
          surface={surface}
          liveCoords={{}}
          obstacles={{}}
          refGeom={app?.ref_geom ?? []}
          ffd={null}
          ffdBlocks={app?.ffd_blocks}
          activeFfdBlockIndex={activeBlock?.index ?? activeFfdBlockIndex}
          cpCoords={[]}
          liveBlockCpCoords={liveBlockCpCoords}
          sliceData={null}
          sliceEnabled={false}
          renderMode={
            show3dMesh && (props.renderMode ?? "surface") === "surface"
              ? "surface_edges"
              : (props.renderMode ?? "surface_edges")
          }
          projectionMode={props.projectionMode ?? "orthographic"}
          showGrid={showGrid}
          showAxes={showAxes}
          showFeatureEdges={show3dFeatureEdges}
          surfaceColorMode={props.surfaceColorMode ?? "role"}
          cameraFitKey={props.cameraFitKey ?? 0}
          ffdEditMode="baseline"
          showFfd={true}
          showObstacles={false}
          globalSurfaceMode={show3dMesh ? (props.globalSurfaceMode ?? "ghost") : "hidden"}
          surfaceModes={show3dMesh ? (props.surfaceModes ?? {}) : {}}
          hiddenKeys={props.hiddenKeys ?? {}}
          selectedPatches={[]}
          selectedCpIndices={localSelectedCpIndices}
          boxSelectTarget="cp"
          toolMode={localToolMode}
          selection={
            props.selection ??
            (localSelectedCpIndices.length > 0 ? { kind: "cp", index: selectedCp } : { kind: "none" })
          }
          constraints={[]}
          anyViolated={false}
          cylindricalFrame={cylindricalFrame}
          meridionalSliceThetaDeg={thetaDeg}
          meridionalFlowpath={flowpath}
          showMeridionalHalfPlane={true}
          showMeridionalFlowpath={showFlowpath}
          showMeridionalAutoCurves={showAutoCurves}
          alignMeridionalTrigger={alignTrigger}
          ffd2dPreviews={ffd2dPreviews}
          layerEditMode={layerEditMode}
          onInsertLayer={(axis, spanIndex, t) => {
            if (!activeBlock) return;
            onFfdAction({
              action: "insert_layer",
              block_index: activeBlock.index,
              axis,
              span_index: spanIndex,
              t
            });
          }}
          onDeleteLayer={(axis, layerIndex) => {
            if (!activeBlock) return;
            onFfdAction({
              action: "delete_layer",
              block_index: activeBlock.index,
              axis,
              layer_index: layerIndex
            });
          }}
          initialCamera={props.initialCamera}
          onCameraChange={props.onCameraChange}
          onToolMode={(m) => {
            setLocalToolMode(m);
          }}
          onSelectCp={(idx) => {
            setSelectedCp(idx);
            setLocalSelectedCpIndices([idx]);
            props.onSelectCp?.(idx);
          }}
          onSelectCpIndices={(idxs) => {
            setLocalSelectedCpIndices(idxs);
            if (idxs.length > 0) setSelectedCp(idxs[idxs.length - 1]);
            props.onSelectCpIndices?.(idxs);
          }}
          onBaselineCp2dChange={commitCp}
          onBaselineCp2dBatchChange={commitCpsBatch}
          onViewportContextMenu={props.onViewportContextMenu}
          lastPick={null}
          evalMs={0}
          toastInfo={null}
        />

        <MeridionalPlaneBar
          thetaDeg={thetaDeg}
          midPitchDeg={midPitchDeg}
          onThetaChange={(deg) => props.onMeridionalSliceThetaChange?.(deg)}
          onAlignView={() => setAlignTrigger((n) => n + 1)}
        />

        <FloatingMicaRail railLabel="2D FFD Panels" width={346}>
          <FloatingMicaCard
            title="Meridional 2D Blocks"
            defaultOpen={true}
            highlighted
            headerActions={
              <Button
                size="small"
                appearance="subtle"
                icon={<Add16Regular />}
                disabled={!hasZones}
                onClick={() => setCreateOpen((v) => !v)}
              >
                New 2D FFD
              </Button>
            }
          >
            {!hasZones ? (
              <div className="hint-text">Import a mesh first to define meridional 2D FFD blocks.</div>
            ) : (
              <>
                {createOpen && (
                  <div className="mica-subform">
                    <div className="field-row">
                      <span className="field-label">Name</span>
                      <Input
                        size="small"
                        style={{ width: 152 }}
                        placeholder="Auto (e.g. merid_1)"
                        value={newName}
                        onChange={(_, d) => setNewName(d.value)}
                      />
                    </div>
                    <div className="field-row">
                      <span className="field-label">Curve Type</span>
                      <FluentDropdown
                        ariaLabel="Curve Type"
                        style={{ width: 152 }}
                        value={newCurveType}
                        options={CURVE_TYPE_OPTIONS}
                        onChange={(v) => setNewCurveType(v as "bspline" | "bezier_hermite")}
                      />
                    </div>
                    {newCurveType === "bezier_hermite" ? (
                      <>
                        <div className="field-row">
                          <span className="field-label">Segments (z) / r CPs</span>
                          <div className="path-row" style={{ width: 132 }}>
                            <input
                              className="cad-input"
                              type="number"
                              min={1}
                              value={newBezierSegs}
                              onChange={(e) => setNewBezierSegs(e.target.value)}
                            />
                            <input
                              className="cad-input"
                              type="number"
                              min={2}
                              value={newNcp[1]}
                              onChange={(e) => setNewNcp([newNcp[0], e.target.value])}
                            />
                          </div>
                        </div>
                        <div className="field-row">
                          <span className="field-label">r Degree</span>
                          <input
                            className="cad-input"
                            style={{ width: 132 }}
                            type="number"
                            min={1}
                            max={Math.max(1, Math.min(intVal(newNcp[1], 2, 2) - 1, 3))}
                            disabled={intVal(newNcp[1], 2, 2) <= 2}
                            value={
                              intVal(newNcp[1], 2, 2) <= 2
                                ? "1"
                                : String(
                                    Math.min(
                                      intVal(newDeg[1], 2, 1),
                                      Math.min(intVal(newNcp[1], 2, 2) - 1, 3)
                                    )
                                  )
                            }
                            onChange={(e) => setNewDeg([newDeg[0], e.target.value])}
                            title="Polynomial degree along r (1=linear, 2=quadratic, 3=cubic)"
                          />
                        </div>
                        {intVal(newNcp[1], 2, 2) <= 2 && (
                          <div className="hint-text" style={{ marginTop: -2, marginBottom: 4 }}>
                            Linear for 2 r-CPs; increase r CPs to 3+ for quadratic/cubic.
                          </div>
                        )}
                      </>
                    ) : (
                      <>
                        <div className="field-row">
                          <span className="field-label">Control Points (z, r)</span>
                          <div className="path-row" style={{ width: 132 }}>
                            <input
                              className="cad-input"
                              type="number"
                              min={2}
                              value={newNcp[0]}
                              onChange={(e) => setNewNcp([e.target.value, newNcp[1]])}
                            />
                            <input
                              className="cad-input"
                              type="number"
                              min={2}
                              value={newNcp[1]}
                              onChange={(e) => setNewNcp([newNcp[0], e.target.value])}
                            />
                          </div>
                        </div>
                        <div className="field-row">
                          <span className="field-label">Degrees (z, r)</span>
                          <div className="path-row" style={{ width: 132 }}>
                            <input
                              className="cad-input"
                              type="number"
                              min={1}
                              max={3}
                              value={newDeg[0]}
                              onChange={(e) => setNewDeg([e.target.value, newDeg[1]])}
                            />
                            <input
                              className="cad-input"
                              type="number"
                              min={1}
                              max={3}
                              value={newDeg[1]}
                              onChange={(e) => setNewDeg([newDeg[0], e.target.value])}
                            />
                          </div>
                        </div>
                      </>
                    )}
                    {multiZone && (
                      <div className="field-stack">
                        <span className="field-label">Target Zones (empty = all)</span>
                        <div className="bounds-check-list" style={{ maxHeight: 72 }}>
                          {(app?.zones ?? []).map((z) => (
                            <Checkbox
                              key={`n2tz-${z.zone_index}`}
                              size="medium"
                              label={z.name}
                              checked={newTargetZones.includes(z.name)}
                              onChange={(_, d) =>
                                setNewTargetZones((prev) =>
                                  toggleItem(prev, z.name, Boolean(d.checked))
                                )
                              }
                            />
                          ))}
                        </div>
                      </div>
                    )}
                    <div className="field-row" style={{ marginBottom: 0 }}>
                      <Button
                        size="small"
                        appearance="primary"
                        className="fluent-cta-btn"
                        style={{ flex: 1 }}
                        icon={busy ? <Spinner size="tiny" /> : undefined}
                        disabled={busy}
                        onClick={handleCreate2DBlock}
                      >
                        Create 2D Block
                      </Button>
                      <Button
                        size="small"
                        appearance="secondary"
                        onClick={() => setCreateOpen(false)}
                      >
                        Cancel
                      </Button>
                    </div>
                  </div>
                )}

                {blocks2d.length === 0 ? (
                  <div className="hint-text">
                    No meridional 2D blocks yet. Click New 2D FFD above to create one.
                  </div>
                ) : (
                  <>
                    <div style={{ display: "flex", flexDirection: "column", gap: 3, marginBottom: 8 }}>
                      {blocks2d.map((b) => {
                        const isAct = b.index === activeBlock?.index;
                        return (
                          <div
                            key={b.index}
                            className={`tree-row ${isAct ? "selected" : ""}`}
                            style={{ paddingLeft: 6 }}
                            onClick={() => onSelectFfdBlock(b.index)}
                          >
                            <span className="tree-label">
                              <span className="tree-label-text" style={{ fontWeight: isAct ? 600 : 400 }}>
                                {b.name}
                              </span>
                            </span>
                            <span className="tree-actions">
                              <span className="hint-text tabular-num">{b.n_cp.join("×")}</span>
                              <button
                                type="button"
                                className="vis-btn"
                                title={`Delete ${b.name}`}
                                onClick={(e) => {
                                  e.stopPropagation();
                                  onFfdAction({ action: "delete_block", block_index: b.index });
                                }}
                              >
                                <Delete16Regular />
                              </button>
                            </span>
                          </div>
                        );
                      })}
                    </div>

                    {activeBlock && (
                      <>
                        <div className="field-row">
                          <span className="field-label">Curve Type</span>
                          <FluentDropdown
                            ariaLabel="Edit Curve Type"
                            style={{ width: 152 }}
                            value={editCurveType}
                            options={CURVE_TYPE_OPTIONS}
                            onChange={(v) => setEditCurveType(v as "bspline" | "bezier_hermite")}
                          />
                        </div>
                        {editCurveType === "bezier_hermite" ? (
                          <>
                            <div className="field-row">
                              <span className="field-label">Segments (z) / r CPs</span>
                              <div className="path-row" style={{ width: 132 }}>
                                <input
                                  className="cad-input"
                                  type="number"
                                  min={1}
                                  value={editBezierSegs}
                                  onChange={(e) => setEditBezierSegs(e.target.value)}
                                />
                                <input
                                  className="cad-input"
                                  type="number"
                                  min={2}
                                  value={editNcp[1]}
                                  onChange={(e) => setEditNcp([editNcp[0], e.target.value])}
                                />
                              </div>
                            </div>
                            <div className="field-row">
                              <span className="field-label">r Degree</span>
                              <input
                                className="cad-input"
                                style={{ width: 132 }}
                                type="number"
                                min={1}
                                max={Math.max(1, Math.min(intVal(editNcp[1], 2, 2) - 1, 3))}
                                disabled={intVal(editNcp[1], 2, 2) <= 2}
                                value={
                                  intVal(editNcp[1], 2, 2) <= 2
                                    ? "1"
                                    : String(
                                        Math.min(
                                          intVal(editDeg[1], 1, 1),
                                          Math.min(intVal(editNcp[1], 2, 2) - 1, 3)
                                        )
                                      )
                                }
                                onChange={(e) => setEditDeg([editDeg[0], e.target.value])}
                                title="Polynomial degree along r (1=linear, 2=quadratic, 3=cubic)"
                              />
                            </div>
                            {intVal(editNcp[1], 2, 2) <= 2 && (
                              <div className="hint-text" style={{ marginTop: -2, marginBottom: 4 }}>
                                Linear for 2 r-CPs; increase r CPs to 3+ for quadratic/cubic.
                              </div>
                            )}
                          </>
                        ) : (
                          <>
                            <div className="field-row">
                              <span className="field-label">Control Points (z, r)</span>
                              <div className="path-row" style={{ width: 132 }}>
                                <input
                                  className="cad-input"
                                  type="number"
                                  min={2}
                                  value={editNcp[0]}
                                  onChange={(e) => setEditNcp([e.target.value, editNcp[1]])}
                                />
                                <input
                                  className="cad-input"
                                  type="number"
                                  min={2}
                                  value={editNcp[1]}
                                  onChange={(e) => setEditNcp([editNcp[0], e.target.value])}
                                />
                              </div>
                            </div>
                            <div className="field-row">
                              <span className="field-label">Degrees (z, r)</span>
                              <div className="path-row" style={{ width: 132 }}>
                                <input
                                  className="cad-input"
                                  type="number"
                                  min={1}
                                  max={3}
                                  value={editDeg[0]}
                                  onChange={(e) => setEditDeg([e.target.value, editDeg[1]])}
                                />
                                <input
                                  className="cad-input"
                                  type="number"
                                  min={1}
                                  max={3}
                                  value={editDeg[1]}
                                  onChange={(e) => setEditDeg([editDeg[0], e.target.value])}
                                />
                              </div>
                            </div>
                          </>
                        )}
                        <div className="field-row">
                          <span className="field-label">Clamped z (- / +)</span>
                          <div className="path-row" style={{ width: 132 }}>
                            <input
                              className="cad-input"
                              type="number"
                              min={0}
                              value={editClamp[0][0]}
                              onChange={(e) =>
                                setEditClamp([[e.target.value, editClamp[0][1]], editClamp[1]])
                              }
                            />
                            <input
                              className="cad-input"
                              type="number"
                              min={0}
                              value={editClamp[0][1]}
                              onChange={(e) =>
                                setEditClamp([[editClamp[0][0], e.target.value], editClamp[1]])
                              }
                            />
                          </div>
                        </div>
                        <div className="field-row">
                          <span className="field-label">Clamped r (- / +)</span>
                          <div className="path-row" style={{ width: 132 }}>
                            <input
                              className="cad-input"
                              type="number"
                              min={0}
                              value={editClamp[1][0]}
                              onChange={(e) =>
                                setEditClamp([editClamp[0], [e.target.value, editClamp[1][1]]])
                              }
                            />
                            <input
                              className="cad-input"
                              type="number"
                              min={0}
                              value={editClamp[1][1]}
                              onChange={(e) =>
                                setEditClamp([editClamp[0], [editClamp[1][0], e.target.value]])
                              }
                            />
                          </div>
                        </div>
                        {multiZone && (
                          <div className="field-stack">
                            <span className="field-label">Target Zones (empty = all)</span>
                            <div className="bounds-check-list" style={{ maxHeight: 72 }}>
                              {(app?.zones ?? []).map((z) => (
                                <Checkbox
                                  key={`e2tz-${z.zone_index}`}
                                  size="medium"
                                  label={z.name}
                                  checked={editTargetZones.includes(z.name)}
                                  onChange={(_, d) =>
                                    setEditTargetZones((prev) =>
                                      toggleItem(prev, z.name, Boolean(d.checked))
                                    )
                                  }
                                />
                              ))}
                            </div>
                          </div>
                        )}
                        <div className="field-row" style={{ gap: 4, marginBottom: 4 }}>
                          <ToggleButton
                            size="small"
                            appearance={layerEditMode === "insert" ? "primary" : "secondary"}
                            icon={<LayerDiagonalAddRegular fontSize={16} />}
                            style={{ flex: 1 }}
                            disabled={busy}
                            checked={layerEditMode === "insert"}
                            onClick={() =>
                              setLayerEditMode((m) => (m === "insert" ? "none" : "insert"))
                            }
                          >
                            Insert Layer
                          </ToggleButton>
                          <ToggleButton
                            size="small"
                            appearance={layerEditMode === "delete" ? "primary" : "secondary"}
                            icon={<Delete16Regular />}
                            style={{ flex: 1 }}
                            disabled={
                              busy ||
                              ((editCurveType === "bezier_hermite"
                                ? (activeBlock.n_cp[0] ?? 4) < 7
                                : (activeBlock.n_cp[0] ?? 2) < 3) &&
                                (activeBlock.n_cp[1] ?? 2) < 3)
                            }
                            checked={layerEditMode === "delete"}
                            onClick={() =>
                              setLayerEditMode((m) => (m === "delete" ? "none" : "delete"))
                            }
                          >
                            Delete Layer
                          </ToggleButton>
                          {layerEditMode !== "none" && (
                            <Tooltip content="Exit layer edit mode (Esc)" relationship="label">
                              <Button
                                size="small"
                                appearance="subtle"
                                icon={<Dismiss16Regular />}
                                onClick={() => setLayerEditMode("none")}
                              />
                            </Tooltip>
                          )}
                        </div>
                        {layerEditMode !== "none" && (
                          <div className="hint-text" style={{ marginBottom: 6 }}>
                            {layerEditMode === "insert"
                              ? "Hover any lattice edge to preview a new row/column, then click to insert. Press Esc or × to exit."
                              : "Hover a row/column or control point to highlight in red, then click to delete. Press Esc or × to exit."}
                          </div>
                        )}
                        <div className="field-row" style={{ gap: 4, marginBottom: 8 }}>
                          <Button
                            size="small"
                            appearance="primary"
                            className="fluent-cta-btn"
                            style={{ flex: 1 }}
                            icon={busy ? <Spinner size="tiny" /> : undefined}
                            disabled={busy}
                            onClick={handleUpdateBlock}
                          >
                            Update 2D Block
                          </Button>
                          <Button
                            size="small"
                            appearance="secondary"
                            disabled={busy}
                            onClick={handleReinitBlock}
                          >
                            Re-init
                          </Button>
                        </div>

                        {activeBlock.cp_coords0.length > 0 && (
                          <div className="field-row" style={{ marginBottom: 0 }}>
                            <span className="field-label">CP #{selectedCp} (z, r)</span>
                            <div className="path-row" style={{ width: 184 }}>
                              <input
                                className="cad-input"
                                type="number"
                                step="0.01"
                                value={zDraft}
                                onChange={(e) => setZDraft(e.target.value)}
                              />
                              <input
                                className="cad-input"
                                type="number"
                                step="0.01"
                                value={rDraft}
                                onChange={(e) => setRDraft(e.target.value)}
                              />
                              <Button
                                size="small"
                                appearance="secondary"
                                disabled={busy}
                                onClick={() =>
                                  commitCp(activeBlock.index, selectedCp, [
                                    numVal(zDraft, activeBlock.cp_coords0[selectedCp - 1]?.[0] ?? 0),
                                    numVal(rDraft, activeBlock.cp_coords0[selectedCp - 1]?.[1] ?? 0)
                                  ])
                                }
                              >
                                Set
                              </Button>
                            </div>
                          </div>
                        )}
                      </>
                    )}
                  </>
                )}
              </>
            )}
          </FloatingMicaCard>

          <FloatingMicaCard title="Meridional Bounds" defaultOpen={false}>
            <div className="field-row">
              <span className="field-label" style={{ display: "inline-flex", alignItems: "center", gap: 6 }}>
                <span className="legend-line" style={{ background: "#0284c7" }} />
                FFD Outline / Flowpath
              </span>
              <Switch checked={showFlowpath} onChange={(_, d) => setShowFlowpath(d.checked)} />
            </div>
            <div className="field-row">
              <span className="field-label" style={{ display: "inline-flex", alignItems: "center", gap: 6 }}>
                <span className="legend-line" style={{ background: "#0d9488" }} />
                Auto Hub &amp; Shroud
              </span>
              <Switch checked={showAutoCurves} onChange={(_, d) => setShowAutoCurves(d.checked)} />
            </div>
            {flowpath?.zones && flowpath.zones.length > 1 && (
              <div style={{ display: "flex", flexWrap: "wrap", gap: 8, marginBottom: 4 }}>
                {flowpath.zones.map((zd, idx) => {
                  const [hubColor, shroudColor] =
                    ZONE_FLOWPATH_PALETTE[idx % ZONE_FLOWPATH_PALETTE.length];
                  return (
                    <span
                      key={`zleg-${zd.zone_index}`}
                      className="hint-text"
                      style={{ display: "inline-flex", alignItems: "center", gap: 4 }}
                    >
                      <span className="legend-line" style={{ background: hubColor, width: 8 }} />
                      <span className="legend-line" style={{ background: shroudColor, width: 8 }} />
                      {zd.name}
                    </span>
                  );
                })}
              </div>
            )}

            <div className="bounds-grid-2x2" style={{ marginTop: 6 }}>
              <div>
                <div
                  className="insp-subtitle"
                  style={{ marginTop: 0, display: "flex", alignItems: "center", gap: 5 }}
                >
                  <span className="legend-line" style={{ background: "#0d9488", width: 10 }} />
                  Hub Patches
                </div>
                <div className="bounds-check-list mica-scroll-fade">
                  {multiZone
                    ? (app?.zones ?? []).map((z) => (
                        <div key={`hubg-${z.zone_index}`}>
                          <div className="hint-text" style={{ fontWeight: 600, marginTop: 2 }}>
                            {z.name}
                          </div>
                          {z.patches
                            .filter((p) => p.role !== "internal")
                            .map((p) => {
                              const qual = `${z.name}:${p.name}`;
                              return (
                                <Checkbox
                                  key={`hub-${qual}`}
                                  size="medium"
                                  label={p.name}
                                  checked={hubPatches.includes(qual) || hubPatches.includes(p.name)}
                                  onChange={(_, d) => toggleHubPatch(qual, Boolean(d.checked))}
                                />
                              );
                            })}
                        </div>
                      ))
                    : allPatches.map((pn) => (
                        <Checkbox
                          key={`hub-${pn}`}
                          size="medium"
                          label={pn}
                          checked={hubPatches.includes(pn)}
                          onChange={(_, d) => toggleHubPatch(pn, Boolean(d.checked))}
                        />
                      ))}
                </div>
              </div>

              <div>
                <div
                  className="insp-subtitle"
                  style={{ marginTop: 0, display: "flex", alignItems: "center", gap: 5 }}
                >
                  <span className="legend-line" style={{ background: "#f59e0b", width: 10 }} />
                  Shroud Patches
                </div>
                <div className="bounds-check-list mica-scroll-fade">
                  {multiZone
                    ? (app?.zones ?? []).map((z) => (
                        <div key={`shroudg-${z.zone_index}`}>
                          <div className="hint-text" style={{ fontWeight: 600, marginTop: 2 }}>
                            {z.name}
                          </div>
                          {z.patches
                            .filter((p) => p.role !== "internal")
                            .map((p) => {
                              const qual = `${z.name}:${p.name}`;
                              return (
                                <Checkbox
                                  key={`shroud-${qual}`}
                                  size="medium"
                                  label={p.name}
                                  checked={
                                    shroudPatches.includes(qual) || shroudPatches.includes(p.name)
                                  }
                                  onChange={(_, d) => toggleShroudPatch(qual, Boolean(d.checked))}
                                />
                              );
                            })}
                        </div>
                      ))
                    : allPatches.map((pn) => (
                        <Checkbox
                          key={`shroud-${pn}`}
                          size="medium"
                          label={pn}
                          checked={shroudPatches.includes(pn)}
                          onChange={(_, d) => toggleShroudPatch(pn, Boolean(d.checked))}
                        />
                      ))}
                </div>
              </div>
            </div>
          </FloatingMicaCard>
        </FloatingMicaRail>
      </div>

      <Dialog
        open={highResConfirm !== null}
        onOpenChange={(_, data) => {
          if (!data.open) setHighResConfirm(null);
        }}
      >
        <DialogSurface className="mica-dialog-surface" style={{ maxWidth: 420, width: "90vw" }}>
          <DialogBody>
            <DialogTitle>High Control-Point Resolution</DialogTitle>
            <DialogContent>
              {highResConfirm
                ? `This 2D meridional FFD uses (${highResConfirm.nCp.join(" × ")}) = ${highResConfirm.nCp.reduce((a, b) => a * b, 1)} control points (exceeds 20 on at least one axis). Large lattices can slow down curve evaluation and optimization. Continue?`
                : ""}
            </DialogContent>
            <DialogActions>
              <Button size="small" appearance="secondary" onClick={() => setHighResConfirm(null)}>
                Cancel
              </Button>
              <Button
                size="small"
                appearance="primary"
                onClick={() => {
                  const fn = highResConfirm?.run;
                  setHighResConfirm(null);
                  fn?.();
                }}
              >
                Continue
              </Button>
            </DialogActions>
          </DialogBody>
        </DialogSurface>
      </Dialog>
    </div>
  );
}
