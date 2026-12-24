import { useEffect, useMemo, useState } from "react";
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
  SpinButton,
  Spinner,
  Switch,
  ToggleButton,
  Tooltip
} from "@fluentui/react-components";
import {
  Add16Regular,
  ArrowResetRegular,
  Delete16Regular,
  Dismiss16Regular,
  Eye16Regular,
  EyeOff16Regular,
  LayerDiagonalAddRegular
} from "@fluentui/react-icons";
import type {
  AppStatePayload,
  Ffd2dPreviewData,
  FFDBlockInfo,
  GizmoTransformMode,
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
import { formatPatchDisplayName, getPatchVisibility } from "../../state/store";
import { getRoleSwatchColor } from "../../theme/cadTheme";
import { sample2DBlockBoundaryCurves } from "../../viewport/bsplineEval";
import { getPatchColorCss, SceneView } from "../../viewport/SceneView";
import { FfdHierarchyTree } from "../FfdHierarchyTree";
import { FloatingMicaCard, FloatingMicaRail, FluentDropdown } from "../FloatingMicaCard";
import { ViewportCommandBar } from "./ViewportCommandBar";

export interface Define3DFfdEditorProps {
  tabId: string;
  theme: ThemeMode;
  app: AppStatePayload | null;
  surface: Mag2SurfaceBundle | null;
  liveCoords: Record<number, Float32Array>;
  liveCpCoords: Vec3[];
  liveBlockCpCoords: number[][][];
  renderMode: SurfaceRenderMode;
  projectionMode: ProjectionMode;
  showGrid: boolean;
  showAxes: boolean;
  showFeatureEdges?: boolean;
  surfaceColorMode: SurfaceColorMode;
  toolMode: ToolMode;
  activeFfdBlockIndex: number;
  soloActiveFfd: boolean;
  showFfd: boolean;
  selectedCpIndices: number[];
  gizmoTransformMode: GizmoTransformMode;
  selectionBoxMode: "aabb" | "local";
  show2dFfdIn3d: boolean;
  cameraFitKey: number;
  initialCamera?: TabCameraState;
  globalSurfaceMode: VisibilityMode;
  surfaceModes: Record<string, VisibilityMode>;
  hiddenKeys: Record<string, boolean>;
  selection: SelectionItem;
  evalMs: number;
  toastInfo: string | null;
  busy?: boolean;
  onToolMode: (m: ToolMode) => void;
  onRenderModeChange: (mode: SurfaceRenderMode) => void;
  onToggleFfd: () => void;
  onCameraChange: (cam: TabCameraState) => void;
  onFitView: () => void;
  onSelectFfdBlock: (index: number) => void;
  onToggleSoloActiveFfd: (solo: boolean) => void;
  onSelectCp: (idx: number) => void;
  onSelectCpIndices: (indices: number[]) => void;
  onGizmoTransformModeChange: (mode: GizmoTransformMode) => void;
  onSelectionBoxModeChange: (mode: "aabb" | "local") => void;
  onToggleShow2dFfdIn3d: (show: boolean) => void;
  onBaselineCpChange: (idx: number, pos: Vec3) => void;
  onBaselineCpsBatchChange: (updates: { cp_index: number; position: Vec3 }[]) => void;
  onFfdAction: (body: Record<string, unknown>) => void;
  onResetCps: () => void;
  onSetSurfaceMode: (key: string, mode: VisibilityMode) => void;
  onPatchAction?: (body: {
    zone_index: number;
    action: "set_role" | "rename_alias" | "batch_alias_prefix" | "merge_patches" | "split_patch";
    patch_names: string[];
    role?: string;
    partner?: string;
  }) => Promise<boolean>;
  onViewportContextMenu: (target: ViewportContextTarget, x: number, y: number) => void;
}

const COORD_DEF_OPTIONS = [
  { value: "param_space", label: "Parent Parametric (Curvilinear)" },
  { value: "physical_additive", label: "World Cartesian (Additive)" }
];

const ROLE_BADGE_LABELS: Record<string, string> = {
  moving: "Deforming",
  fixed: "Fixed",
  free: "Volume-Follow",
  periodic: "Periodic",
  symmetry: "Symmetry",
  internal: "Internal (Ignored)"
};

function nextVis(m: VisibilityMode): VisibilityMode {
  return m === "solid" ? "ghost" : m === "ghost" ? "hidden" : "solid";
}

function clampInt(v: number, min: number, max: number): number {
  if (!Number.isFinite(v)) return min;
  return Math.max(min, Math.min(max, Math.round(v)));
}

function numVal(raw: string, fallback: number): number {
  const n = parseFloat(raw);
  return Number.isFinite(n) ? n : fallback;
}

export function Define3DFfdEditor(props: Define3DFfdEditorProps) {
  const {
    app,
    surface,
    activeFfdBlockIndex,
    soloActiveFfd,
    selectedCpIndices,
    gizmoTransformMode,
    surfaceColorMode,
    theme,
    busy,
    onToggleSoloActiveFfd
  } = props;
  const allBlocks = app?.ffd_blocks ?? [];
  const blocks3d = useMemo(() => allBlocks.filter((b) => b.dim === 3), [allBlocks]);
  const blocks2d = useMemo(() => allBlocks.filter((b) => b.dim === 2), [allBlocks]);
  const activeBlock: FFDBlockInfo | null = useMemo(
    () => blocks3d.find((b) => b.index === activeFfdBlockIndex) ?? blocks3d[0] ?? null,
    [blocks3d, activeFfdBlockIndex]
  );

  const cylindricalFrame = useMemo(() => {
    const cs = app?.coordinate_system;
    if (!cs) return null;
    if (cs.type !== "cylindrical" && blocks2d.length === 0) return null;
    return {
      origin: cs.origin as Vec3,
      axis: cs.axis as Vec3
    };
  }, [app?.coordinate_system, blocks2d.length]);

  const ffd2dPreviews: Ffd2dPreviewData[] = useMemo(() => {
    if (!props.show2dFfdIn3d || blocks2d.length === 0) return [];
    const origin: Vec3 = (app?.coordinate_system?.origin as Vec3 | undefined) ?? [0, 0, 0];
    const axis: Vec3 = (app?.coordinate_system?.axis as Vec3 | undefined) ?? [0, 0, 1];
    let thetaMin = -Math.PI / 6;
    let thetaMax = Math.PI / 6;
    const per = app?.zones?.[0]?.periodicity;
    if (per && per.type === "rotational" && per.n_blades && per.n_blades > 0) {
      const pitch = (2 * Math.PI) / per.n_blades;
      thetaMin = -pitch * 0.5;
      thetaMax = pitch * 0.5;
    }
    return blocks2d.map((blk) => {
      const ni = blk.n_cp[0] ?? 2;
      const nj = blk.n_cp[1] ?? 2;
      const p = blk.degrees[0] ?? 1;
      const q = blk.degrees[1] ?? 1;
      const raw = props.liveBlockCpCoords[blk.index - 1] ?? blk.cp_coords0;
      const cpFlat: [number, number][] = raw.map((pt) => [pt[0] ?? 0, pt[1] ?? 0]);
      const curves: [number, number][][] = sample2DBlockBoundaryCurves(
        cpFlat,
        [ni, nj],
        [p, q],
        24,
        blk.curve_type ?? "bspline"
      ).map((curve) => curve.map((pt) => [pt[0] ?? 0, pt[1] ?? 0] as [number, number]));
      return {
        blockName: blk.name,
        nCp: [ni, nj],
        cpFlat,
        curves,
        origin,
        axis,
        thetaMin,
        thetaMax
      };
    });
  }, [props.show2dFfdIn3d, blocks2d, app?.coordinate_system, app?.zones, props.liveBlockCpCoords]);

  const isCurvilinearParamSpace = useMemo(() => {
    if (!activeBlock || activeBlock.nesting_mode !== "param_space" || !activeBlock.parent) {
      return false;
    }
    const parentBlk = allBlocks.find((b) => b.name === activeBlock.parent);
    return Boolean(parentBlk && parentBlk.dim === 2);
  }, [activeBlock, allBlocks]);

  const handleExpandSelectionAlong = (axis: 0 | 1 | 2) => {
    if (!activeBlock) return;
    const ni = activeBlock.n_cp[0] ?? 1;
    const nj = activeBlock.n_cp[1] ?? 1;
    const nk = activeBlock.n_cp[2] ?? 1;
    const seed = selectedCpIndices.length > 0 ? selectedCpIndices : [selectedCpIdx];
    const expanded = new Set<number>();
    for (const idx1 of seed) {
      const idx0 = idx1 - 1;
      if (idx0 < 0 || idx0 >= ni * nj * nk) continue;
      const i0 = idx0 % ni;
      const j0 = Math.floor(idx0 / ni) % nj;
      const k0 = Math.floor(idx0 / (ni * nj));
      if (axis === 0) {
        for (let i = 0; i < ni; i += 1) expanded.add(i + ni * j0 + ni * nj * k0 + 1);
      } else if (axis === 1) {
        for (let j = 0; j < nj; j += 1) expanded.add(i0 + ni * j + ni * nj * k0 + 1);
      } else {
        for (let k = 0; k < nk; k += 1) expanded.add(i0 + ni * j0 + ni * nj * k + 1);
      }
    }
    if (expanded.size > 0) {
      props.onToolMode("gizmo");
      props.onSelectCpIndices(Array.from(expanded).sort((a, b) => a - b));
    }
  };

  const hasZones = Boolean(app && app.zones.length > 0);
  const [createOpen, setCreateOpen] = useState(false);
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
  const [newName, setNewName] = useState("");
  const [newNcp, setNewNcp] = useState<[number, number, number]>([3, 3, 3]);
  const [newDeg, setNewDeg] = useState<[number, number, number]>([2, 2, 2]);
  const [newParent, setNewParent] = useState("");
  const [newNesting, setNewNesting] = useState<"param_space" | "physical_additive">("param_space");
  const [newTargetZones, setNewTargetZones] = useState<string[]>([]);
  const [newTargetPatches, setNewTargetPatches] = useState<string[]>([]);
  const [newContainerOnly, setNewContainerOnly] = useState(false);

  // Active block editor state
  const [editNcp, setEditNcp] = useState<[number, number, number]>([2, 2, 2]);
  const [editDeg, setEditDeg] = useState<[number, number, number]>([1, 1, 1]);
  const [editClamp, setEditClamp] = useState<[[string, string], [string, string], [string, string]]>([
    ["0", "0"],
    ["0", "0"],
    ["0", "0"]
  ]);
  const [editParent, setEditParent] = useState("");
  const [editNesting, setEditNesting] = useState<"param_space" | "physical_additive">("param_space");
  const [editTargetZones, setEditTargetZones] = useState<string[]>([]);
  const [editTargetPatches, setEditTargetPatches] = useState<string[]>([]);
  const [editContainerOnly, setEditContainerOnly] = useState(false);

  // Selected baseline CP readout
  const selectedCpIdx =
    selectedCpIndices.length === 1
      ? selectedCpIndices[0]
      : props.selection.kind === "cp"
        ? props.selection.index
        : 1;
  const [cpDraft, setCpDraft] = useState<[string, string, string]>(["0", "0", "0"]);

  const flatPatchIndexMap = useMemo(() => {
    const map = new Map<string, number>();
    let idx = 0;
    for (const z of app?.zones ?? []) {
      for (const p of z.patches) {
        map.set(`${z.zone_index}:${p.name}`, idx);
        idx += 1;
      }
    }
    return map;
  }, [app?.zones]);

  useEffect(() => {
    if (blocks3d.length <= 1 && soloActiveFfd) {
      onToggleSoloActiveFfd(false);
    }
  }, [blocks3d.length, soloActiveFfd, onToggleSoloActiveFfd]);

  useEffect(() => {
    if (!activeBlock) return;
    setEditNcp([
      activeBlock.n_cp[0] ?? 2,
      activeBlock.n_cp[1] ?? 2,
      activeBlock.n_cp[2] ?? 2
    ]);
    setEditDeg([
      activeBlock.degrees[0] ?? 1,
      activeBlock.degrees[1] ?? 1,
      activeBlock.degrees[2] ?? 1
    ]);
    setEditClamp([
      [
        String(activeBlock.clamped_faces[0]?.[0] ?? 0),
        String(activeBlock.clamped_faces[0]?.[1] ?? 0)
      ],
      [
        String(activeBlock.clamped_faces[1]?.[0] ?? 0),
        String(activeBlock.clamped_faces[1]?.[1] ?? 0)
      ],
      [
        String(activeBlock.clamped_faces[2]?.[0] ?? 0),
        String(activeBlock.clamped_faces[2]?.[1] ?? 0)
      ]
    ]);
    setEditParent(activeBlock.parent ?? "");
    setEditNesting(
      activeBlock.nesting_mode === "physical_additive" ? "physical_additive" : "param_space"
    );
    setEditTargetZones(activeBlock.target_zones ?? []);
    setEditTargetPatches(activeBlock.target_patches ?? []);
    setEditContainerOnly(Boolean(activeBlock.container_only));
  }, [activeBlock]);

  useEffect(() => {
    const pt = activeBlock?.cp_coords0?.[selectedCpIdx - 1];
    if (!pt) return;
    setCpDraft([
      String(Number((pt[0] ?? 0).toFixed(5))),
      String(Number((pt[1] ?? 0).toFixed(5))),
      String(Number((pt[2] ?? 0).toFixed(5)))
    ]);
  }, [activeBlock, selectedCpIdx]);

  const targetPatchOptions = useMemo(() => {
    const zones = app?.zones ?? [];
    const multiZone = zones.length > 1;
    const opts: Array<{ value: string; label: string }> = [];
    for (const z of zones) {
      for (const p of z.patches) {
        if (p.role === "internal") continue;
        const val = multiZone ? `${z.name}:${p.name}` : p.name;
        opts.push({ value: val, label: val });
      }
    }
    return opts;
  }, [app?.zones]);

  const toggleItem = (list: string[], item: string, checked: boolean) =>
    checked ? (list.includes(item) ? list : [...list, item]) : list.filter((x) => x !== item);

  const handleCreate3DBlock = () => {
    const degs = newDeg.map((d, i) => Math.min(d, Math.min(newNcp[i] - 1, 3)));
    const payload = {
      action: "create_block",
      name: newName.trim(),
      kind: "box",
      dim: 3,
      n_cp: [...newNcp],
      degrees: degs,
      parent: newParent || "",
      nesting_mode: newParent ? newNesting : "root",
      container_only: newContainerOnly,
      target_zones: newContainerOnly ? [] : [...newTargetZones],
      target_patches: newContainerOnly ? [] : [...newTargetPatches]
    };
    confirmIfHighRes(newNcp, () => {
      props.onFfdAction(payload);
      setNewName("");
      setNewContainerOnly(false);
      setNewTargetZones([]);
      setNewTargetPatches([]);
      setCreateOpen(false);
    });
  };

  const handleUpdateBlock = () => {
    if (!activeBlock) return;
    const degs = editDeg.map((d, i) => Math.min(d, Math.min(editNcp[i] - 1, 3)));
    const parsedClamp = editClamp.map(([lo, hi]) => [
      clampInt(parseInt(lo, 10), 0, 5),
      clampInt(parseInt(hi, 10), 0, 5)
    ]);
    const payload = {
      action: "update_block",
      block_index: activeBlock.index,
      name: activeBlock.name,
      bmin: activeBlock.bmin,
      bmax: activeBlock.bmax,
      reset_box: false,
      n_cp: [...editNcp],
      degrees: degs,
      clamped_faces: parsedClamp,
      parent: editParent || "",
      nesting_mode: editParent ? editNesting : "root",
      container_only: editContainerOnly,
      target_zones: editContainerOnly ? [] : [...editTargetZones],
      target_patches: editContainerOnly ? [] : [...editTargetPatches]
    };
    confirmIfHighRes(editNcp, () => props.onFfdAction(payload));
  };

  const block3dOptions = useMemo(
    () => blocks3d.map((b) => ({ value: String(b.index), label: `${b.name} (${b.n_cp.join("×")})` })),
    [blocks3d]
  );

  const parentOptions = useMemo(
    () => [
      { value: "", label: "(Root)" },
      ...allBlocks.map((b) => ({
        value: b.name,
        label: b.dim === 2 ? `${b.name} (2D Meridional)` : b.name
      }))
    ],
    [allBlocks]
  );

  const editParentOptions = useMemo(
    () => [
      { value: "", label: "(Root)" },
      ...allBlocks
        .filter((b) => b.name !== activeBlock?.name)
        .map((b) => ({
          value: b.name,
          label: b.dim === 2 ? `${b.name} (2D Meridional)` : b.name
        }))
    ],
    [allBlocks, activeBlock?.name]
  );

  const rightSlot = (
    <div style={{ display: "flex", alignItems: "center", gap: 4 }}>
      <FfdHierarchyTree
        blocks={allBlocks}
        activeBlockIndex={activeBlock?.index ?? activeFfdBlockIndex}
        soloActiveFfd={soloActiveFfd}
        onSelectBlock={props.onSelectFfdBlock}
        onToggleSolo={onToggleSoloActiveFfd}
      />
      {blocks2d.length > 0 && (
        <Tooltip
          content="Toggle 2D Meridional FFD lattice preview in 3D viewport"
          relationship="label"
          positioning="below"
        >
          <ToggleButton
            size="small"
            appearance="subtle"
            checked={props.show2dFfdIn3d}
            onClick={() => props.onToggleShow2dFfdIn3d(!props.show2dFfdIn3d)}
          >
            2D FFD
          </ToggleButton>
        </Tooltip>
      )}
      {blocks3d.length > 0 && (
        <>
          <FluentDropdown
            ariaLabel="Active 3D FFD Block"
            style={{ width: 162 }}
            value={String(activeBlock?.index ?? "")}
            options={block3dOptions}
            onChange={(v) => props.onSelectFfdBlock(parseInt(v, 10) || blocks3d[0].index)}
          />
          {blocks3d.length > 1 && (
            <Tooltip
              content={soloActiveFfd ? "Show all FFD blocks" : "Solo active FFD block"}
              relationship="label"
              positioning="below"
            >
              <ToggleButton
                size="small"
                appearance="subtle"
                checked={soloActiveFfd}
                onClick={() => onToggleSoloActiveFfd(!soloActiveFfd)}
              >
                {soloActiveFfd ? "Solo Block" : `All (${blocks3d.length})`}
              </ToggleButton>
            </Tooltip>
          )}
        </>
      )}
    </div>
  );

  const nTotalCps = activeBlock?.cp_coords0.length ?? 0;

  return (
    <div className="editor-workspace">
      <ViewportCommandBar
        toolMode={props.toolMode}
        renderMode={props.renderMode}
        showMeasureTool={false}
        showGizmoTool={blocks3d.length > 0}
        showFfdToggle={blocks3d.length > 0}
        showFfd={props.showFfd}
        onToolMode={props.onToolMode}
        onRenderModeChange={props.onRenderModeChange}
        onToggleFfd={props.onToggleFfd}
        onFitView={props.onFitView}
        rightSlot={rightSlot}
      />

      <div className="editor-viewport-stage">
        <SceneView
          tabKey={props.tabId}
          theme={theme}
          surface={surface}
          liveCoords={props.liveCoords}
          obstacles={{}}
          refGeom={app?.ref_geom ?? []}
          ffd={app?.ffd ?? null}
          ffdBlocks={app?.ffd_blocks}
          activeFfdBlockIndex={activeBlock?.index ?? activeFfdBlockIndex}
          soloActiveFfd={soloActiveFfd}
          showBsplineOutline={true}
          cpCoords={props.liveCpCoords}
          liveBlockCpCoords={props.liveBlockCpCoords}
          selectedCpIndices={selectedCpIndices}
          boxSelectTarget="cp"
          gizmoTransformMode={gizmoTransformMode}
          selectionBoxMode={props.selectionBoxMode}
          show2dFfdIn3d={props.show2dFfdIn3d}
          ffd2dPreviews={ffd2dPreviews}
          cylindricalFrame={cylindricalFrame}
          isCurvilinearParamSpace={isCurvilinearParamSpace}
          layerEditMode={layerEditMode}
          onInsertLayer={(axis, spanIndex, t) => {
            if (!activeBlock) return;
            props.onFfdAction({
              action: "insert_layer",
              block_index: activeBlock.index,
              axis,
              span_index: spanIndex,
              t
            });
          }}
          onDeleteLayer={(axis, layerIndex) => {
            if (!activeBlock) return;
            props.onFfdAction({
              action: "delete_layer",
              block_index: activeBlock.index,
              axis,
              layer_index: layerIndex
            });
          }}
          onSelectCpIndices={props.onSelectCpIndices}
          onBaselineCpsBatchChange={props.onBaselineCpsBatchChange}
          sliceData={null}
          sliceEnabled={false}
          renderMode={props.renderMode}
          projectionMode={props.projectionMode}
          showGrid={props.showGrid}
          showAxes={props.showAxes}
          showFeatureEdges={props.showFeatureEdges}
          surfaceColorMode={surfaceColorMode}
          cameraFitKey={props.cameraFitKey}
          ffdEditMode="baseline"
          showFfd={props.showFfd}
          showObstacles={false}
          globalSurfaceMode={props.globalSurfaceMode}
          surfaceModes={props.surfaceModes}
          hiddenKeys={props.hiddenKeys}
          selectedPatches={[]}
          toolMode={props.toolMode}
          selection={props.selection}
          constraints={[]}
          anyViolated={false}
          initialCamera={props.initialCamera}
          onCameraChange={props.onCameraChange}
          onToolMode={props.onToolMode}
          onSelectCp={props.onSelectCp}
          onBaselineCpChange={props.onBaselineCpChange}
          onViewportContextMenu={props.onViewportContextMenu}
          lastPick={null}
          evalMs={props.evalMs}
          toastInfo={props.toastInfo}
        />

        <FloatingMicaRail railLabel="3D FFD Panels" width={340}>
          <FloatingMicaCard
            title="3D FFD Blocks"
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
                New 3D FFD
              </Button>
            }
          >
            {!hasZones ? (
              <div className="hint-text">Import a mesh first to create 3D FFD boxes.</div>
            ) : (
              <>
                {createOpen && (
                  <div className="mica-subform">
                    <div className="field-row">
                      <span className="field-label">Name</span>
                      <Input
                        size="small"
                        style={{ width: 156 }}
                        placeholder="Auto (e.g. ffd_1)"
                        value={newName}
                        onChange={(_, d) => setNewName(d.value)}
                      />
                    </div>
                    <div className="field-stack">
                      <span className="field-label">Control Points (i, j, k)</span>
                      <div className="vec3-grid">
                        {[0, 1, 2].map((ax) => (
                          <SpinButton
                            key={`n-ncp-${ax}`}
                            size="small"
                            min={2}
                            value={newNcp[ax]}
                            onChange={(_, d) => {
                              const next: [number, number, number] = [...newNcp];
                              next[ax] = clampInt(
                                d.value ?? parseInt(d.displayValue ?? "2", 10),
                                2,
                                999
                              );
                              setNewNcp(next);
                            }}
                          />
                        ))}
                      </div>
                    </div>
                    <div className="field-stack">
                      <span className="field-label">Degrees (i, j, k)</span>
                      <div className="vec3-grid">
                        {[0, 1, 2].map((ax) => (
                          <SpinButton
                            key={`n-deg-${ax}`}
                            size="small"
                            min={1}
                            max={Math.min(3, newNcp[ax] - 1)}
                            value={Math.min(newDeg[ax], Math.min(3, newNcp[ax] - 1))}
                            onChange={(_, d) => {
                              const next: [number, number, number] = [...newDeg];
                              next[ax] = clampInt(
                                d.value ?? parseInt(d.displayValue ?? "1", 10),
                                1,
                                3
                              );
                              setNewDeg(next);
                            }}
                          />
                        ))}
                      </div>
                    </div>
                    {allBlocks.length > 0 && (
                      <>
                        <div className="field-row">
                          <span className="field-label">Parent Block</span>
                          <FluentDropdown
                            ariaLabel="Parent Block"
                            style={{ width: 156 }}
                            value={newParent}
                            options={parentOptions}
                            onChange={setNewParent}
                          />
                        </div>
                        {newParent && (
                          <div className="field-row">
                            <span className="field-label">Coordinate Definition</span>
                            <FluentDropdown
                              ariaLabel="Coordinate Definition"
                              style={{ width: 156 }}
                              value={newNesting}
                              options={COORD_DEF_OPTIONS}
                              onChange={(v) =>
                                setNewNesting(v as "param_space" | "physical_additive")
                              }
                            />
                          </div>
                        )}
                      </>
                    )}
                    <div className="field-row" style={{ alignItems: "center", marginBottom: 2 }}>
                      <span className="field-label">Container Only</span>
                      <Switch
                        aria-label="New Block Container Only"
                        checked={newContainerOnly}
                        onChange={(_, d) => setNewContainerOnly(d.checked)}
                      />
                    </div>
                    {newContainerOnly && (
                      <div className="hint-text" style={{ marginTop: -2, marginBottom: 4 }}>
                        Drives child FFD blocks only; no direct mesh vertices bound.
                      </div>
                    )}
                    {(app?.zones.length ?? 0) > 1 && (
                      <div className="field-stack" style={{ opacity: newContainerOnly ? 0.45 : 1 }}>
                        <span className="field-label">Target Zones (empty = all)</span>
                        <div className="bounds-check-list" style={{ maxHeight: 72 }}>
                          {(app?.zones ?? []).map((z) => (
                            <Checkbox
                              key={`ntz-${z.zone_index}`}
                              size="medium"
                              label={z.name}
                              disabled={newContainerOnly}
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
                    {targetPatchOptions.length > 0 && (
                      <div className="field-stack" style={{ opacity: newContainerOnly ? 0.45 : 1 }}>
                        <span className="field-label">Target Patches (empty = auto)</span>
                        <div className="bounds-check-list" style={{ maxHeight: 112 }}>
                          {targetPatchOptions.map((opt) => (
                            <Checkbox
                              key={`ntp-${opt.value}`}
                              size="medium"
                              label={opt.label}
                              disabled={newContainerOnly}
                              checked={newTargetPatches.includes(opt.value)}
                              onChange={(_, d) =>
                                setNewTargetPatches((prev) =>
                                  toggleItem(prev, opt.value, Boolean(d.checked))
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
                        onClick={handleCreate3DBlock}
                      >
                        Create 3D Box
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

                {blocks3d.length === 0 ? (
                  <div className="hint-text">
                    No 3D FFD blocks yet. Click New 3D FFD above to create one.
                  </div>
                ) : (
                  <>
                    <div style={{ display: "flex", flexDirection: "column", gap: 3, marginBottom: 8 }}>
                      {blocks3d.map((b) => {
                        const isAct = b.index === activeBlock?.index;
                        const nestLabel =
                          b.nesting_mode === "param_space"
                            ? "Parametric"
                            : b.nesting_mode === "physical_additive"
                              ? "Additive"
                              : "Root";
                        return (
                          <div
                            key={b.index}
                            className={`tree-row ${isAct ? "selected" : ""}`}
                            style={{ paddingLeft: 6 }}
                            onClick={() => props.onSelectFfdBlock(b.index)}
                          >
                            <span className="tree-label">
                              <span className="tree-label-text" style={{ fontWeight: isAct ? 600 : 400 }}>
                                {b.name}
                              </span>
                            </span>
                            <span className="tree-actions">
                              {b.container_only && (
                                <span className="role-pill" style={{ color: "var(--accent)" }}>
                                  Container
                                </span>
                              )}
                              <span className="role-pill">{nestLabel}</span>
                              <span className="hint-text tabular-num">{b.n_cp.join("×")}</span>
                              <button
                                type="button"
                                className="vis-btn"
                                title={`Delete ${b.name}`}
                                onClick={(e) => {
                                  e.stopPropagation();
                                  props.onFfdAction({ action: "delete_block", block_index: b.index });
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
                        <div className="field-stack">
                          <span className="field-label">Control Points (i, j, k)</span>
                          <div className="vec3-grid">
                            {[0, 1, 2].map((ax) => (
                              <SpinButton
                                key={`e-ncp-${ax}`}
                                size="small"
                                min={2}
                                value={editNcp[ax]}
                                onChange={(_, d) => {
                                  const next: [number, number, number] = [...editNcp];
                                  next[ax] = clampInt(
                                    d.value ?? parseInt(d.displayValue ?? "2", 10),
                                    2,
                                    999
                                  );
                                  setEditNcp(next);
                                }}
                              />
                            ))}
                          </div>
                        </div>

                        <div className="field-stack">
                          <span className="field-label">Degrees (i, j, k)</span>
                          <div className="vec3-grid">
                            {[0, 1, 2].map((ax) => (
                              <SpinButton
                                key={`e-deg-${ax}`}
                                size="small"
                                min={1}
                                max={Math.min(3, editNcp[ax] - 1)}
                                value={Math.min(editDeg[ax], Math.min(3, editNcp[ax] - 1))}
                                onChange={(_, d) => {
                                  const next: [number, number, number] = [...editDeg];
                                  next[ax] = clampInt(
                                    d.value ?? parseInt(d.displayValue ?? "1", 10),
                                    1,
                                    3
                                  );
                                  setEditDeg(next);
                                }}
                              />
                            ))}
                          </div>
                        </div>

                        <div className="field-stack">
                          <span className="field-label">Clamped Faces (- / + per axis)</span>
                          {(["i", "j", "k"] as const).map((label, ax) => (
                            <div key={label} className="field-row" style={{ marginBottom: 3 }}>
                              <span className="field-label">Axis {label}</span>
                              <div className="path-row" style={{ width: 132 }}>
                                <input
                                  className="cad-input"
                                  type="number"
                                  min={0}
                                  max={5}
                                  value={editClamp[ax][0]}
                                  onChange={(e) => {
                                    const next: [[string, string], [string, string], [string, string]] = [
                                      [...editClamp[0]] as [string, string],
                                      [...editClamp[1]] as [string, string],
                                      [...editClamp[2]] as [string, string]
                                    ];
                                    next[ax][0] = e.target.value;
                                    setEditClamp(next);
                                  }}
                                />
                                <input
                                  className="cad-input"
                                  type="number"
                                  min={0}
                                  max={5}
                                  value={editClamp[ax][1]}
                                  onChange={(e) => {
                                    const next: [[string, string], [string, string], [string, string]] = [
                                      [...editClamp[0]] as [string, string],
                                      [...editClamp[1]] as [string, string],
                                      [...editClamp[2]] as [string, string]
                                    ];
                                    next[ax][1] = e.target.value;
                                    setEditClamp(next);
                                  }}
                                />
                              </div>
                            </div>
                          ))}
                        </div>

                        <div className="field-row">
                          <span className="field-label">Parent Block</span>
                          <FluentDropdown
                            ariaLabel="Parent Block"
                            style={{ width: 156 }}
                            value={editParent}
                            options={editParentOptions}
                            onChange={setEditParent}
                          />
                        </div>

                        {editParent && (
                          <div className="field-stack" style={{ marginBottom: 4 }}>
                            <div className="field-row" style={{ marginBottom: 2 }}>
                              <span className="field-label">Coordinate Definition</span>
                              <FluentDropdown
                                ariaLabel="Coordinate Definition"
                                style={{ width: 156 }}
                                value={editNesting}
                                options={COORD_DEF_OPTIONS}
                                onChange={(v) =>
                                  setEditNesting(v as "param_space" | "physical_additive")
                                }
                              />
                            </div>
                            {activeBlock.nesting_mode !== editNesting && (
                              <span className="hint-text">
                                Click Re-initialize to refit the lattice to the new coordinate frame.
                              </span>
                            )}
                          </div>
                        )}

                        <div className="field-row" style={{ alignItems: "center", marginBottom: 2 }}>
                          <span className="field-label">Container Only</span>
                          <Switch
                            aria-label="Edit Block Container Only"
                            checked={editContainerOnly}
                            onChange={(_, d) => setEditContainerOnly(d.checked)}
                          />
                        </div>
                        {editContainerOnly && (
                          <div className="hint-text" style={{ marginTop: -2, marginBottom: 4 }}>
                            Drives child FFD blocks only; no direct mesh vertices bound.
                          </div>
                        )}

                        {(app?.zones.length ?? 0) > 1 && (
                          <div
                            className="field-stack"
                            style={{ opacity: editContainerOnly ? 0.45 : 1 }}
                          >
                            <span className="field-label">Target Zones (empty = all)</span>
                            <div className="bounds-check-list" style={{ maxHeight: 72 }}>
                              {(app?.zones ?? []).map((z) => (
                                <Checkbox
                                  key={`etz-${z.zone_index}`}
                                  size="medium"
                                  label={z.name}
                                  disabled={editContainerOnly}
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

                        {targetPatchOptions.length > 0 && (
                          <div
                            className="field-stack"
                            style={{ opacity: editContainerOnly ? 0.45 : 1 }}
                          >
                            <span className="field-label">Target Patches (empty = auto)</span>
                            <div className="bounds-check-list" style={{ maxHeight: 112 }}>
                              {targetPatchOptions.map((opt) => (
                                <Checkbox
                                  key={`etp-${opt.value}`}
                                  size="medium"
                                  label={opt.label}
                                  disabled={editContainerOnly}
                                  checked={editTargetPatches.includes(opt.value)}
                                  onChange={(_, d) =>
                                    setEditTargetPatches((prev) =>
                                      toggleItem(prev, opt.value, Boolean(d.checked))
                                    )
                                  }
                                />
                              ))}
                            </div>
                          </div>
                        )}

                        <div className="field-row" style={{ marginTop: 6, marginBottom: 4, gap: 4 }}>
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
                            disabled={busy || editNcp.every((n) => n < 3)}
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
                              ? "Hover any lattice edge to preview a new slice, then click to insert. Press Esc or × to exit."
                              : "Hover a layer slice or control point to highlight in red, then click to delete. Press Esc or × to exit."}
                          </div>
                        )}
                        <div className="field-row" style={{ marginTop: 4, marginBottom: 0, gap: 4 }}>
                          <Button
                            size="small"
                            appearance="primary"
                            className="fluent-cta-btn"
                            style={{ flex: 1 }}
                            icon={busy ? <Spinner size="tiny" /> : undefined}
                            disabled={busy}
                            onClick={handleUpdateBlock}
                          >
                            Update Block
                          </Button>
                          <Tooltip
                            content="Re-initialize control lattice to fit current targets and coordinate definition"
                            relationship="label"
                          >
                            <Button
                              size="small"
                              appearance="secondary"
                              disabled={busy}
                              onClick={() => {
                                const degs = editDeg.map((d, i) =>
                                  Math.min(d, Math.min(editNcp[i] - 1, 3))
                                );
                                const parsedClamp = editClamp.map(([lo, hi]) => [
                                  clampInt(parseInt(lo, 10), 0, 5),
                                  clampInt(parseInt(hi, 10), 0, 5)
                                ]);
                                const payload = {
                                  action: "reinit_block",
                                  block_index: activeBlock.index,
                                  n_cp: [...editNcp],
                                  degrees: degs,
                                  clamped_faces: parsedClamp,
                                  parent: editParent || "",
                                  nesting_mode: editParent ? editNesting : "root",
                                  target_zones: [...editTargetZones],
                                  target_patches: [...editTargetPatches]
                                };
                                confirmIfHighRes(editNcp, () => props.onFfdAction(payload));
                              }}
                            >
                              Re-init
                            </Button>
                          </Tooltip>
                          <Tooltip content="Reset all CP deformations" relationship="label">
                            <Button
                              size="small"
                              appearance="subtle"
                              icon={<ArrowResetRegular fontSize={16} />}
                              disabled={busy}
                              onClick={props.onResetCps}
                            />
                          </Tooltip>
                        </div>
                      </>
                    )}
                  </>
                )}
              </>
            )}
          </FloatingMicaCard>

          {activeBlock && (
            <FloatingMicaCard title="Control Point Transform" defaultOpen={true}>
              <div
                style={{
                  display: "flex",
                  alignItems: "center",
                  justifyContent: "space-between",
                  gap: 6,
                  marginBottom: 8
                }}
              >
                <span
                  style={{
                    fontSize: 11,
                    fontWeight: 600,
                    padding: "2px 8px",
                    borderRadius: 999,
                    background:
                      selectedCpIndices.length === 0
                        ? "rgba(100,116,139,0.14)"
                        : "rgba(249,115,22,0.14)",
                    color:
                      selectedCpIndices.length === 0
                        ? "var(--colorNeutralForeground2)"
                        : "#ea580c"
                  }}
                >
                  {selectedCpIndices.length === 0
                    ? "No CP selected"
                    : selectedCpIndices.length === 1
                      ? `CP #${selectedCpIndices[0]}`
                      : `${selectedCpIndices.length} CPs selected`}
                </span>
                <div style={{ display: "inline-flex", gap: 4 }}>
                  <Button
                    size="small"
                    appearance="subtle"
                    disabled={nTotalCps === 0}
                    onClick={() => {
                      props.onToolMode("gizmo");
                      props.onSelectCpIndices(Array.from({ length: nTotalCps }, (_, i) => i + 1));
                    }}
                  >
                    All
                  </Button>
                  {selectedCpIndices.length > 0 && (
                    <Button
                      size="small"
                      appearance="subtle"
                      onClick={() => props.onSelectCpIndices([])}
                    >
                      Clear
                    </Button>
                  )}
                </div>
              </div>

              <div className="field-row" style={{ marginBottom: 6 }}>
                <span className="field-label">Expand Line</span>
                <div
                  style={{
                    display: "inline-flex",
                    borderRadius: 6,
                    border: "1px solid var(--colorNeutralStroke2)",
                    overflow: "hidden"
                  }}
                >
                  {(["i", "j", "k"] as const).map((lbl, ax) => (
                    <Tooltip
                      key={lbl}
                      content={`Select entire ${lbl}-line(s) containing selected CPs`}
                      relationship="label"
                    >
                      <Button
                        size="small"
                        appearance="subtle"
                        style={{ minWidth: 32, borderRadius: 0 }}
                        disabled={nTotalCps === 0 || selectedCpIndices.length === 0}
                        onClick={() => handleExpandSelectionAlong(ax as 0 | 1 | 2)}
                      >
                        {lbl}
                      </Button>
                    </Tooltip>
                  ))}
                </div>
              </div>

              <div className="field-row" style={{ marginBottom: 8 }}>
                <span className="field-label">Scale Box Frame</span>
                <div
                  style={{
                    display: "inline-flex",
                    borderRadius: 6,
                    border: "1px solid var(--colorNeutralStroke2)",
                    overflow: "hidden"
                  }}
                >
                  <ToggleButton
                    size="small"
                    appearance="subtle"
                    style={{ borderRadius: 0 }}
                    checked={props.selectionBoxMode === "aabb"}
                    onClick={() => props.onSelectionBoxModeChange("aabb")}
                  >
                    World
                  </ToggleButton>
                  <ToggleButton
                    size="small"
                    appearance="subtle"
                    style={{ borderRadius: 0 }}
                    checked={props.selectionBoxMode === "local"}
                    onClick={() => props.onSelectionBoxModeChange("local")}
                  >
                    Local
                  </ToggleButton>
                </div>
              </div>

              {selectedCpIndices.length === 0 ? (
                <div className="hint-text">
                  Click any control point sphere to move it, or Shift+Click / drag-box select
                  multiple CPs to rotate and scale together.
                </div>
              ) : selectedCpIndices.length === 1 ? (
                <>
                  <div className="vec3-grid" style={{ marginBottom: 6 }}>
                    {(["X", "Y", "Z"] as const).map((ax, i) => (
                      <div key={ax} className="vec3-cell">
                        <span className="vec3-axis">{ax}</span>
                        <input
                          className="cad-input"
                          type="number"
                          step="0.01"
                          value={cpDraft[i]}
                          onChange={(e) => {
                            const next: [string, string, string] = [...cpDraft];
                            next[i] = e.target.value;
                            setCpDraft(next);
                          }}
                        />
                      </div>
                    ))}
                  </div>
                  <Button
                    size="small"
                    appearance="secondary"
                    style={{ width: "100%" }}
                    disabled={busy}
                    onClick={() =>
                      props.onBaselineCpChange(selectedCpIndices[0], [
                        numVal(cpDraft[0], 0),
                        numVal(cpDraft[1], 0),
                        numVal(cpDraft[2], 0)
                      ])
                    }
                  >
                    Apply Position (P0)
                  </Button>
                </>
              ) : (
                <div className="hint-text">
                  Use the 3D move arrows, full-circle rotate rings, or cyan/orange scale-box
                  handles directly in the viewport. Click empty space to deselect.
                </div>
              )}
            </FloatingMicaCard>
          )}

          {hasZones && app && (
            <FloatingMicaCard title="Patches (Visibility)" defaultOpen={false}>
              <div className="mica-scroll-list mica-scroll-fade">
                {app.zones.map((z) => (
                  <div key={`p3d-${z.zone_index}`} style={{ marginBottom: 6 }}>
                    {app.zones.length > 1 && (
                      <div className="insp-subtitle" style={{ marginTop: 2 }}>
                        {z.name}
                      </div>
                    )}
                    {z.patches.map((p) => {
                      const visKey = `patch:${z.zone_index}:${p.name}`;
                      const vis = getPatchVisibility(
                        props.globalSurfaceMode,
                        props.surfaceModes,
                        z.zone_index,
                        p.name,
                        props.hiddenKeys
                      );
                      const flatIdx = flatPatchIndexMap.get(`${z.zone_index}:${p.name}`) ?? 0;
                      const swatchColor =
                        surfaceColorMode === "patch"
                          ? getPatchColorCss(flatIdx, theme)
                          : getRoleSwatchColor(p.role, theme);
                      const disp = formatPatchDisplayName(z.name, p.name, app.zones);
                      const roleLabel = ROLE_BADGE_LABELS[p.role] ?? p.role;
                      return (
                        <div key={visKey} className="role-assign-row">
                          <span className="tree-label">
                            <button
                              type="button"
                              className={`vis-btn mode-${vis}`}
                              title={`Visibility: ${vis}`}
                              onClick={() => props.onSetSurfaceMode(visKey, nextVis(vis))}
                            >
                              {vis === "solid" ? (
                                <Eye16Regular />
                              ) : vis === "ghost" ? (
                                <span>◐</span>
                              ) : (
                                <EyeOff16Regular />
                              )}
                            </button>
                            <span className="role-swatch" style={{ background: swatchColor }} />
                            <span className="tree-label-text" title={p.name}>
                              {disp.zoneTag && (
                                <span className="zone-tag-muted">{disp.zoneTag} </span>
                              )}
                              {disp.name}
                            </span>
                          </span>
                          <Tooltip
                            content={
                              p.role === "periodic"
                                ? "Periodic pairs are configured in Periodic Interfaces"
                                : "Assign deformation Boundary Roles in Deform Mesh"
                            }
                            relationship="label"
                          >
                            <span className="role-pill">{roleLabel}</span>
                          </Tooltip>
                        </div>
                      );
                    })}
                  </div>
                ))}
              </div>
              <div className="hint-text" style={{ marginTop: 4 }}>
                Assign deformation Boundary Roles in Deform Mesh (periodic pairs in Periodic Interfaces).
              </div>
            </FloatingMicaCard>
          )}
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
                ? `This FFD block uses (${highResConfirm.nCp.join(" × ")}) = ${highResConfirm.nCp.reduce((a, b) => a * b, 1)} control points (exceeds 20 on at least one axis). Large lattices can slow down embedding, rendering, and optimization. Continue?`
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
