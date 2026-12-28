import { useEffect, useMemo, useRef, useState } from "react";
import { Button, Checkbox, Input, Spinner, Tooltip } from "@fluentui/react-components";
import {
  Checkmark16Regular,
  Dismiss16Regular,
  Edit16Regular,
  Eye16Regular,
  EyeOff16Regular,
  LockClosed16Regular,
  Search16Regular,
  SplitHorizontal16Regular,
  Target16Regular
} from "@fluentui/react-icons";
import { api } from "../../api/client";
import type {
  AppStatePayload,
  Mag2SurfaceBundle,
  ProjectionMode,
  RawPatchInfo,
  SelectedPatchRef,
  SurfaceColorMode,
  SurfaceRenderMode,
  TabCameraState,
  ThemeMode,
  ToolMode,
  ViewportContextTarget,
  VisibilityMode
} from "../../api/types";
import { formatPatchDisplayName, getPatchVisibility } from "../../state/store";
import { getPatchKindColor } from "../../theme/cadTheme";
import { getPatchColorCss, SceneView } from "../../viewport/SceneView";
import { FloatingMicaCard, FloatingMicaRail } from "../FloatingMicaCard";
import { ViewportCommandBar } from "./ViewportCommandBar";

export interface PatchRenameEditorProps {
  tabId: string;
  nodeId?: string;
  theme: ThemeMode;
  app: AppStatePayload | null;
  surface: Mag2SurfaceBundle | null;
  liveCoords: Record<number, Float32Array>;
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
  activePatchSelection: { zoneIndex: number; patchName: string } | null;
  evalMs: number;
  toastInfo: string | null;
  busy?: boolean;
  onToolMode: (m: ToolMode) => void;
  onRenderModeChange: (mode: SurfaceRenderMode) => void;
  onCameraChange: (cam: TabCameraState) => void;
  onFitView: () => void;
  onSelectPatch: (sel: { zoneIndex: number; patchName: string } | null) => void;
  onSetSurfaceMode: (key: string, mode: VisibilityMode) => void;
  onIsolatePatch: (zoneIndex: number, name: string) => void;
  onShowAllSurfaces: () => void;
  onViewportContextMenu: (target: ViewportContextTarget, x: number, y: number) => void;
  onPatchAction: (body: {
    zone_index: number;
    action:
      | "set_bc"
      | "rename_alias"
      | "batch_alias_prefix"
      | "merge_patches"
      | "split_patch"
      | "set_preserve";
    patch_names: string[];
    cgns_patches?: string[];
    raw_patch?: string;
    preserved?: boolean;
    role?: string;
    partner?: string;
    new_name?: string;
    prefix?: string;
  }) => Promise<boolean>;
}

function nextVis(m: VisibilityMode): VisibilityMode {
  return m === "solid" ? "ghost" : m === "ghost" ? "hidden" : "solid";
}

export function PatchRenameEditor(props: PatchRenameEditorProps) {
  const { app, surface, activePatchSelection, surfaceColorMode, theme, busy, nodeId } = props;
  const [search, setSearch] = useState("");
  const [editingKey, setEditingKey] = useState<string | null>(null);
  const [editingDraft, setEditingDraft] = useState("");
  const [savingKey, setSavingKey] = useState<string | null>(null);
  const [pinnedChecked, setPinnedChecked] = useState<SelectedPatchRef[]>([]);
  const [activeSelection, setActiveSelection] = useState<SelectedPatchRef[]>([]);
  const [selectionAnchor, setSelectionAnchor] = useState<SelectedPatchRef | null>(null);
  const [toolbarInput, setToolbarInput] = useState("");
  const [toolbarMode, setToolbarMode] = useState<"merge" | "prefix">("merge");
  const [listFocused, setListFocused] = useState(true);
  const [rawPatchesByZone, setRawPatchesByZone] = useState<Record<number, RawPatchInfo[]>>({});
  const rowRefs = useRef<Record<string, HTMLDivElement | null>>({});
  const panelRef = useRef<HTMLDivElement | null>(null);
  const editingCommittedRef = useRef<string | null>(null);

  const patchKey = (z: number, n: string) => `${z}:${n}`;
  const sameRef = (a: SelectedPatchRef, b: SelectedPatchRef) =>
    a.zoneIndex === b.zoneIndex && a.name === b.name;

  const batchSelected = useMemo<SelectedPatchRef[]>(() => {
    const out: SelectedPatchRef[] = [];
    const seen = new Set<string>();
    for (const r of [...pinnedChecked, ...activeSelection]) {
      const k = patchKey(r.zoneIndex, r.name);
      if (!seen.has(k)) {
        seen.add(k);
        out.push(r);
      }
    }
    return out;
  }, [pinnedChecked, activeSelection]);

  const setBatchSelected = (next: SelectedPatchRef[]) => {
    setPinnedChecked(next);
    setActiveSelection([]);
  };

  const orderedVisiblePatches = useMemo<SelectedPatchRef[]>(() => {
    const q = search.trim().toLowerCase();
    const out: SelectedPatchRef[] = [];
    for (const z of app?.zones ?? []) {
      for (const p of z.patches) {
        if (
          !q ||
          p.name.toLowerCase().includes(q) ||
          (p.cgns_patch ?? "").toLowerCase().includes(q) ||
          (p.cgns_patches ?? []).some((s) => s.toLowerCase().includes(q))
        ) {
          out.push({ zoneIndex: z.zone_index, name: p.name });
        }
      }
    }
    return out;
  }, [app?.zones, search]);

  const hasZones = Boolean(app && app.zones.length > 0);

  useEffect(() => {
    if (!hasZones || !app) {
      setRawPatchesByZone({});
      return;
    }
    const inlineMap: Record<number, RawPatchInfo[]> = {};
    let hasInline = false;
    for (const z of app.zones) {
      if (z.raw_patches && z.raw_patches.length > 0) {
        inlineMap[z.zone_index] = z.raw_patches;
        hasInline = true;
      }
    }
    if (hasInline) {
      setRawPatchesByZone(inlineMap);
      return;
    }
    let alive = true;
    api
      .fetchRawPatches(nodeId)
      .then((res) => {
        if (!alive) return;
        const map: Record<number, RawPatchInfo[]> = {};
        for (const z of res.zones) {
          map[z.zone_index] = z.raw_patches;
        }
        setRawPatchesByZone(map);
      })
      .catch(() => {
        if (alive) setRawPatchesByZone({});
      });
    return () => {
      alive = false;
    };
  }, [hasZones, app, nodeId]);

  useEffect(() => {
    const exists = (sel: SelectedPatchRef) =>
      Boolean(
        app?.zones.some(
          (z) =>
            z.zone_index === sel.zoneIndex && z.patches.some((p) => p.name === sel.name)
        )
      );
    setPinnedChecked((prev) => prev.filter(exists));
    setActiveSelection((prev) => prev.filter(exists));
  }, [app]);

  useEffect(() => {
    if (!activePatchSelection) return;
    const key = `patch:${activePatchSelection.zoneIndex}:${activePatchSelection.patchName}`;
    rowRefs.current[key]?.scrollIntoView?.({ block: "nearest" });
  }, [activePatchSelection]);

  // Windows Explorer keyboard navigation: F2 rename, ArrowUp/ArrowDown (+Shift range)
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      const el = document.activeElement as HTMLElement | null;
      if (el?.tagName === "INPUT" || el?.tagName === "TEXTAREA") return;
      if (e.key === "F2" && activePatchSelection) {
        const zone = app?.zones.find((z) => z.zone_index === activePatchSelection.zoneIndex);
        const patch = zone?.patches.find((p) => p.name === activePatchSelection.patchName);
        if (patch?.locked) return;
        e.preventDefault();
        const key = `patch:${activePatchSelection.zoneIndex}:${activePatchSelection.patchName}`;
        editingCommittedRef.current = null;
        setEditingKey(key);
        setEditingDraft(activePatchSelection.patchName);
        return;
      }
      if ((e.key === "ArrowDown" || e.key === "ArrowUp") && orderedVisiblePatches.length > 0) {
        e.preventDefault();
        const curIdx = activePatchSelection
          ? orderedVisiblePatches.findIndex(
              (r) =>
                r.zoneIndex === activePatchSelection.zoneIndex &&
                r.name === activePatchSelection.patchName
            )
          : -1;
        const delta = e.key === "ArrowDown" ? 1 : -1;
        const nextIdx =
          curIdx < 0
            ? e.key === "ArrowDown"
              ? 0
              : orderedVisiblePatches.length - 1
            : Math.max(0, Math.min(orderedVisiblePatches.length - 1, curIdx + delta));
        const target = orderedVisiblePatches[nextIdx];
        if (!target) return;
        if (e.shiftKey && selectionAnchor) {
          const aIdx = orderedVisiblePatches.findIndex((r) => sameRef(r, selectionAnchor));
          if (aIdx >= 0) {
            const lo = Math.min(aIdx, nextIdx);
            const hi = Math.max(aIdx, nextIdx);
            setActiveSelection(orderedVisiblePatches.slice(lo, hi + 1));
          } else {
            setActiveSelection([target]);
            setSelectionAnchor(target);
          }
        } else {
          setActiveSelection([target]);
          setSelectionAnchor(target);
        }
        props.onSelectPatch({ zoneIndex: target.zoneIndex, patchName: target.name });
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [activePatchSelection, app?.zones, orderedVisiblePatches, selectionAnchor, props]);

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

  const commitInlineRename = async (zoneIndex: number, oldName: string) => {
    const key = `patch:${zoneIndex}:${oldName}`;
    if (editingCommittedRef.current === key) return;
    editingCommittedRef.current = key;
    const nextName = editingDraft.trim();
    setEditingKey(null);
    if (!nextName || nextName === oldName) {
      editingCommittedRef.current = null;
      return;
    }
    setSavingKey(key);
    try {
      await props.onPatchAction({
        zone_index: zoneIndex,
        action: "rename_alias",
        patch_names: [oldName],
        new_name: nextName
      });
    } finally {
      editingCommittedRef.current = null;
      setSavingKey(null);
    }
  };

  const cancelInlineRename = () => {
    editingCommittedRef.current = editingKey;
    setEditingKey(null);
  };

  const toggleBatchPatch = (ref: SelectedPatchRef, checked: boolean) => {
    if (checked) {
      setPinnedChecked((prev) => (prev.some((p) => sameRef(p, ref)) ? prev : [...prev, ref]));
    } else {
      setPinnedChecked((prev) => prev.filter((p) => !sameRef(p, ref)));
      setActiveSelection((prev) => prev.filter((p) => !sameRef(p, ref)));
    }
  };

  const applyExplorerClick = (
    ref: SelectedPatchRef,
    mods: { shiftKey?: boolean; metaKey?: boolean; ctrlKey?: boolean }
  ) => {
    const isToggle = Boolean(mods.metaKey || mods.ctrlKey);
    if (mods.shiftKey && selectionAnchor) {
      const aIdx = orderedVisiblePatches.findIndex((r) => sameRef(r, selectionAnchor));
      const bIdx = orderedVisiblePatches.findIndex((r) => sameRef(r, ref));
      if (aIdx >= 0 && bIdx >= 0) {
        const lo = Math.min(aIdx, bIdx);
        const hi = Math.max(aIdx, bIdx);
        setActiveSelection(orderedVisiblePatches.slice(lo, hi + 1));
        props.onSelectPatch({ zoneIndex: ref.zoneIndex, patchName: ref.name });
        return;
      }
    }
    if (isToggle) {
      const already = activeSelection.some((r) => sameRef(r, ref));
      const next = already
        ? activeSelection.filter((r) => !sameRef(r, ref))
        : [...activeSelection, ref];
      setActiveSelection(next);
      setSelectionAnchor(ref);
      const last = next[next.length - 1];
      props.onSelectPatch(last ? { zoneIndex: last.zoneIndex, patchName: last.name } : null);
      return;
    }
    setActiveSelection([ref]);
    setSelectionAnchor(ref);
    props.onSelectPatch({ zoneIndex: ref.zoneIndex, patchName: ref.name });
  };

  const selectedPatchInfos = useMemo(() => {
    if (!app) return [];
    return batchSelected
      .map((sel) => {
        const z = app.zones.find((zi) => zi.zone_index === sel.zoneIndex);
        const p = z?.patches.find((pi) => pi.name === sel.name);
        return z && p ? { zone: z, patch: p } : null;
      })
      .filter((x): x is NonNullable<typeof x> => x !== null);
  }, [app, batchSelected]);

  const batchSameZone =
    batchSelected.length > 0 &&
    batchSelected.every((p) => p.zoneIndex === batchSelected[0].zoneIndex);
  const anySelectedLocked = selectedPatchInfos.some((x) => Boolean(x.patch.locked));
  const canMerge = batchSameZone && batchSelected.length >= 2 && !anySelectedLocked && !busy;
  const splittableTarget =
    selectedPatchInfos.length === 1 &&
    !selectedPatchInfos[0].patch.locked &&
    ((selectedPatchInfos[0].patch.cgns_patches?.length ?? 0) > 1 ||
      (selectedPatchInfos[0].patch.cgns_atoms?.length ?? 0) > 1)
      ? selectedPatchInfos[0]
      : null;
  const canSplit = Boolean(splittableTarget) && !busy;
  const canPrefix =
    batchSameZone &&
    batchSelected.length >= 1 &&
    !anySelectedLocked &&
    Boolean(toolbarInput.trim()) &&
    !busy;

  const handleMergeSelected = async () => {
    if (!canMerge || !app) return;
    const zoneIndex = batchSelected[0].zoneIndex;
    const zone = app.zones.find((z) => z.zone_index === zoneIndex);
    if (!zone) return;
    const cgnsSet: string[] = [];
    for (const sel of batchSelected) {
      const info = zone.patches.find((p) => p.name === sel.name);
      const srcs =
        info?.cgns_patches && info.cgns_patches.length > 0
          ? info.cgns_patches
          : [info?.cgns_patch || sel.name];
      for (const s of srcs) {
        if (!cgnsSet.includes(s)) cgnsSet.push(s);
      }
    }
    const newName = toolbarInput.trim() || batchSelected[0].name;
    const ok = await props.onPatchAction({
      zone_index: zoneIndex,
      action: "merge_patches",
      patch_names: batchSelected.map((p) => p.name),
      cgns_patches: cgnsSet,
      new_name: newName
    });
    if (ok) {
      setBatchSelected([]);
      setToolbarInput("");
    }
  };

  const handleSplitSelected = async () => {
    if (!splittableTarget) return;
    const ok = await props.onPatchAction({
      zone_index: splittableTarget.zone.zone_index,
      action: "split_patch",
      patch_names: [splittableTarget.patch.name]
    });
    if (ok) setBatchSelected([]);
  };

  const handleApplyPrefix = async () => {
    if (!canPrefix) return;
    const ok = await props.onPatchAction({
      zone_index: batchSelected[0].zoneIndex,
      action: "batch_alias_prefix",
      patch_names: batchSelected.map((p) => p.name),
      prefix: toolbarInput.trim()
    });
    if (ok) {
      setBatchSelected([]);
      setToolbarInput("");
    }
  };

  const highlightedPatches = useMemo<SelectedPatchRef[]>(() => {
    if (!listFocused) return [];
    if (batchSelected.length > 0) return batchSelected;
    if (activePatchSelection) {
      return [{ zoneIndex: activePatchSelection.zoneIndex, name: activePatchSelection.patchName }];
    }
    return [];
  }, [listFocused, batchSelected, activePatchSelection]);

  const query = search.trim().toLowerCase();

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
          theme={theme}
          surface={surface}
          liveCoords={props.liveCoords}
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
          surfaceColorMode={surfaceColorMode}
          cameraFitKey={props.cameraFitKey}
          ffdEditMode="deform"
          showFfd={false}
          showObstacles={false}
          globalSurfaceMode={props.globalSurfaceMode}
          surfaceModes={props.surfaceModes}
          hiddenKeys={props.hiddenKeys}
          selectedPatches={listFocused ? highlightedPatches : []}
          xrayUnselectedOnSelect={listFocused && highlightedPatches.length > 0}
          brushSelect={true}
          activePatchSelection={listFocused ? activePatchSelection : null}
          onEmptyViewportClick={() => {
            setListFocused(false);
            setActiveSelection([]);
            setSelectionAnchor(null);
            props.onSelectPatch(null);
          }}
          onSelectPatch={(sel) => {
            if (!sel) {
              setListFocused(false);
              setActiveSelection([]);
              setSelectionAnchor(null);
              props.onSelectPatch(null);
            } else {
              setListFocused(true);
              const ref = { zoneIndex: sel.zoneIndex, name: sel.patchName };
              setActiveSelection([ref]);
              setSelectionAnchor(ref);
              props.onSelectPatch(sel);
            }
          }}
          onSelectPatches={(patches, additive) => {
            if (!additive) {
              if (patches.length === 0) {
                setListFocused(false);
                setActiveSelection([]);
                setSelectionAnchor(null);
                props.onSelectPatch(null);
                return;
              }
              setListFocused(true);
              setActiveSelection(patches);
              setSelectionAnchor(patches[patches.length - 1]);
            } else {
              setListFocused(true);
              setActiveSelection((prev) => {
                const next = [...prev];
                for (const p of patches) {
                  if (!next.some((x) => sameRef(x, p))) next.push(p);
                }
                return next;
              });
            }
            if (patches.length > 0) {
              props.onSelectPatch({
                zoneIndex: patches[0].zoneIndex,
                patchName: patches[0].name
              });
            }
          }}
          onTogglePatchSelection={(patch) => {
            setActiveSelection((prev) => {
              const exists = prev.some((x) => sameRef(x, patch));
              const next = exists ? prev.filter((x) => !sameRef(x, patch)) : [...prev, patch];
              const last = next[next.length - 1];
              props.onSelectPatch(last ? { zoneIndex: last.zoneIndex, patchName: last.name } : null);
              return next;
            });
            setSelectionAnchor(patch);
          }}
          toolMode={props.toolMode}
          selection={
            listFocused && activePatchSelection
              ? {
                  kind: "patch",
                  zoneIndex: activePatchSelection.zoneIndex,
                  name: activePatchSelection.patchName
                }
              : { kind: "none" }
          }
          constraints={[]}
          anyViolated={false}
          showFfdControls={false}
          initialCamera={props.initialCamera}
          onCameraChange={props.onCameraChange}
          onToolMode={props.onToolMode}
          onViewportContextMenu={props.onViewportContextMenu}
          lastPick={null}
          evalMs={props.evalMs}
          toastInfo={props.toastInfo}
        />

        <div
          ref={panelRef}
          onMouseDown={() => setListFocused(true)}
          style={{ display: "contents" }}
        >
        <FloatingMicaRail railLabel="Patch Manager Panels" width={346}>
          <FloatingMicaCard title="Manage Patches" defaultOpen={true} highlighted>
            {!hasZones || !app ? (
              <div className="hint-text">Connect an upstream mesh to manage boundary patches.</div>
            ) : (
              <>
                {/* Stationary Top Toolbar — never shifts or jumps */}
                <div className="patch-mgr-toolbar">
                  <div className="patch-mgr-toolbar-row">
                    <Button
                      size="small"
                      appearance={toolbarMode === "merge" ? "primary" : "secondary"}
                      className={toolbarMode === "merge" ? "fluent-cta-btn" : undefined}
                      style={{ flex: 1 }}
                      disabled={!canMerge}
                      onClick={() => {
                        setToolbarMode("merge");
                        void handleMergeSelected();
                      }}
                    >
                      Merge
                    </Button>
                    <Button
                      size="small"
                      appearance="secondary"
                      icon={<SplitHorizontal16Regular />}
                      disabled={!canSplit}
                      onClick={() => void handleSplitSelected()}
                    >
                      Split
                    </Button>
                    <Button
                      size="small"
                      appearance={toolbarMode === "prefix" ? "primary" : "secondary"}
                      disabled={!batchSameZone || batchSelected.length === 0 || anySelectedLocked}
                      onClick={() => {
                        if (toolbarMode === "prefix" && toolbarInput.trim()) {
                          void handleApplyPrefix();
                        } else {
                          setToolbarMode("prefix");
                        }
                      }}
                    >
                      Prefix
                    </Button>
                  </div>
                  <div className="path-row">
                    <Input
                      size="small"
                      style={{ flex: 1 }}
                      disabled={batchSelected.length === 0 || anySelectedLocked}
                      placeholder={
                        toolbarMode === "merge"
                          ? "Merged patch name..."
                          : "Prefix (e.g. blade_)..."
                      }
                      value={toolbarInput}
                      onChange={(_, d) => setToolbarInput(d.value)}
                      onKeyDown={(e) => {
                        if (e.key === "Enter") {
                          if (toolbarMode === "merge") void handleMergeSelected();
                          else void handleApplyPrefix();
                        }
                      }}
                    />
                    <Button
                      size="small"
                      appearance="subtle"
                      icon={<Dismiss16Regular />}
                      disabled={batchSelected.length === 0}
                      aria-label="Clear selection"
                      onClick={() => setBatchSelected([])}
                    />
                  </div>
                  <Input
                    size="small"
                    style={{ width: "100%" }}
                    placeholder="Filter patches..."
                    contentBefore={<Search16Regular />}
                    value={search}
                    onChange={(_, d) => setSearch(d.value)}
                  />
                </div>

                <div className="mica-patch-list mica-scroll-fade">
                  {app.zones.map((z) => {
                    const filtered = z.patches.filter(
                      (p) =>
                        !query ||
                        p.name.toLowerCase().includes(query) ||
                        (p.cgns_patch ?? "").toLowerCase().includes(query) ||
                        (p.cgns_patches ?? []).some((s) => s.toLowerCase().includes(query))
                    );
                    if (filtered.length === 0) return null;
                    return (
                      <div key={z.zone_index} style={{ marginBottom: 6 }}>
                        {app.zones.length > 1 && (
                          <div className="insp-subtitle" style={{ marginTop: 2 }}>
                            {z.name}
                          </div>
                        )}
                        {filtered.map((p) => {
                          const key = `patch:${z.zone_index}:${p.name}`;
                          const isSel =
                            activePatchSelection?.zoneIndex === z.zone_index &&
                            activePatchSelection?.patchName === p.name;
                          const isEditing = editingKey === key;
                          const isSaving = savingKey === key;
                          const isLocked = Boolean(p.locked);
                          const isChecked = batchSelected.some(
                            (b) => b.zoneIndex === z.zone_index && b.name === p.name
                          );
                          const isMerged = (p.cgns_patches?.length ?? 0) > 1;
                          const flatIdx = flatPatchIndexMap.get(`${z.zone_index}:${p.name}`) ?? 0;
                          const swatchColor =
                            surfaceColorMode === "patch"
                              ? getPatchColorCss(flatIdx, theme)
                              : getPatchKindColor(p.kind, p.motion, theme);
                          const disp = formatPatchDisplayName(z.name, p.name, app.zones);
                          const vis = getPatchVisibility(
                            props.globalSurfaceMode,
                            props.surfaceModes,
                            z.zone_index,
                            p.name,
                            props.hiddenKeys
                          );
                          return (
                            <div
                              key={key}
                              ref={(el) => {
                                rowRefs.current[key] = el;
                              }}
                              className={`tree-row ${isSel || activeSelection.some((r) => r.zoneIndex === z.zone_index && r.name === p.name) ? (listFocused ? "selected" : "selected unfocused") : ""}`}
                              style={{ paddingLeft: 2 }}
                              onClick={(e) => {
                                setListFocused(true);
                                applyExplorerClick(
                                  { zoneIndex: z.zone_index, name: p.name },
                                  { shiftKey: e.shiftKey, metaKey: e.metaKey, ctrlKey: e.ctrlKey }
                                );
                              }}
                              onDoubleClick={(e) => {
                                e.stopPropagation();
                                if (isLocked) return;
                                editingCommittedRef.current = null;
                                setEditingKey(key);
                                setEditingDraft(p.name);
                              }}
                            >
                              <span className="tree-label">
                                <Checkbox
                                  size="medium"
                                  disabled={isLocked}
                                  checked={isChecked}
                                  onClick={(e) => e.stopPropagation()}
                                  onChange={(_, d) =>
                                    toggleBatchPatch(
                                      { zoneIndex: z.zone_index, name: p.name },
                                      Boolean(d.checked)
                                    )
                                  }
                                />
                                <span className="role-swatch" style={{ background: swatchColor }} />
                                {isEditing ? (
                                  <input
                                    className="tree-inline-input"
                                    autoFocus
                                    value={editingDraft}
                                    onClick={(e) => e.stopPropagation()}
                                    onChange={(e) => setEditingDraft(e.target.value)}
                                    onKeyDown={(e) => {
                                      e.stopPropagation();
                                      if (e.key === "Enter") {
                                        void commitInlineRename(z.zone_index, p.name);
                                      } else if (e.key === "Escape") {
                                        cancelInlineRename();
                                      }
                                    }}
                                    onBlur={() => void commitInlineRename(z.zone_index, p.name)}
                                  />
                                ) : (
                                  <>
                                    <span
                                      className="tree-label-text"
                                      title={
                                        isMerged
                                          ? `${p.name} (${p.cgns_patches?.join(" + ")})`
                                          : p.cgns_patch && p.cgns_patch !== p.name
                                            ? `${p.name} (CGNS: ${p.cgns_patch})`
                                            : p.name
                                      }
                                    >
                                      {disp.name}
                                    </span>
                                    {disp.zoneTag && (
                                      <span className="zone-tag-muted">{disp.zoneTag}</span>
                                    )}
                                  </>
                                )}
                              </span>

                              <span className="tree-actions">
                                {isSaving ? (
                                  <Spinner size="tiny" />
                                ) : isEditing ? (
                                  <>
                                    <button
                                      type="button"
                                      className="vis-btn"
                                      title="Save Alias"
                                      onMouseDown={(e) => {
                                        e.preventDefault();
                                        e.stopPropagation();
                                        void commitInlineRename(z.zone_index, p.name);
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
                                        e.stopPropagation();
                                        cancelInlineRename();
                                      }}
                                    >
                                      <Dismiss16Regular />
                                    </button>
                                  </>
                                ) : (
                                  <>
                                    {isLocked && (
                                      <Tooltip content="Preserved raw patch (locked)" relationship="label">
                                        <span className="vis-btn" style={{ cursor: "default" }}>
                                          <LockClosed16Regular />
                                        </span>
                                      </Tooltip>
                                    )}
                                    <Tooltip content="Isolate patch" relationship="label">
                                      <button
                                        type="button"
                                        className="vis-btn"
                                        aria-label={`Isolate ${p.name}`}
                                        onClick={(e) => {
                                          e.stopPropagation();
                                          props.onSelectPatch({
                                            zoneIndex: z.zone_index,
                                            patchName: p.name
                                          });
                                          props.onIsolatePatch(z.zone_index, p.name);
                                        }}
                                      >
                                        <Target16Regular />
                                      </button>
                                    </Tooltip>
                                    {!isLocked && (
                                      <Tooltip content="Rename" relationship="label">
                                        <button
                                          type="button"
                                          className="vis-btn"
                                          aria-label={`Rename ${p.name}`}
                                          onClick={(e) => {
                                            e.stopPropagation();
                                            setEditingKey(key);
                                            setEditingDraft(p.name);
                                          }}
                                        >
                                          <Edit16Regular />
                                        </button>
                                      </Tooltip>
                                    )}
                                    <button
                                      type="button"
                                      className={`vis-btn mode-${vis}`}
                                      title={`Visibility: ${vis}`}
                                      onClick={(e) => {
                                        e.stopPropagation();
                                        props.onSetSurfaceMode(key, nextVis(vis));
                                      }}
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
                          );
                        })}
                      </div>
                    );
                  })}
                </div>
              </>
            )}
          </FloatingMicaCard>

          <FloatingMicaCard title="Raw Patches" defaultOpen={false}>
            {!hasZones || !app ? (
              <div className="hint-text">Connect a CGNS mesh to inspect raw boundary patches.</div>
            ) : (
              <div className="mica-scroll-list mica-scroll-fade">
                {app.zones.map((z) => {
                  const raws = rawPatchesByZone[z.zone_index] ?? [];
                  if (raws.length === 0) return null;
                  return (
                    <div key={`raw-z-${z.zone_index}`} style={{ marginBottom: 6 }}>
                      {app.zones.length > 1 && (
                        <div className="insp-subtitle" style={{ marginTop: 2 }}>
                          {z.name}
                        </div>
                      )}
                      {raws.map((raw) => {
                        const ownerName =
                          raw.owned_by ||
                          z.patches.find(
                            (p) =>
                              p.name === raw.name ||
                              p.cgns_patch === raw.name ||
                              (p.cgns_patches ?? []).includes(raw.name)
                          )?.name ||
                          "";
                        const isRawSel =
                          Boolean(ownerName) &&
                          activePatchSelection?.zoneIndex === z.zone_index &&
                          activePatchSelection?.patchName === ownerName;
                        const totalShared = raw.overlaps.reduce(
                          (acc, ov) => acc + ov.shared_faces,
                          0
                        );
                        return (
                          <div
                            key={`raw-${z.zone_index}-${raw.name}`}
                            className={`raw-section-row ${isRawSel ? "selected" : ""}`}
                            style={{ cursor: ownerName ? "pointer" : "default" }}
                            onClick={() => {
                              if (!ownerName) return;
                              const ref = { zoneIndex: z.zone_index, name: ownerName };
                              setActiveSelection([ref]);
                              setSelectionAnchor(ref);
                              props.onSelectPatch({ zoneIndex: z.zone_index, patchName: ownerName });
                            }}
                          >
                            <div className="raw-section-top">
                              <span
                                className="tree-label-text"
                                style={{ flex: 1 }}
                                title={ownerName ? `${raw.name} → ${ownerName}` : raw.name}
                              >
                                {raw.name}
                              </span>
                              {ownerName && ownerName !== raw.name && (
                                <span className="zone-tag-muted">{ownerName}</span>
                              )}
                            </div>
                            {totalShared > 0 && (
                              <div className="raw-section-meta" style={{ paddingLeft: 0 }}>
                                <Tooltip
                                  content={raw.overlaps
                                    .map((ov) => `${ov.patch} (${ov.shared_faces} shared faces)`)
                                    .join(", ")}
                                  relationship="label"
                                >
                                  <span className="status-badge warn">Overlap: {totalShared}</span>
                                </Tooltip>
                              </div>
                            )}
                          </div>
                        );
                      })}
                    </div>
                  );
                })}
              </div>
            )}
          </FloatingMicaCard>
        </FloatingMicaRail>
        </div>
      </div>
    </div>
  );
}
