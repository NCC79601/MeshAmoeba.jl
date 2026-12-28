import { useEffect, useMemo, useRef, useState } from "react";
import {
  Button,
  Input,
  Menu,
  MenuDivider,
  MenuItem,
  MenuList,
  MenuPopover,
  MenuTrigger,
  Slider,
  Spinner,
  Switch,
  ToggleButton,
  Tooltip
} from "@fluentui/react-components";
import {
  Add16Regular,
  ArrowExport16Regular,
  ArrowResetRegular,
  ChevronDown12Regular,
  Eye16Regular,
  FolderOpen16Regular,
  Pause16Filled,
  Play16Filled,
  Save16Regular
} from "@fluentui/react-icons";
import { api } from "../../api/client";
import type {
  AppStatePayload,
  ConstraintTelemetry,
  Ffd2dPreviewData,
  FfdEditMode,
  FlowpathResponse,
  Mag2SurfaceBundle,
  Mag3ObstacleMesh,
  NegativeCellsPayload,
  PeriodicGhostPreview,
  PickedSurfaceHit,
  PostSmoothingStats,
  ProjectionMode,
  SelectedPatchRef,
  SelectionItem,
  SliceSettings,
  SurfaceColorMode,
  SurfaceRenderMode,
  TabCameraState,
  ThemeMode,
  ToolMode,
  Vec3,
  ViewportContextTarget,
  VisibilityMode
} from "../../api/types";
import { derivePreviewSyncStatus, formatPatchDisplayName } from "../../state/store";
import { getRoleSwatchColor } from "../../theme/cadTheme";
import { computeMeshMidPitchDeg, sample2DBlockBoundaryCurves } from "../../viewport/bsplineEval";
import { getPatchColorCss, SceneView } from "../../viewport/SceneView";
import { ConfigSectionEditor, normalizePostSmoothing } from "../ConfigSectionEditor";
import { ConstraintEditor } from "../ConstraintEditor";
import { DesignVarEditor } from "../DesignVarEditor";
import { FfdHierarchyTree } from "../FfdHierarchyTree";
import { FloatingMicaCard, FloatingMicaRail, FluentDropdown } from "../FloatingMicaCard";
import { MeridionalPlaneBar } from "./MeridionalPlaneBar";
import { ViewportCommandBar } from "./ViewportCommandBar";

export interface DeformMeshEditorProps {
  tabId: string;
  theme: ThemeMode;
  app: AppStatePayload | null;
  surface: Mag2SurfaceBundle | null;
  liveCoords: Record<number, Float32Array>;
  obstacles: Record<number, Mag3ObstacleMesh>;
  liveCpCoords: Vec3[];
  liveBlockCpCoords: number[][][];
  liveConstraints: ConstraintTelemetry[];
  anyViolated: boolean;
  constraintsStale: boolean;
  liveConstraintsEnabled: boolean;
  alpha: number[];
  unitMode: "dimensionless" | "dimensional";
  renderMode: SurfaceRenderMode;
  projectionMode: ProjectionMode;
  showGrid: boolean;
  showAxes: boolean;
  showFeatureEdges?: boolean;
  meridionalSliceThetaDeg?: number;
  onMeridionalSliceThetaChange?: (thetaDeg: number) => void;
  surfaceColorMode: SurfaceColorMode;
  toolMode: ToolMode;
  ffdEditMode: FfdEditMode;
  activeFfdBlockIndex: number;
  selectedCpIndices: number[];
  selectionBoxMode: "aabb" | "local";
  show2dFfdIn3d: boolean;
  soloActiveFfd: boolean;
  showFfd: boolean;
  showObstacles: boolean;
  negativeCells: NegativeCellsPayload | null;
  showNegativeCells: boolean;
  maxNegativeCells: number;
  slice: SliceSettings;
  cameraFitKey: number;
  initialCamera?: TabCameraState;
  globalSurfaceMode: VisibilityMode;
  surfaceModes: Record<string, VisibilityMode>;
  hiddenKeys: Record<string, boolean>;
  selectedPatches: SelectedPatchRef[];
  selection: SelectionItem;
  lastPick: PickedSurfaceHit | null;
  evalMs: number;
  toastInfo: string | null;
  busy?: boolean;
  deformRevision?: number;
  solvedVolumeRevision?: number | null;
  lastVolumeStats?: PostSmoothingStats | null;
  onToolMode: (m: ToolMode) => void;
  onRenderModeChange: (mode: SurfaceRenderMode) => void;
  onToggleFfd: () => void;
  onToggleSlice: () => void;
  onCameraChange: (cam: TabCameraState) => void;
  onFitView: () => void;
  onSelectFfdBlock: (index: number) => void;
  onToggleSoloActiveFfd: (solo: boolean) => void;
  onCreateDefaultFfd: () => void;
  onSelectCp: (idx: number) => void;
  onSelectCpIndices: (idxs: number[]) => void;
  onCpDelta: (idx: number, delta: Vec3) => void;
  onCpDragEnd: (idx: number, delta: Vec3) => void;
  onCpsBatchDelta: (updates: Array<{ cp_index: number; delta: Vec3 }>) => void;
  onCpsBatchDragEnd: (updates: Array<{ cp_index: number; delta: Vec3 }>) => void;
  onCp2dDelta: (blockIndex: number, cpIndex: number, delta: [number, number]) => void;
  onCp2dDragEnd: (blockIndex: number, cpIndex: number, delta: [number, number]) => void;
  onCps2dBatchDragEnd?: (blockIndex: number, updates: Array<{ cp_index: number; delta: [number, number] }>) => void;
  onBaselineCpChange: (idx: number, pos: Vec3) => void;
  onTogglePreviewIdwarp: (enabled: boolean) => void;
  onToggleShowNegativeCells: (show: boolean) => void;
  onMaxNegativeCellsChange: (maxCells: number) => void;
  onViewportContextMenu: (target: ViewportContextTarget, x: number, y: number) => void;
  onPickHit: (hit: PickedSurfaceHit) => void;
  onClearPick: () => void;
  onUnitMode: (m: "dimensionless" | "dimensional") => void;
  onAlphaChange: (nextAlpha: number[]) => void;
  onAlphaCommit: (nextAlpha: number[]) => void;
  onResetAlpha: () => void;
  onDvAction: (body: Record<string, unknown>) => Promise<boolean>;
  onConstraintAction: (body: Record<string, unknown>) => Promise<boolean>;
  onPatchAction: (body: {
    zone_index: number;
    action: "set_role" | "rename_alias" | "batch_alias_prefix" | "merge_patches" | "split_patch";
    patch_names: string[];
    role?: string;
    partner?: string;
    new_name?: string;
    prefix?: string;
  }) => Promise<boolean>;
  onToggleLiveConstraints: (enabled: boolean) => void;
  onEvaluateConstraints: () => void;
  onPreviewScale?: (scale: number) => void;
  onPreviewScaleAsync?: (scale: number) => Promise<void>;
  onSelect: (sel: SelectionItem) => void;
  onUpdateConfigSection: (body: {
    section:
      | "metadata"
      | "coordinate_system"
      | "periodicity"
      | "symmetry_planes"
      | "idwarp"
      | "output";
    zone_index?: number;
    data: Record<string, unknown>;
  }) => void;
  onRunVolume: () => void;
  onSliceChange: (patch: Partial<SliceSettings>) => void;
  onFetchSlice: () => void;
  onOpenStress: () => void;
  onSaveConfig: () => void;
  onSaveConfigAs?: () => void;
  onSaveState?: () => void;
  onLoadState?: () => void;
  onExport: () => void;
}

const ASSIGNABLE_ROLE_OPTIONS = [
  { value: "moving", label: "Deforming" },
  { value: "fixed", label: "Fixed" },
  { value: "free", label: "Volume-Follow" },
  { value: "symmetry", label: "Symmetry" },
  { value: "internal", label: "Internal (Ignored)" }
];

const SLICE_AXIS_OPTIONS = [
  { value: "x", label: "X" },
  { value: "y", label: "Y" },
  { value: "z", label: "Z" }
];

function formatVol(v: number): string {
  if (!Number.isFinite(v)) return "NaN";
  if (Math.abs(v) < 1e-2 && v !== 0) return v.toExponential(2);
  return v.toFixed(4);
}

export function buildDeformGhostPreviews(
  app: AppStatePayload | null | undefined,
  showPeriodicGhost: boolean
): PeriodicGhostPreview[] | null {
  if (!showPeriodicGhost || !app) return null;
  const cs = app.coordinate_system;
  const items: PeriodicGhostPreview[] = [];
  for (const zone of app.zones ?? []) {
    const per = zone.periodicity;
    if (!per || per.type === "none") continue;
    items.push({
      enabled: true,
      zoneIndex: zone.zone_index,
      type: per.type,
      n_blades: per.type === "rotational" ? Math.max(2, per.n_blades ?? 2) : undefined,
      origin: cs?.origin ?? [0, 0, 0],
      axis: cs?.axis ?? [0, 0, 1],
      pitch_vector: per.type === "translational" ? (per.pitch_vector ?? [0, 1, 0]) : undefined
    });
  }
  return items.length > 0 ? items : null;
}

export function DeformMeshEditor(props: DeformMeshEditorProps) {
  const {
    app,
    surface,
    slice,
    surfaceColorMode,
    theme,
    busy,
    onToggleSoloActiveFfd,
    soloActiveFfd
  } = props;
  const [selectedRolePatch, setSelectedRolePatch] = useState<{
    zoneIndex: number;
    patchName: string;
  } | null>(null);
  const [slicePosDraft, setSlicePosDraft] = useState<string>(String(slice.position));
  const [maxNegDraft, setMaxNegDraft] = useState<string>(String(props.maxNegativeCells));
  const [showPeriodicGhost, setShowPeriodicGhost] = useState(false);
  const [runningVolume, setRunningVolume] = useState(false);
  const [flowpath, setFlowpath] = useState<FlowpathResponse | null>(null);
  const [alignMeridionalTrigger, setAlignMeridionalTrigger] = useState(0);
  const [animTotalFrames, setAnimTotalFrames] = useState("24");
  const totalAnimFrames = Math.max(2, Math.min(240, parseInt(animTotalFrames, 10) || 24));
  const [animFrame, setAnimFrame] = useState(24);
  const [animPlaying, setAnimPlaying] = useState(false);
  const [animMode, setAnimMode] = useState<"loop" | "pingpong">("pingpong");
  const [animTargetFps, setAnimTargetFps] = useState("15");
  const animDirRef = useRef<1 | -1>(1);
  const animFrameRef = useRef(24);
  animFrameRef.current = animFrame;
  const lastCommittedFrameRef = useRef<number>(24);
  const previewScaledRef = useRef(false);
  const onPreviewScaleRef = useRef(props.onPreviewScale);
  onPreviewScaleRef.current = props.onPreviewScale;
  const onPreviewScaleAsyncRef = useRef(props.onPreviewScaleAsync);
  onPreviewScaleAsyncRef.current = props.onPreviewScaleAsync;
  const roleRowRefs = useRef<Record<string, HTMLDivElement | null>>({});
  const postSmoothing = normalizePostSmoothing(app?.idwarp?.post_smoothing);
  const previewSyncStatus = derivePreviewSyncStatus({
    postSmoothingEnabled: postSmoothing.enabled,
    volumeStale: Boolean(app?.volume_stale),
    hasSolvedQuality: Boolean(app?.last_quality && app.last_quality.length > 0),
    deformRevision: props.deformRevision ?? 0,
    solvedVolumeRevision: props.solvedVolumeRevision ?? null,
    previewIdwarp: app?.preview_idwarp ?? true
  });
  const volStats = props.lastVolumeStats ?? null;
  const volStatsTooltip = volStats
    ? [
        volStats.converged ? "Converged" : "Not converged",
        volStats.solve_time_s !== undefined ? `${volStats.solve_time_s.toFixed(2)}s` : null,
        `grel ${volStats.grel.toExponential(1)}`,
        `${volStats.newton_iters} newt / ${volStats.cg_iters} cg`
      ]
        .filter(Boolean)
        .join(" · ")
    : `Solved volume and endwalls match current geometry (target SJ ${postSmoothing.target_scaled_jacobian})`;

  useEffect(() => {
    setAnimFrame((prev) => Math.max(0, Math.min(totalAnimFrames, prev)));
  }, [totalAnimFrames]);

  useEffect(() => {
    if (!animPlaying) return;
    let cancelled = false;
    let sleepTimer: number | null = null;
    const targetFps = Math.max(1, Math.min(60, parseFloat(animTargetFps) || 15));
    const targetMs = 1000 / targetFps;

    const runLoop = async () => {
      let cur = animFrameRef.current;
      while (!cancelled) {
        const frameStart = performance.now();
        let next = cur;
        if (animMode === "loop") {
          next = cur + 1;
          if (next > totalAnimFrames) next = 0;
        } else {
          next = cur + animDirRef.current;
          if (next >= totalAnimFrames) {
            next = totalAnimFrames;
            animDirRef.current = -1;
          } else if (next <= 0) {
            next = 0;
            animDirRef.current = 1;
          }
        }
        cur = next;
        animFrameRef.current = next;
        lastCommittedFrameRef.current = next;
        setAnimFrame(next);
        const scale = totalAnimFrames > 0 ? next / totalAnimFrames : 1;
        previewScaledRef.current = scale < 1;
        if (onPreviewScaleAsyncRef.current) {
          await onPreviewScaleAsyncRef.current(scale);
        } else {
          onPreviewScaleRef.current?.(scale);
        }
        if (cancelled) break;
        await new Promise<void>((resolve) => window.requestAnimationFrame(() => resolve()));
        if (cancelled) break;
        const elapsed = performance.now() - frameStart;
        const waitMs = targetMs - elapsed;
        if (waitMs > 1) {
          await new Promise<void>((resolve) => {
            sleepTimer = window.setTimeout(() => {
              sleepTimer = null;
              resolve();
            }, waitMs);
          });
        }
      }
    };

    void runLoop();
    return () => {
      cancelled = true;
      if (sleepTimer !== null) {
        window.clearTimeout(sleepTimer);
        sleepTimer = null;
      }
    };
  }, [animPlaying, animMode, totalAnimFrames, animTargetFps]);

  useEffect(() => {
    return () => {
      if (previewScaledRef.current) {
        previewScaledRef.current = false;
        onPreviewScaleRef.current?.(1.0);
      }
    };
  }, []);

  useEffect(() => {
    if (!busy) setRunningVolume(false);
  }, [busy]);

  useEffect(() => {
    setMaxNegDraft(String(props.maxNegativeCells));
  }, [props.maxNegativeCells]);

  const isRunningVolume = runningVolume && Boolean(busy);
  const ffdBlocks = app?.ffd_blocks ?? [];
  const has2dBlocks = useMemo(() => ffdBlocks.some((b) => b.dim === 2), [ffdBlocks]);
  const nodeId = props.tabId.startsWith("node:") ? props.tabId.slice(5) : undefined;
  const activeBlock = useMemo(
    () => ffdBlocks.find((b) => b.index === props.activeFfdBlockIndex) ?? ffdBlocks[0] ?? null,
    [ffdBlocks, props.activeFfdBlockIndex]
  );
  const cylindricalFrame = useMemo(() => {
    const cs = app?.coordinate_system;
    if (!cs || cs.type !== "cylindrical") return null;
    return { origin: cs.origin, axis: cs.axis };
  }, [app?.coordinate_system]);
  const midPitchDeg = useMemo(() => {
    if (!has2dBlocks) return null;
    return computeMeshMidPitchDeg(
      surface?.zones,
      cylindricalFrame?.origin ?? [0, 0, 0],
      cylindricalFrame?.axis ?? [0, 0, 1]
    );
  }, [has2dBlocks, surface?.zones, cylindricalFrame]);
  useEffect(() => {
    if (!app || app.zones.length === 0 || !has2dBlocks) return;
    void api
      .fetchFlowpath({ zone_index: 0, node_id: nodeId })
      .then((res) => setFlowpath(res))
      .catch(() => undefined);
  }, [app?.zones.length, has2dBlocks, nodeId]);
  const isCurvilinearParamSpace = Boolean(
    activeBlock && activeBlock.parent && activeBlock.nesting_mode === "param_space"
  );
  const ffd2dPreviews = useMemo<Ffd2dPreviewData[]>(() => {
    const b2d = ffdBlocks.filter((b) => b.dim === 2);
    if (b2d.length === 0) return [];
    const origin: Vec3 = cylindricalFrame?.origin ?? [0, 0, 0];
    const axis: Vec3 = cylindricalFrame?.axis ?? [0, 0, 1];
    return b2d.map((b) => {
      const live = props.liveBlockCpCoords[b.index - 1];
      const src = live && live.length === b.cp_coords0.length ? live : b.cp_coords;
      const cpFlat = src.map((p) => [p[0] ?? 0, p[1] ?? 0] as [number, number]);
      const nuBlock = b.n_cp[0] ?? 2;
      const curves = sample2DBlockBoundaryCurves(
        cpFlat,
        [nuBlock, b.n_cp[1] ?? 2],
        [b.degrees[0] ?? 1, b.degrees[1] ?? 1],
        Math.max(64, (nuBlock - 1) * 16)
      ).map((curve) => curve.map((p) => [p[0] ?? 0, p[1] ?? 0] as [number, number]));
      return {
        blockName: b.name,
        nCp: [b.n_cp[0] ?? 2, b.n_cp[1] ?? 2],
        cpFlat,
        curves,
        origin,
        axis,
        thetaMin: -Math.PI / 6,
        thetaMax: Math.PI / 6
      };
    });
  }, [ffdBlocks, props.liveBlockCpCoords, cylindricalFrame]);
  const hasZones = Boolean(app && app.zones.length > 0);
  const hasFfd = Boolean(app?.ffd || ffdBlocks.length > 0);
  const hasMovingPatches = useMemo(
    () => Boolean(app?.zones.some((z) => z.patches.some((p) => p.role === "moving"))),
    [app?.zones]
  );

  const periodicZones = useMemo(
    () => (app?.zones ?? []).filter((z) => z.periodicity && z.periodicity.type !== "none"),
    [app?.zones]
  );

  const deformGhostPreview = useMemo<PeriodicGhostPreview[] | null>(
    () => buildDeformGhostPreviews(app, showPeriodicGhost),
    [app, showPeriodicGhost]
  );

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
    setSlicePosDraft(String(slice.position));
  }, [slice.position]);

  useEffect(() => {
    if (!selectedRolePatch) return;
    const stillExists = Boolean(
      app?.zones.some(
        (z) =>
          z.zone_index === selectedRolePatch.zoneIndex &&
          z.patches.some((p) => p.name === selectedRolePatch.patchName)
      )
    );
    if (!stillExists) setSelectedRolePatch(null);
  }, [app, selectedRolePatch]);

  useEffect(() => {
    if (ffdBlocks.length <= 1 && soloActiveFfd) {
      onToggleSoloActiveFfd(false);
    }
  }, [ffdBlocks.length, soloActiveFfd, onToggleSoloActiveFfd]);

  useEffect(() => {
    if (!selectedRolePatch) return;
    const key = `role:${selectedRolePatch.zoneIndex}:${selectedRolePatch.patchName}`;
    roleRowRefs.current[key]?.scrollIntoView?.({ block: "nearest" });
  }, [selectedRolePatch]);

  const constraintStatusPill = props.constraintsStale ? (
    <span className="status-badge warn">Stale</span>
  ) : props.anyViolated ? (
    <span className="status-badge err">Violated</span>
  ) : undefined;

  const ffdBlockOptions = useMemo(() => {
    if (ffdBlocks.length > 0) {
      return ffdBlocks.map((b) => ({
        value: String(b.index),
        label: `${b.name} (${b.dim}D)`
      }));
    }
    return [{ value: "1", label: `${app?.ffd?.name ?? "FFD Block 1"} (3D)` }];
  }, [ffdBlocks, app?.ffd?.name]);

  const zoneSliceOptions = useMemo(
    () => (app?.zones ?? []).map((z) => ({ value: String(z.zone_index), label: z.name })),
    [app?.zones]
  );

  const rightCommandSlot = (
    <div style={{ display: "flex", alignItems: "center", gap: 4 }}>
      {hasFfd ? (
        <>
          <FfdHierarchyTree
            blocks={ffdBlocks}
            activeBlockIndex={props.activeFfdBlockIndex}
            soloActiveFfd={soloActiveFfd}
            onSelectBlock={props.onSelectFfdBlock}
            onToggleSolo={onToggleSoloActiveFfd}
          />
          <FluentDropdown
            ariaLabel="Active FFD Block Navigator"
            style={{ width: 136 }}
            value={String(props.activeFfdBlockIndex)}
            options={ffdBlockOptions}
            onChange={(v) => props.onSelectFfdBlock(parseInt(v, 10) || 1)}
          />
          {app?.n_threads === 1 && (
            <Tooltip
              content="Backend is running single-threaded. Restart with `julia -t auto` for faster IDWarp."
              relationship="label"
              positioning="below"
            >
              <span className="thread-warn-badge">1 thread</span>
            </Tooltip>
          )}
          {ffdBlocks.length > 1 && (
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
                {soloActiveFfd ? "Solo" : `All (${ffdBlocks.length})`}
              </ToggleButton>
            </Tooltip>
          )}
        </>
      ) : (
        <Button
          size="small"
          appearance="primary"
          className="fluent-cta-btn"
          icon={<Add16Regular />}
          disabled={!hasZones || busy}
          onClick={props.onCreateDefaultFfd}
        >
          Default FFD
        </Button>
      )}

      <span className="menubar-divider" />

      <Menu>
        <MenuTrigger disableButtonEnhancement>
          <Button
            size="small"
            appearance="secondary"
            style={{ whiteSpace: "nowrap" }}
            icon={<Save16Regular />}
            disabled={!hasZones || busy}
          >
            <span style={{ display: "inline-flex", alignItems: "center", gap: 4 }}>
              Save / Export
              <ChevronDown12Regular />
            </span>
          </Button>
        </MenuTrigger>
        <MenuPopover className="acrylic-popover">
          <MenuList>
            {props.onSaveConfigAs && (
              <MenuItem
                icon={<Save16Regular />}
                disabled={!hasZones || busy}
                onClick={props.onSaveConfigAs}
              >
                Save YAML As...
              </MenuItem>
            )}
            <MenuItem
              icon={<Save16Regular />}
              disabled={!hasZones || busy}
              onClick={props.onSaveConfig}
            >
              {app?.config_path
                ? `Save YAML (${app.config_path.split(/[\\/]/).pop()})`
                : "Save YAML"}
            </MenuItem>
            {props.onSaveState && (
              <MenuItem
                icon={<Save16Regular />}
                disabled={!hasZones || busy}
                onClick={props.onSaveState}
              >
                Save State...
              </MenuItem>
            )}
            {props.onLoadState && (
              <MenuItem
                icon={<FolderOpen16Regular />}
                disabled={!hasZones || busy}
                onClick={props.onLoadState}
              >
                Load State...
              </MenuItem>
            )}
            <MenuDivider />
            <MenuItem
              icon={<ArrowExport16Regular />}
              disabled={!hasZones || busy}
              onClick={props.onExport}
            >
              Export Deformed Mesh...
            </MenuItem>
          </MenuList>
        </MenuPopover>
      </Menu>
    </div>
  );

  const combinedSelectedPatches = selectedRolePatch
    ? [{ zoneIndex: selectedRolePatch.zoneIndex, name: selectedRolePatch.patchName }]
    : props.selectedPatches;

  return (
    <div className="editor-workspace">
      <ViewportCommandBar
        compact={true}
        toolMode={props.toolMode}
        renderMode={props.renderMode}
        showPickTools={true}
        showMeasureTool={false}
        showGizmoTool={hasFfd}
        showFfdToggle={hasFfd}
        showFfd={props.showFfd}
        showSliceToggle={hasZones}
        sliceEnabled={slice.enabled}
        onToolMode={props.onToolMode}
        onRenderModeChange={props.onRenderModeChange}
        onToggleFfd={props.onToggleFfd}
        onToggleSlice={props.onToggleSlice}
        onFitView={props.onFitView}
        rightSlot={rightCommandSlot}
      />

      <div className="editor-viewport-stage">
        <SceneView
          tabKey={props.tabId}
          theme={theme}
          surface={surface}
          liveCoords={props.liveCoords}
          obstacles={props.obstacles}
          refGeom={app?.ref_geom ?? []}
          ffd={app?.ffd ?? null}
          ffdBlocks={app?.ffd_blocks}
          activeFfdBlockIndex={props.activeFfdBlockIndex}
          soloActiveFfd={props.soloActiveFfd}
          cpCoords={props.liveCpCoords}
          liveBlockCpCoords={props.liveBlockCpCoords}
          selectedCpIndices={props.selectedCpIndices}
          boxSelectTarget="cp"
          selectionBoxMode={props.selectionBoxMode}
          show2dFfdIn3d={props.show2dFfdIn3d}
          showFeatureEdges={props.showFeatureEdges}
          meridionalSliceThetaDeg={props.meridionalSliceThetaDeg ?? 90}
          meridionalFlowpath={flowpath}
          showMeridionalHalfPlane={Boolean(activeBlock && activeBlock.dim === 2)}
          alignMeridionalTrigger={alignMeridionalTrigger}
          ffd2dPreviews={ffd2dPreviews}
          cylindricalFrame={cylindricalFrame}
          isCurvilinearParamSpace={isCurvilinearParamSpace}
          negativeCells={props.negativeCells}
          showNegativeCells={props.showNegativeCells}
          periodicGhostPreview={deformGhostPreview}
          sliceData={slice.data}
          sliceEnabled={slice.enabled}
          renderMode={props.renderMode}
          projectionMode={props.projectionMode}
          showGrid={props.showGrid}
          showAxes={props.showAxes}
          surfaceColorMode={surfaceColorMode}
          cameraFitKey={props.cameraFitKey}
          ffdEditMode={props.ffdEditMode}
          showFfd={props.showFfd}
          showObstacles={props.showObstacles}
          globalSurfaceMode={props.globalSurfaceMode}
          surfaceModes={props.surfaceModes}
          hiddenKeys={props.hiddenKeys}
          selectedPatches={combinedSelectedPatches}
          activePatchSelection={selectedRolePatch}
          onSelectPatch={setSelectedRolePatch}
          toolMode={props.toolMode}
          selection={props.selection}
          constraints={props.liveConstraints}
          anyViolated={props.anyViolated}
          constraintsStale={props.constraintsStale}
          initialCamera={props.initialCamera}
          onCameraChange={props.onCameraChange}
          onToolMode={props.onToolMode}
          onToggleSlice={props.onToggleSlice}
          onPickHit={props.onPickHit}
          onClearPick={props.onClearPick}
          onSelectCp={props.onSelectCp}
          onSelectCpIndices={props.onSelectCpIndices}
          onCpDelta={props.onCpDelta}
          onCpDragEnd={props.onCpDragEnd}
          onCpsBatchDelta={props.onCpsBatchDelta}
          onCpsBatchDragEnd={props.onCpsBatchDragEnd}
          onCp2dDelta={props.onCp2dDelta}
          onCp2dDragEnd={props.onCp2dDragEnd}
          onCps2dBatchDragEnd={props.onCps2dBatchDragEnd}
          onBaselineCpChange={props.onBaselineCpChange}
          onViewportContextMenu={props.onViewportContextMenu}
          lastPick={props.lastPick}
          evalMs={props.evalMs}
          toastInfo={props.toastInfo}
        />

        {activeBlock && activeBlock.dim === 2 && (
          <MeridionalPlaneBar
            thetaDeg={props.meridionalSliceThetaDeg ?? 90}
            midPitchDeg={midPitchDeg}
            onThetaChange={(deg) => props.onMeridionalSliceThetaChange?.(deg)}
            onAlignView={() => setAlignMeridionalTrigger((n) => n + 1)}
          />
        )}

        <FloatingMicaRail railLabel="Deform Mesh Panels" width={346}>
          {!hasZones || !app ? (
            <FloatingMicaCard title="Volume Deformation" defaultOpen={true}>
              <div className="hint-text">
                Import a mesh or open a YAML configuration to run deformations.
              </div>
            </FloatingMicaCard>
          ) : (
            <>
              <FloatingMicaCard
                title="Volume Deformation"
                defaultOpen={true}
                highlighted
                statusPill={
                  previewSyncStatus === "draft" ? (
                    <Tooltip
                      content="Live drag previews Stage-1 explicit geometry. Click Run Volume Deformation for Stage-2 post-smoothing and sliding endwalls."
                      relationship="label"
                    >
                      <span className="status-badge warn">Draft Preview (Stage 1)</span>
                    </Tooltip>
                  ) : previewSyncStatus === "solved" ? (
                    <Tooltip content={volStatsTooltip} relationship="label">
                      <span className={`status-badge ${volStats && !volStats.converged ? "warn" : "ok"}`}>
                        Solved (Volume-Synced)
                      </span>
                    </Tooltip>
                  ) : app.volume_stale ? (
                    <span className="status-badge warn">Volume outdated</span>
                  ) : undefined
                }
              >
                {!hasMovingPatches && (
                  <div className="hint-text" style={{ marginBottom: 6, color: "var(--cad-warn)" }}>
                    Assign at least one Deforming patch in Boundary Roles before running volume
                    deformation.
                  </div>
                )}
                {previewSyncStatus === "draft" ? (
                  <div className="hint-text" style={{ marginBottom: 6, color: "var(--cad-warn)" }}>
                    Stage-1 draft preview — run volume deformation to solve Stage-2 post-smoothing
                    and sliding endwalls.
                  </div>
                ) : app.volume_stale ? (
                  <div className="hint-text" style={{ marginBottom: 6, color: "var(--cad-warn)" }}>
                    Volume mesh outdated — re-run volume deformation to update interior cells.
                  </div>
                ) : null}
                {previewSyncStatus === "solved" && volStats && (
                  <div className="hint-text tabular-num" style={{ marginBottom: 6 }}>
                    {volStats.converged ? "Converged" : "Stopped"}
                    {volStats.solve_time_s !== undefined ? ` in ${volStats.solve_time_s.toFixed(2)}s` : ""}
                    {` · ${volStats.newton_iters} newt / ${volStats.cg_iters} cg · grel ${volStats.grel.toExponential(1)}`}
                  </div>
                )}
                <div className="field-row">
                  <Button
                    size="small"
                    appearance="primary"
                    className="fluent-cta-btn"
                    icon={isRunningVolume ? <Spinner size="tiny" /> : <Play16Filled />}
                    style={{ flex: 1, whiteSpace: "nowrap" }}
                    disabled={busy || !hasMovingPatches}
                    onClick={() => {
                      setRunningVolume(true);
                      props.onRunVolume();
                    }}
                  >
                    Run Volume Deformation
                  </Button>
                  <Button
                    size="small"
                    appearance="secondary"
                    style={{ whiteSpace: "nowrap" }}
                    icon={<ArrowResetRegular fontSize={16} />}
                    disabled={busy}
                    onClick={props.onResetAlpha}
                    title="Reset design variables to baseline"
                  >
                    Reset
                  </Button>
                </div>

                <div className="field-row">
                  <span className="field-label">Preview IDWarp Deformation</span>
                  {postSmoothing.enabled ? (
                    <Tooltip
                      content="Live drag previews Stage-1 explicit geometry only. Run Volume Deformation computes Stage-2 post-smoothing and sliding endwalls."
                      relationship="label"
                    >
                      <Switch
                        checked={app.preview_idwarp ?? true}
                        disabled={busy}
                        onChange={(_, d) => props.onTogglePreviewIdwarp(d.checked)}
                      />
                    </Tooltip>
                  ) : (
                    <Switch
                      checked={app.preview_idwarp ?? true}
                      disabled={busy}
                      onChange={(_, d) => props.onTogglePreviewIdwarp(d.checked)}
                    />
                  )}
                </div>

                <div className="field-row">
                  <span className="field-label">Post-Smoothing</span>
                  <Tooltip
                    content={
                      postSmoothing.enabled
                        ? `Active on run and export (target SJ ${postSmoothing.target_scaled_jacobian})`
                        : "Configure in the IDWarp section below to enable Stage-2 interior smoothing"
                    }
                    relationship="label"
                  >
                    <span className={`status-badge ${postSmoothing.enabled ? "ok" : "neutral"}`}>
                      {postSmoothing.enabled ? "Enabled" : "Off"}
                    </span>
                  </Tooltip>
                </div>

                <div className="field-row">
                  <span className="field-label">Show ±1 Pitch Ghost</span>
                  {periodicZones.length > 0 ? (
                    <Switch
                      checked={showPeriodicGhost}
                      onChange={(_, d) => setShowPeriodicGhost(d.checked)}
                    />
                  ) : (
                    <Tooltip
                      content="Configure rotational or translational periodicity first"
                      relationship="label"
                    >
                      <span>
                        <Switch checked={false} disabled />
                      </span>
                    </Tooltip>
                  )}
                </div>

                <div className="field-row">
                  <span className="field-label">Max Negative Cells</span>
                  <Input
                    size="small"
                    type="number"
                    style={{ width: 92 }}
                    value={maxNegDraft}
                    onChange={(_, d) => setMaxNegDraft(d.value)}
                    onBlur={() => {
                      const n = parseInt(maxNegDraft, 10);
                      const next = Number.isFinite(n) ? Math.max(0, n) : props.maxNegativeCells;
                      setMaxNegDraft(String(next));
                      if (next !== props.maxNegativeCells) {
                        props.onMaxNegativeCellsChange(next);
                      }
                    }}
                    onKeyDown={(e) => {
                      if (e.key === "Enter") {
                        const n = parseInt(maxNegDraft, 10);
                        const next = Number.isFinite(n) ? Math.max(0, n) : props.maxNegativeCells;
                        setMaxNegDraft(String(next));
                        props.onMaxNegativeCellsChange(next);
                      }
                    }}
                  />
                </div>

                {props.negativeCells && props.negativeCells.total_negative > 0 && (
                  <div className="field-row">
                    <ToggleButton
                      size="small"
                      appearance={props.showNegativeCells ? "primary" : "secondary"}
                      icon={<Eye16Regular />}
                      style={{ width: "100%" }}
                      checked={props.showNegativeCells}
                      onClick={() => props.onToggleShowNegativeCells(!props.showNegativeCells)}
                    >
                      {props.showNegativeCells ? "Hide" : "Show"} Negative Cells (
                      {props.negativeCells.shown_count}/{props.negativeCells.total_negative})
                    </ToggleButton>
                  </div>
                )}

                <div className="field-row" style={{ marginBottom: 0 }}>
                  <Button
                    size="small"
                    appearance="secondary"
                    style={{ width: "100%", whiteSpace: "nowrap" }}
                    onClick={props.onOpenStress}
                  >
                    Perturbation Stress Test...
                  </Button>
                </div>

                {app.last_quality && app.last_quality.length > 0 && (
                  <div
                    className="quality-zone-list"
                    style={app.volume_stale ? { opacity: 0.58 } : undefined}
                  >
                    {app.last_quality.map((q) => {
                      const negSjCount =
                        q.n_negative_jacobian ?? (q.min_scaled_jacobian <= 0 ? 1 : 0);
                      const hasNegSj = negSjCount > 0 || q.min_scaled_jacobian <= 0;
                      const badgeCls = app.volume_stale
                        ? "warn"
                        : q.n_inverted > 0
                          ? "err"
                          : hasNegSj
                            ? "warn"
                            : "ok";
                      const badgeBase =
                        q.n_inverted > 0
                          ? `${q.n_inverted} Inverted`
                          : hasNegSj
                            ? `${negSjCount} Neg. SJ`
                            : "Valid";
                      const sjColor =
                        q.min_scaled_jacobian <= 0 || q.n_inverted > 0
                          ? "var(--cad-err)"
                          : q.min_scaled_jacobian < 0.1
                            ? "var(--cad-warn)"
                            : "var(--cad-ok)";
                      return (
                        <div key={q.zone_index} className="quality-zone-card">
                          <div className="quality-zone-head">
                            <span className="quality-zone-name" title={q.name}>
                              {q.name}
                            </span>
                            <span className={`status-badge ${badgeCls}`}>
                              {app.volume_stale ? `${badgeBase} (Outdated)` : badgeBase}
                            </span>
                          </div>
                          <div className="kv-grid">
                            <span className="kv-k">Min Scaled Jacobian</span>
                            <span
                              className="kv-v"
                              style={{
                                color: sjColor,
                                fontWeight: 600
                              }}
                            >
                              {q.min_scaled_jacobian.toFixed(4)}
                            </span>
                            <span className="kv-k">Min Volume</span>
                            <span className="kv-v">{formatVol(q.min_volume)}</span>
                            <span className="kv-k">Min Dihedral Angle</span>
                            <span className="kv-v">{q.min_angle_deg.toFixed(1)}°</span>
                            <span className="kv-k">Inverted Cells</span>
                            <span
                              className="kv-v"
                              style={{ color: q.n_inverted > 0 ? "var(--cad-err)" : "inherit" }}
                            >
                              {q.n_inverted}
                            </span>
                            <span className="kv-k">Neg. SJ Cells</span>
                            <span
                              className="kv-v"
                              style={{
                                color:
                                  (q.n_negative_jacobian ?? 0) > 0 ? "var(--cad-err)" : "inherit"
                              }}
                            >
                              {q.n_negative_jacobian ?? 0}
                            </span>
                            <span className="kv-k">Evaluation Time</span>
                            <span className="kv-v">{q.eval_ms.toFixed(1)} ms</span>
                          </div>
                        </div>
                      );
                    })}
                  </div>
                )}
              </FloatingMicaCard>

              <FloatingMicaCard
                title="Deformation Animation"
                defaultOpen={false}
                statusPill={
                  <span className={animPlaying ? "status-badge ok" : "status-badge"}>
                    {`${animFrame}/${totalAnimFrames}`}
                  </span>
                }
              >
                <div className="field-stack" style={{ gap: 4, marginBottom: 8 }}>
                  <div className="field-row" style={{ marginBottom: 0 }}>
                    <span className="field-label">Frame</span>
                    <span className="field-label tabular-num" style={{ fontWeight: 600 }}>
                      {animFrame} / {totalAnimFrames}
                    </span>
                  </div>
                  <div
                    onPointerUp={() => {
                      const f = animFrameRef.current;
                      if (f !== lastCommittedFrameRef.current) {
                        lastCommittedFrameRef.current = f;
                        const sc = totalAnimFrames > 0 ? f / totalAnimFrames : 1;
                        previewScaledRef.current = sc < 1;
                        props.onPreviewScale?.(sc);
                      }
                    }}
                    onKeyUp={() => {
                      const f = animFrameRef.current;
                      if (f !== lastCommittedFrameRef.current) {
                        lastCommittedFrameRef.current = f;
                        const sc = totalAnimFrames > 0 ? f / totalAnimFrames : 1;
                        previewScaledRef.current = sc < 1;
                        props.onPreviewScale?.(sc);
                      }
                    }}
                  >
                    <Slider
                      style={{ width: "100%" }}
                      min={0}
                      max={totalAnimFrames}
                      step={1}
                      value={animFrame}
                      onChange={(_, d) => {
                        const next = Number.isFinite(d.value)
                          ? Math.max(0, Math.min(totalAnimFrames, Math.round(d.value)))
                          : totalAnimFrames;
                        setAnimPlaying(false);
                        animFrameRef.current = next;
                        setAnimFrame(next);
                      }}
                    />
                  </div>
                </div>
                <div className="field-row" style={{ gap: 6, marginBottom: 8 }}>
                  <Button
                    size="small"
                    appearance="primary"
                    className="fluent-cta-btn"
                    style={{ flex: 1 }}
                    icon={animPlaying ? <Pause16Filled /> : <Play16Filled />}
                    disabled={!props.onPreviewScale && !props.onPreviewScaleAsync}
                    onClick={() => setAnimPlaying((p) => !p)}
                  >
                    {animPlaying ? "Pause" : "Play"}
                  </Button>
                  <ToggleButton
                    size="small"
                    appearance="subtle"
                    checked={animMode === "pingpong"}
                    onClick={() =>
                      setAnimMode((m) => (m === "pingpong" ? "loop" : "pingpong"))
                    }
                  >
                    {animMode === "pingpong" ? "Ping-Pong" : "Loop"}
                  </ToggleButton>
                  <Button
                    size="small"
                    appearance="secondary"
                    icon={<ArrowResetRegular fontSize={16} />}
                    onClick={() => {
                      setAnimPlaying(false);
                      animDirRef.current = 1;
                      animFrameRef.current = totalAnimFrames;
                      lastCommittedFrameRef.current = totalAnimFrames;
                      setAnimFrame(totalAnimFrames);
                      previewScaledRef.current = false;
                      props.onPreviewScale?.(1.0);
                    }}
                    title="Restore final frame"
                  >
                    End
                  </Button>
                </div>
                <div className="field-row" style={{ marginBottom: 0, gap: 8 }}>
                  <div className="field-stack" style={{ flex: 1, gap: 2 }}>
                    <span className="field-label">Frames</span>
                    <Input
                      size="small"
                      type="number"
                      min={2}
                      max={240}
                      value={animTotalFrames}
                      onChange={(_, d) => setAnimTotalFrames(d.value)}
                    />
                  </div>
                  <div className="field-stack" style={{ flex: 1, gap: 2 }}>
                    <span className="field-label">Target FPS</span>
                    <Input
                      size="small"
                      type="number"
                      min={1}
                      max={60}
                      value={animTargetFps}
                      onChange={(_, d) => setAnimTargetFps(d.value)}
                    />
                  </div>
                </div>
              </FloatingMicaCard>

              <FloatingMicaCard title="Design Variables" defaultOpen={true}>
                <DesignVarEditor
                  app={app}
                  alpha={props.alpha}
                  unitMode={props.unitMode}
                  selection={props.selection}
                  busy={busy}
                  embedded
                  onUnitMode={props.onUnitMode}
                  onAlphaChange={props.onAlphaChange}
                  onAlphaCommit={props.onAlphaCommit}
                  onDvAction={props.onDvAction}
                  onSelectDv={(name) => props.onSelect({ kind: "dv", name })}
                />
              </FloatingMicaCard>

              <FloatingMicaCard title="Boundary Roles" defaultOpen={!hasMovingPatches}>
                <div className="mica-scroll-list mica-scroll-fade">
                  {app.zones.map((z) => (
                    <div key={z.zone_index} style={{ marginBottom: 6 }}>
                      {app.zones.length > 1 && (
                        <div className="insp-subtitle" style={{ marginTop: 2 }}>
                          {z.name}
                        </div>
                      )}
                      {z.patches.map((p) => {
                        const rowKey = `role:${z.zone_index}:${p.name}`;
                        const isSel =
                          selectedRolePatch?.zoneIndex === z.zone_index &&
                          selectedRolePatch?.patchName === p.name;
                        const flatIdx = flatPatchIndexMap.get(`${z.zone_index}:${p.name}`) ?? 0;
                        const swatchColor =
                          surfaceColorMode === "patch"
                            ? getPatchColorCss(flatIdx, theme)
                            : getRoleSwatchColor(p.role, theme);
                        const disp = formatPatchDisplayName(z.name, p.name, app.zones);
                        const isPeriodic = p.role === "periodic";
                        return (
                          <div
                            key={rowKey}
                            ref={(el) => {
                              roleRowRefs.current[rowKey] = el;
                            }}
                            className={`role-assign-row ${isSel ? "selected" : ""}`}
                            onClick={() =>
                              setSelectedRolePatch({ zoneIndex: z.zone_index, patchName: p.name })
                            }
                          >
                            <span className="tree-label">
                              <span className="role-swatch" style={{ background: swatchColor }} />
                              <span className="tree-label-text" title={p.name}>
                                {disp.name}
                              </span>
                              {disp.zoneTag && (
                                <span className="zone-tag-muted">{disp.zoneTag}</span>
                              )}
                            </span>
                            {isPeriodic ? (
                              <Tooltip
                                content="Periodic pairs are configured in Periodic & Symmetry"
                                relationship="label"
                              >
                                <span className="role-pill">Periodic</span>
                              </Tooltip>
                            ) : (
                              <div onClick={(e) => e.stopPropagation()}>
                                <FluentDropdown
                                  ariaLabel={`Role for ${p.name}`}
                                  className="role-inline-select"
                                  disabled={busy}
                                  value={p.role}
                                  options={ASSIGNABLE_ROLE_OPTIONS}
                                  onChange={(val) =>
                                    void props.onPatchAction({
                                      zone_index: z.zone_index,
                                      action: "set_role",
                                      patch_names: [p.name],
                                      role: val
                                    })
                                  }
                                />
                              </div>
                            )}
                          </div>
                        );
                      })}
                    </div>
                  ))}
                </div>
              </FloatingMicaCard>

              <FloatingMicaCard
                title="Geometric Constraints"
                defaultOpen={false}
                statusPill={constraintStatusPill}
              >
                <ConstraintEditor
                  app={app}
                  liveConstraints={props.liveConstraints}
                  selection={props.selection}
                  lastPick={props.lastPick}
                  liveConstraintsEnabled={props.liveConstraintsEnabled}
                  constraintsStale={props.constraintsStale}
                  busy={busy}
                  embedded
                  onToggleLiveConstraints={props.onToggleLiveConstraints}
                  onEvaluateConstraints={props.onEvaluateConstraints}
                  onConstraintAction={props.onConstraintAction}
                  onSelectConstraint={(name) => props.onSelect({ kind: "constraint", name })}
                />
              </FloatingMicaCard>

              <FloatingMicaCard title="IDWarp" defaultOpen={false}>
                <ConfigSectionEditor
                  app={app}
                  selection={{ kind: "idwarp" }}
                  busy={busy}
                  embedded
                  onUpdateConfigSection={props.onUpdateConfigSection}
                />
              </FloatingMicaCard>

              <FloatingMicaCard
                title="Volume Slice"
                defaultOpen={false}
                headerActions={
                  <Switch
                    checked={slice.enabled}
                    onChange={(_, d) => props.onSliceChange({ enabled: d.checked })}
                  />
                }
              >
                {app.zones.length > 1 && (
                  <div className="field-row">
                    <span className="field-label">Zone</span>
                    <FluentDropdown
                      ariaLabel="Slice Zone"
                      style={{ width: 150 }}
                      value={String(slice.zoneIndex)}
                      options={zoneSliceOptions}
                      onChange={(v) => props.onSliceChange({ zoneIndex: parseInt(v, 10) || 1 })}
                    />
                  </div>
                )}
                <div className="field-row">
                  <span className="field-label">Slice Axis</span>
                  <FluentDropdown
                    ariaLabel="Slice Axis"
                    style={{ width: 96 }}
                    value={slice.axis}
                    options={SLICE_AXIS_OPTIONS}
                    onChange={(v) => props.onSliceChange({ axis: v as "x" | "y" | "z" })}
                  />
                </div>
                <div className="field-row">
                  <span className="field-label">Slice Position</span>
                  <input
                    className="cad-input"
                    style={{ width: 96 }}
                    type="text"
                    inputMode="decimal"
                    value={slicePosDraft}
                    onChange={(e) => {
                      const raw = e.target.value;
                      setSlicePosDraft(raw);
                      const parsed = parseFloat(raw);
                      if (Number.isFinite(parsed)) {
                        props.onSliceChange({ position: parsed });
                      }
                    }}
                    onBlur={() => {
                      const parsed = parseFloat(slicePosDraft);
                      if (Number.isFinite(parsed)) {
                        props.onSliceChange({ position: parsed });
                        setSlicePosDraft(String(parsed));
                      } else {
                        setSlicePosDraft(String(slice.position));
                      }
                    }}
                  />
                </div>
                <Button
                  size="small"
                  appearance="secondary"
                  style={{ width: "100%" }}
                  onClick={props.onFetchSlice}
                >
                  Compute Volume Slice
                </Button>
                {slice.data && (
                  <div className="kv-grid" style={{ marginTop: 6 }}>
                    <span className="kv-k">Slice Triangles</span>
                    <span className="kv-v">{slice.data.n_tris}</span>
                    <span className="kv-k">Min Scaled Jacobian</span>
                    <span className="kv-v">{slice.data.min_sj.toFixed(4)}</span>
                    <span className="kv-k">Inverted Cells</span>
                    <span className="kv-v">{slice.data.n_inverted}</span>
                  </div>
                )}
              </FloatingMicaCard>
            </>
          )}
        </FloatingMicaRail>
      </div>
    </div>
  );
}
