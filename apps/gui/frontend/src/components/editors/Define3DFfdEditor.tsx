import { useEffect, useMemo, useRef, useState } from "react";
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
import { api } from "../../api/client";
import type {
  AppStatePayload,
  Ffd2dPreviewData,
  FFDBlockInfo,
  FfdCoverageResponse,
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
import { getPatchKindColor } from "../../theme/cadTheme";
import { sample2DBlockBoundaryCurves } from "../../viewport/bsplineEval";
import { clampMaxLayersForAxis, computeClampedCpStatusMap } from "../../viewport/clampUtils";
import { classifyAffineBoxVertices } from "../../viewport/coverage";
import { getPatchColorCss, SceneView } from "../../viewport/SceneView";
import { FfdHierarchyTree } from "../FfdHierarchyTree";
import { FloatingMicaCard, FloatingMicaRail, FluentDropdown } from "../FloatingMicaCard";
import { FluentNumberInput } from "../FluentInputs";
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
  onViewportContextMenu: (target: ViewportContextTarget, x: number, y: number) => void;
}

const COORD_DEF_OPTIONS = [
  { value: "param_space", label: "Parent Parametric (Curvilinear)" },
  { value: "physical_additive", label: "World Cartesian (Additive)" },
  { value: "rigid_translate", label: "Rigid Center Follow (Translate)" }
];

const BIND_MODE_OPTIONS = [
  { value: "patches", label: "Bind Deforming Patches" },
  { value: "container", label: "Container Only" }
];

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
        24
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
  const [newNesting, setNewNesting] = useState<
    "param_space" | "physical_additive" | "rigid_translate"
  >("param_space");
  const [newBindPatches, setNewBindPatches] = useState<string[]>([]);
  const [newBindFreeExt, setNewBindFreeExt] = useState<string[]>([]);
  const [newBindContainer, setNewBindContainer] = useState(false);

  // Active block editor state
  const [editNcp, setEditNcp] = useState<[number, number, number]>([2, 2, 2]);
  const [editDeg, setEditDeg] = useState<[number, number, number]>([1, 1, 1]);
  const [editClamp, setEditClamp] = useState<[[string, string], [string, string], [string, string]]>([
    ["0", "0"],
    ["0", "0"],
    ["0", "0"]
  ]);
  const [editParent, setEditParent] = useState("");
  const [editNesting, setEditNesting] = useState<
    "param_space" | "physical_additive" | "rigid_translate"
  >("param_space");
  const [editBindPatches, setEditBindPatches] = useState<string[]>([]);
  const [editBindFreeExt, setEditBindFreeExt] = useState<string[]>([]);
  const [editBindContainer, setEditBindContainer] = useState(false);
  const [hoveredClampFace, setHoveredClampFace] = useState<{
    axis: 0 | 1 | 2;
    side: 0 | 1;
    layers: number;
  } | null>(null);
  const [showCoverage, setShowCoverage] = useState(false);
  const [coverageData, setCoverageData] = useState<FfdCoverageResponse | null>(null);
  const [coverageStale, setCoverageStale] = useState(false);
  const coverageReqIdRef = useRef(0);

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
      activeBlock.nesting_mode === "physical_additive" ||
        activeBlock.nesting_mode === "rigid_translate"
        ? activeBlock.nesting_mode
        : "param_space"
    );
    setEditBindPatches(activeBlock.bind.kind === "patches" ? [...activeBlock.bind.targets] : []);
    setEditBindFreeExt(
      activeBlock.bind.kind === "patches" ? [...(activeBlock.bind.free_exterior ?? [])] : []
    );
    setEditBindContainer(activeBlock.bind.kind === "container");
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
    const opts: Array<{ value: string; label: string; isDeform: boolean; kind: string; motion: string }> = [];
    for (const z of zones) {
      for (const p of z.patches) {
        if (p.kind === "internal") continue;
        const val = multiZone ? `${z.name}:${p.name}` : p.name;
        opts.push({
          value: val,
          label: val,
          isDeform: p.motion === "deform",
          kind: p.kind,
          motion: p.motion
        });
      }
    }
    return opts;
  }, [app?.zones]);

  const toggleItem = (list: string[], item: string, checked: boolean) =>
    checked ? (list.includes(item) ? list : [...list, item]) : list.filter((x) => x !== item);

  const handleCreate3DBlock = () => {
    const degs = newDeg.map((d, i) => Math.min(d, Math.min(newNcp[i] - 1, 3)));
    const deformDefaults = targetPatchOptions.filter((o) => o.isDeform).map((o) => o.value);
    const resolvedPatches = newBindPatches.length > 0 ? newBindPatches : deformDefaults;
    const resolvedFreeExt = newBindFreeExt.filter((p) => resolvedPatches.includes(p));
    const bindPayload =
      newBindContainer || resolvedPatches.length === 0
        ? { kind: "container", targets: [] as string[] }
        : {
            kind: "patches",
            targets: [...resolvedPatches],
            free_exterior: [...resolvedFreeExt]
          };
    const payload = {
      action: "create_block",
      name: newName.trim(),
      kind: "box",
      dim: 3,
      n_cp: [...newNcp],
      degrees: degs,
      parent: newParent || "",
      nesting_mode: newParent ? newNesting : "root",
      bind: bindPayload
    };
    confirmIfHighRes(newNcp, () => {
      props.onFfdAction(payload);
      setNewName("");
      setNewBindContainer(false);
      setNewBindPatches([]);
      setNewBindFreeExt([]);
      setCreateOpen(false);
    });
  };

  const handleUpdateBlock = () => {
    if (!activeBlock) return;
    const isEditRigid = Boolean(editParent) && editNesting === "rigid_translate";
    const parsedClamp = isEditRigid
      ? [
          [0, 0],
          [0, 0],
          [0, 0]
        ]
      : editClamp.map(([lo, hi], ax) => {
          const cap = clampMaxLayersForAxis(editNcp[ax]);
          return [clampInt(parseInt(lo, 10), 0, cap), clampInt(parseInt(hi, 10), 0, cap)];
        });
    const degs = editDeg.map((d, i) => {
      const maxDeg = Math.min(editNcp[i] - 1, 3);
      const minDegForClamp = Math.min(maxDeg, Math.max(parsedClamp[i][0], parsedClamp[i][1]));
      return Math.max(minDegForClamp, Math.min(d, maxDeg));
    });
    const bindPayload = editBindContainer
      ? { kind: "container", targets: [] as string[] }
      : {
          kind: "patches",
          targets: [...editBindPatches],
          free_exterior: editBindFreeExt.filter((p) => editBindPatches.includes(p))
        };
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
      bind: bindPayload
    };
    confirmIfHighRes(editNcp, () => props.onFfdAction(payload));
  };

  const parsedEditClamp: Array<[number, number]> = useMemo(
    () =>
      Boolean(editParent) && editNesting === "rigid_translate"
        ? [
            [0, 0],
            [0, 0],
            [0, 0]
          ]
        : editClamp.map(([lo, hi], ax) => {
            const cap = clampMaxLayersForAxis(editNcp[ax]);
            return [
              clampInt(parseInt(lo, 10), 0, cap),
              clampInt(parseInt(hi, 10), 0, cap)
            ] as [number, number];
          }),
    [editClamp, editNcp, editParent, editNesting]
  );

  const clampCpStatusMap = useMemo(() => {
    if (!activeBlock || activeBlock.dim !== 3) return undefined;
    return computeClampedCpStatusMap(
      activeBlock.n_cp as [number, number, number],
      parsedEditClamp
    );
  }, [activeBlock, parsedEditClamp]);

  const clampAllLayersWarning = useMemo(
    () =>
      [0, 1, 2].some((ax) => parsedEditClamp[ax][0] + parsedEditClamp[ax][1] >= editNcp[ax]),
    [parsedEditClamp, editNcp]
  );

  const clampDegreeWarning = useMemo(
    () =>
      [0, 1, 2].some(
        (ax) => Math.max(parsedEditClamp[ax][0], parsedEditClamp[ax][1]) > Math.min(3, editNcp[ax] - 1)
      ),
    [parsedEditClamp, editNcp]
  );

  const clientCoveragePreview = useMemo(() => {
    if (!showCoverage || !activeBlock || activeBlock.dim !== 3 || !surface) return null;
    if (activeBlock.bind.kind !== "patches") return null;
    const targetSet = new Set(activeBlock.bind.targets);
    const zonesMap: Record<number, Uint8Array> = {};
    let inside = 0;
    let outsideClamped = 0;
    let outsideInvalid = 0;
    const ovf = new Set<string>();
    const feSet = new Set(editBindFreeExt);
    for (const z of surface.zones) {
      const nVerts = z.meta.n_verts || Math.floor(z.positions.length / 3);
      const mask = new Uint8Array(nVerts);
      const strictMask = new Uint8Array(nVerts);
      let anyBound = false;
      for (const p of z.meta.patches) {
        if (p.kind === "internal") continue;
        if (!targetSet.has(p.name) && !targetSet.has(`${z.meta.name}:${p.name}`)) continue;
        anyBound = true;
        const isFreeExt = feSet.has(p.name) || feSet.has(`${z.meta.name}:${p.name}`);
        const isStrict = !isFreeExt;
        const start = p.tri_start * 3;
        const end = (p.tri_start + p.tri_count) * 3;
        for (let i = start; i < end && i < z.indices.length; i += 1) {
          const vi = z.indices[i];
          mask[vi] = 1;
          if (isStrict) strictMask[vi] = 1;
        }
      }
      if (!anyBound) continue;
      const freeExtMask = new Uint8Array(nVerts);
      for (let v = 0; v < nVerts; v += 1) {
        if (mask[v] && !strictMask[v]) freeExtMask[v] = 1;
      }
      const res = classifyAffineBoxVertices(
        activeBlock.cp_coords0 as Vec3[],
        activeBlock.n_cp as [number, number, number],
        parsedEditClamp,
        z.positions,
        mask,
        freeExtMask
      );
      if (!res) return null;
      zonesMap[z.meta.zone_index] = res.status;
      inside += res.counts.inside;
      outsideClamped += res.counts.outside_clamped;
      outsideInvalid += res.counts.outside_invalid;
      for (const f of res.overflowFaces) ovf.add(f);
    }
    return {
      isAffine: true,
      counts: { inside, outside_clamped: outsideClamped, outside_invalid: outsideInvalid },
      overflowFaces: Array.from(ovf).sort(),
      zones: zonesMap
    };
  }, [showCoverage, activeBlock, surface, parsedEditClamp, editBindFreeExt]);

  useEffect(() => {
    if (!showCoverage || !activeBlock || activeBlock.dim !== 3 || activeBlock.bind.kind !== "patches") {
      setCoverageData(null);
      setCoverageStale(false);
      return;
    }
    const reqId = coverageReqIdRef.current + 1;
    coverageReqIdRef.current = reqId;
    if (!clientCoveragePreview) setCoverageStale(true);
    const nodeId = props.tabId.startsWith("node:") ? props.tabId.slice(5) : undefined;
    void api
      .fetchFfdCoverage(activeBlock.index, nodeId)
      .then((res) => {
        if (coverageReqIdRef.current !== reqId) return;
        setCoverageData(res);
        setCoverageStale(false);
      })
      .catch(() => {
        if (coverageReqIdRef.current !== reqId) return;
        setCoverageStale(true);
      });
  }, [
    showCoverage,
    activeBlock?.index,
    activeBlock?.cp_coords0,
    activeBlock?.bind.kind,
    activeBlock?.bind.targets,
    activeBlock?.bind.free_exterior,
    clientCoveragePreview
  ]);

  const activeCoverageOverlay = useMemo(() => {
    if (!showCoverage || !activeBlock || activeBlock.bind.kind !== "patches") return null;
    if (clientCoveragePreview) {
      return { enabled: true, stale: false, zones: clientCoveragePreview.zones };
    }
    if (!coverageData || coverageData.block_name !== activeBlock.name) return null;
    const zonesMap: Record<number, number[]> = {};
    for (const z of coverageData.zones) zonesMap[z.zone_index] = z.vertex_status;
    return { enabled: true, stale: coverageStale, zones: zonesMap };
  }, [showCoverage, activeBlock, clientCoveragePreview, coverageData, coverageStale]);

  const activeCoverageSummary = useMemo(() => {
    if (!showCoverage || !activeBlock || activeBlock.bind.kind !== "patches") return null;
    if (clientCoveragePreview) {
      return {
        counts: clientCoveragePreview.counts,
        overflowFaces: clientCoveragePreview.overflowFaces,
        isAffine: true,
        stale: false
      };
    }
    if (!coverageData || coverageData.block_name !== activeBlock.name) {
      return {
        counts: { inside: 0, outside_clamped: 0, outside_invalid: 0 },
        overflowFaces: [] as string[],
        isAffine: false,
        stale: true
      };
    }
    return {
      counts: coverageData.counts,
      overflowFaces: coverageData.overflow_faces,
      isAffine: coverageData.is_affine,
      stale: coverageStale
    };
  }, [showCoverage, activeBlock, clientCoveragePreview, coverageData, coverageStale]);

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
        showGizmoFrameToggle={blocks3d.length > 0}
        selectionBoxMode={props.selectionBoxMode}
        onSelectionBoxModeChange={props.onSelectionBoxModeChange}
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
          surface={hasZones ? surface : null}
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
          cpStatusMap={clampCpStatusMap}
          hoveredClampFace={hoveredClampFace}
          showClampFaceLabels={Boolean(activeBlock && activeBlock.dim === 3)}
          coverageOverlay={activeCoverageOverlay}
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
              <div className="hint-text">
                Connect an upstream Mesh to <code>mesh-in</code> to preview geometry and bind 3D FFD
                patches.
              </div>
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
                          <div className="field-stack" style={{ marginBottom: 2 }}>
                            <div className="field-row" style={{ marginBottom: 2 }}>
                              <span className="field-label">Coordinate Definition</span>
                              <FluentDropdown
                                ariaLabel="Coordinate Definition"
                                style={{ width: 156 }}
                                value={newNesting}
                                options={COORD_DEF_OPTIONS}
                                onChange={(v) =>
                                  setNewNesting(
                                    v as "param_space" | "physical_additive" | "rigid_translate"
                                  )
                                }
                              />
                            </div>
                            {newNesting === "rigid_translate" && (
                              <span className="hint-text">
                                Rigid translate blocks cannot clamp faces (use Free ext for
                                transition patches).
                              </span>
                            )}
                          </div>
                        )}
                      </>
                    )}
                    <div className="field-row" style={{ alignItems: "center", marginBottom: 2 }}>
                      <span className="field-label">Bind Mode</span>
                      <FluentDropdown
                        ariaLabel="New Block Bind Mode"
                        style={{ width: 176 }}
                        value={newBindContainer ? "container" : "patches"}
                        options={BIND_MODE_OPTIONS}
                        onChange={(v) => setNewBindContainer(v === "container")}
                      />
                    </div>
                    {newBindContainer && (
                      <div className="hint-text" style={{ marginTop: -2, marginBottom: 4 }}>
                        Drives child FFD blocks only; no direct mesh vertices bound.
                      </div>
                    )}
                    {!newBindContainer && targetPatchOptions.length > 0 && (
                      <div className="field-stack">
                        <span className="field-label">Deforming Patches</span>
                        <div className="bounds-check-list" style={{ maxHeight: 112 }}>
                          {targetPatchOptions.map((opt) => {
                            const isBound = newBindPatches.includes(opt.value);
                            const isFreeExt = newBindFreeExt.includes(opt.value);
                            return (
                              <div
                                key={`ntp-${opt.value}`}
                                style={{
                                  display: "flex",
                                  alignItems: "center",
                                  justifyContent: "space-between",
                                  gap: 4
                                }}
                              >
                                <Tooltip
                                  content={
                                    opt.isDeform
                                      ? `${opt.kind} / ${opt.motion}`
                                      : `Set motion to Deform in Boundary Conditions (${opt.kind} / ${opt.motion})`
                                  }
                                  relationship="label"
                                >
                                  <Checkbox
                                    size="medium"
                                    label={opt.label}
                                    disabled={!opt.isDeform}
                                    checked={isBound}
                                    onChange={(_, d) => {
                                      const on = Boolean(d.checked);
                                      setNewBindPatches((prev) => toggleItem(prev, opt.value, on));
                                      if (!on) {
                                        setNewBindFreeExt((prev) =>
                                          prev.filter((x) => x !== opt.value)
                                        );
                                      }
                                    }}
                                  />
                                </Tooltip>
                                {isBound && (
                                  <Tooltip
                                    content="Allow vertices of this patch outside this FFD cage to follow volume IDWarp smoothly"
                                    relationship="label"
                                  >
                                    <ToggleButton
                                      size="small"
                                      appearance={isFreeExt ? "primary" : "subtle"}
                                      style={{ fontSize: 10.5, minHeight: 22, padding: "0 6px" }}
                                      checked={isFreeExt}
                                      onClick={() =>
                                        setNewBindFreeExt((prev) =>
                                          toggleItem(prev, opt.value, !isFreeExt)
                                        )
                                      }
                                    >
                                      Free ext
                                    </ToggleButton>
                                  </Tooltip>
                                )}
                              </div>
                            );
                          })}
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
                              : b.nesting_mode === "rigid_translate"
                                ? "Rigid"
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
                              {b.bind.kind === "container" && (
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
                          <span className="field-label">Clamped Faces (CP layers)</span>
                          <div
                            style={{
                              display: "grid",
                              gridTemplateColumns: "46px 1fr 1fr",
                              gap: 4,
                              alignItems: "center",
                              fontSize: 11
                            }}
                          >
                            <span style={{ opacity: 0.7 }}>Axis</span>
                            <span style={{ opacity: 0.7, textAlign: "center" }}>− Face</span>
                            <span style={{ opacity: 0.7, textAlign: "center" }}>+ Face</span>
                            {([
                              { label: "I", color: "#ef4444", ax: 0 as const },
                              { label: "J", color: "#22c55e", ax: 1 as const },
                              { label: "K", color: "#3b82f6", ax: 2 as const }
                            ]).map(({ label, color, ax }) => {
                              const maxL = clampMaxLayersForAxis(editNcp[ax]);
                              return (
                                <div
                                  key={label}
                                  style={{ display: "contents" }}
                                >
                                  <span style={{ display: "inline-flex", alignItems: "center", gap: 4, fontWeight: 600 }}>
                                    <span
                                      style={{
                                        width: 8,
                                        height: 8,
                                        borderRadius: "50%",
                                        background: color,
                                        display: "inline-block"
                                      }}
                                    />
                                    {label}
                                  </span>
                                  {([0, 1] as const).map((side) => (
                                    <div
                                      key={`${label}-${side}`}
                                      style={{ minWidth: 0 }}
                                      onMouseEnter={() =>
                                        setHoveredClampFace({
                                          axis: ax,
                                          side,
                                          layers: parsedEditClamp[ax][side]
                                        })
                                      }
                                      onMouseLeave={() => setHoveredClampFace(null)}
                                      onFocus={() =>
                                        setHoveredClampFace({
                                          axis: ax,
                                          side,
                                          layers: parsedEditClamp[ax][side]
                                        })
                                      }
                                      onBlur={() => setHoveredClampFace(null)}
                                    >
                                      <SpinButton
                                        size="small"
                                        style={{ width: "100%", minWidth: 0 }}
                                        min={0}
                                        max={maxL}
                                        disabled={
                                          Boolean(editParent) && editNesting === "rigid_translate"
                                        }
                                        value={
                                          Boolean(editParent) && editNesting === "rigid_translate"
                                            ? 0
                                            : clampInt(parseInt(editClamp[ax][side], 10), 0, maxL)
                                        }
                                        aria-label={`${label}${side === 0 ? "-" : "+"} clamped layers`}
                                        onChange={(_, d) => {
                                          const rawVal =
                                            d.value !== undefined && d.value !== null
                                              ? d.value
                                              : parseInt(d.displayValue ?? "0", 10);
                                          const v = clampInt(rawVal, 0, maxL);
                                          const next: [[string, string], [string, string], [string, string]] = [
                                            [...editClamp[0]] as [string, string],
                                            [...editClamp[1]] as [string, string],
                                            [...editClamp[2]] as [string, string]
                                          ];
                                          next[ax][side] = String(v);
                                          setEditClamp(next);
                                          if (v > editDeg[ax] && v <= Math.min(3, editNcp[ax] - 1)) {
                                            const nextDeg: [number, number, number] = [...editDeg];
                                            nextDeg[ax] = v;
                                            setEditDeg(nextDeg);
                                          }
                                          setHoveredClampFace({ axis: ax, side, layers: v });
                                        }}
                                      />
                                    </div>
                                  ))}
                                </div>
                              );
                            })}
                          </div>
                          <div className="hint-text" style={{ fontSize: 10.5, marginTop: 2 }}>
                            {Boolean(editParent) && editNesting === "rigid_translate"
                              ? "Rigid translate blocks cannot clamp faces (use Free ext for transition patches)."
                              : "0 Free · 1 Zero displacement · 2 Zero displacement & slope"}
                          </div>
                          {clampAllLayersWarning && (
                            <div className="hint-text" style={{ fontSize: 10.5, color: "#dc2626" }}>
                              Opposing clamps leave zero free CP layers along an axis.
                            </div>
                          )}
                          {clampDegreeWarning && (
                            <div className="hint-text" style={{ fontSize: 10.5, color: "#d97706" }}>
                              Clamp count exceeds max allowed degree (min(3, n_cp - 1)).
                            </div>
                          )}
                        </div>

                        {activeBlock && activeBlock.bind.kind === "patches" && (
                          <div className="field-stack" style={{ marginTop: 4 }}>
                            <div className="field-row" style={{ marginBottom: 2 }}>
                              <span className="field-label">Coverage Overlay</span>
                              <ToggleButton
                                size="small"
                                checked={showCoverage}
                                onClick={() => setShowCoverage((v) => !v)}
                              >
                                {showCoverage ? "Hide coverage" : "Show coverage"}
                              </ToggleButton>
                            </div>
                            {showCoverage && activeCoverageSummary && (
                              <div
                                className="hint-text"
                                style={{
                                  fontSize: 10.5,
                                  lineHeight: 1.35,
                                  padding: "4px 6px",
                                  borderRadius: 4,
                                  background: "var(--colorNeutralBackground3)"
                                }}
                              >
                                Inside: <strong>{activeCoverageSummary.counts.inside}</strong>
                                {" · "}Cut (valid):{" "}
                                <strong>{activeCoverageSummary.counts.outside_clamped}</strong>
                                {" · "}Invalid:{" "}
                                <strong
                                  style={{
                                    color:
                                      activeCoverageSummary.counts.outside_invalid > 0
                                        ? "#dc2626"
                                        : undefined
                                  }}
                                >
                                  {activeCoverageSummary.counts.outside_invalid}
                                </strong>
                                {activeCoverageSummary.overflowFaces.length > 0 && (
                                  <>
                                    {" "}
                                    ({activeCoverageSummary.overflowFaces.join(", ")})
                                  </>
                                )}
                                {activeCoverageSummary.stale && " · pending…"}
                                {!activeCoverageSummary.isAffine && " · curved cage"}
                              </div>
                            )}
                          </div>
                        )}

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
                                onChange={(v) => {
                                  const next = v as
                                    | "param_space"
                                    | "physical_additive"
                                    | "rigid_translate";
                                  setEditNesting(next);
                                  if (next === "rigid_translate") {
                                    setEditClamp([
                                      ["0", "0"],
                                      ["0", "0"],
                                      ["0", "0"]
                                    ]);
                                  }
                                }}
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
                          <span className="field-label">Bind Mode</span>
                          <FluentDropdown
                            ariaLabel="Edit Block Bind Mode"
                            style={{ width: 176 }}
                            value={editBindContainer ? "container" : "patches"}
                            options={BIND_MODE_OPTIONS}
                            onChange={(v) => setEditBindContainer(v === "container")}
                          />
                        </div>
                        {editBindContainer && (
                          <div className="hint-text" style={{ marginTop: -2, marginBottom: 4 }}>
                            Drives child FFD blocks only; no direct mesh vertices bound.
                          </div>
                        )}

                        {!editBindContainer && targetPatchOptions.length > 0 && (
                          <div className="field-stack">
                            <span className="field-label">Deforming Patches</span>
                            <div className="bounds-check-list" style={{ maxHeight: 128 }}>
                              {targetPatchOptions.map((opt) => {
                                const isBound = editBindPatches.includes(opt.value);
                                const isFreeExt = editBindFreeExt.includes(opt.value);
                                return (
                                  <div
                                    key={`etp-${opt.value}`}
                                    style={{
                                      display: "flex",
                                      alignItems: "center",
                                      justifyContent: "space-between",
                                      gap: 4
                                    }}
                                  >
                                    <Tooltip
                                      content={
                                        opt.isDeform
                                          ? `${opt.kind} / ${opt.motion}`
                                          : `Set motion to Deform in Boundary Conditions (${opt.kind} / ${opt.motion})`
                                      }
                                      relationship="label"
                                    >
                                      <Checkbox
                                        size="medium"
                                        label={opt.label}
                                        disabled={!opt.isDeform}
                                        checked={isBound}
                                        onChange={(_, d) => {
                                          const on = Boolean(d.checked);
                                          setEditBindPatches((prev) =>
                                            toggleItem(prev, opt.value, on)
                                          );
                                          if (!on) {
                                            setEditBindFreeExt((prev) =>
                                              prev.filter((x) => x !== opt.value)
                                            );
                                          }
                                        }}
                                      />
                                    </Tooltip>
                                    {isBound && (
                                      <Tooltip
                                        content="Allow vertices of this patch outside this FFD cage to follow volume IDWarp smoothly"
                                        relationship="label"
                                      >
                                        <ToggleButton
                                          size="small"
                                          appearance={isFreeExt ? "primary" : "subtle"}
                                          style={{ fontSize: 10.5, minHeight: 22, padding: "0 6px" }}
                                          checked={isFreeExt}
                                          onClick={() =>
                                            setEditBindFreeExt((prev) =>
                                              toggleItem(prev, opt.value, !isFreeExt)
                                            )
                                          }
                                        >
                                          Free ext
                                        </ToggleButton>
                                      </Tooltip>
                                    )}
                                  </div>
                                );
                              })}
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
                                const parsedClamp =
                                  Boolean(editParent) && editNesting === "rigid_translate"
                                    ? [
                                        [0, 0],
                                        [0, 0],
                                        [0, 0]
                                      ]
                                    : editClamp.map(([lo, hi]) => [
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
                                  bind: editBindContainer
                                    ? { kind: "container", targets: [] as string[] }
                                    : {
                                        kind: "patches",
                                        targets: [...editBindPatches],
                                        free_exterior: editBindFreeExt.filter((p) =>
                                          editBindPatches.includes(p)
                                        )
                                      }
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

              <div className="field-row" style={{ marginBottom: 8 }}>
                <span className="field-label">Gizmo Frame</span>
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
                        <FluentNumberInput
                          ariaLabel={`CP ${ax}`}
                          value={parseFloat(cpDraft[i]) || 0}
                          onChange={(v) => {
                            const next: [string, string, string] = [...cpDraft];
                            next[i] = String(v);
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
                          : getPatchKindColor(p.kind, p.motion, theme);
                      const disp = formatPatchDisplayName(z.name, p.name, app.zones);
                      const bcLabel = `${p.kind} / ${p.motion}`;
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
                            content="Edit patch kind, motion, periodicity, or clearances in Boundary Conditions"
                            relationship="label"
                          >
                            <span className="role-pill">{bcLabel}</span>
                          </Tooltip>
                        </div>
                      );
                    })}
                  </div>
                ))}
              </div>
              <div className="hint-text" style={{ marginTop: 4 }}>
                Edit patch kind, motion, periodicity, and clearances in Boundary Conditions.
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
