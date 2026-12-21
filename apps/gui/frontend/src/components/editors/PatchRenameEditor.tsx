import { useEffect, useMemo, useRef, useState } from "react";
import { Button, Checkbox, Input, Select } from "@fluentui/react-components";
import { Eye16Regular, EyeOff16Regular, Search16Regular } from "@fluentui/react-icons";
import type {
  AppStatePayload,
  Mag2SurfaceBundle,
  SelectedPatchRef,
  SurfaceRenderMode,
  TabCameraState,
  ThemeMode,
  ToolMode,
  ViewportContextTarget,
  VisibilityMode
} from "../../api/types";
import { getPatchVisibility } from "../../state/store";
import { PATCH_ROLE_META } from "../../theme/cadTheme";
import { SceneView } from "../../viewport/SceneView";
import { ViewportCommandBar } from "./ViewportCommandBar";

export interface PatchRenameEditorProps {
  tabId: string;
  theme: ThemeMode;
  app: AppStatePayload | null;
  surface: Mag2SurfaceBundle | null;
  liveCoords: Record<number, Float32Array>;
  renderMode: SurfaceRenderMode;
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
  onCycleRenderMode: () => void;
  onCameraChange: (cam: TabCameraState) => void;
  onFitView: () => void;
  onSelectPatch: (sel: { zoneIndex: number; patchName: string } | null) => void;
  onSetSurfaceMode: (key: string, mode: VisibilityMode) => void;
  onShowAllSurfaces: () => void;
  onViewportContextMenu: (target: ViewportContextTarget, x: number, y: number) => void;
  onPatchAction: (body: {
    zone_index: number;
    action: "set_role" | "rename_alias" | "batch_alias_prefix";
    patch_names: string[];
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
  const { app, surface, activePatchSelection, busy } = props;
  const [search, setSearch] = useState("");
  const [aliasDraft, setAliasDraft] = useState("");
  const [roleDraft, setRoleDraft] = useState("free");
  const [partnerDraft, setPartnerDraft] = useState("");
  const [batchSelected, setBatchSelected] = useState<SelectedPatchRef[]>([]);
  const [batchRole, setBatchRole] = useState("moving");
  const [batchPrefix, setBatchPrefix] = useState("patch_");
  const rowRefs = useRef<Record<string, HTMLDivElement | null>>({});

  const activeZone = useMemo(() => {
    if (!app || !activePatchSelection) return null;
    return app.zones.find((z) => z.zone_index === activePatchSelection.zoneIndex) ?? null;
  }, [app, activePatchSelection]);

  const activePatch = useMemo(() => {
    if (!activeZone || !activePatchSelection) return null;
    return activeZone.patches.find((p) => p.name === activePatchSelection.patchName) ?? null;
  }, [activeZone, activePatchSelection]);

  useEffect(() => {
    if (!activePatch) return;
    setAliasDraft(activePatch.name);
    setRoleDraft(activePatch.role);
    setPartnerDraft(activePatch.partner ?? "");
  }, [activePatch]);

  // Auto-scroll highlighted patch row into view on 3D pick or selection change
  useEffect(() => {
    if (!activePatchSelection) return;
    const key = `patch:${activePatchSelection.zoneIndex}:${activePatchSelection.patchName}`;
    const el = rowRefs.current[key];
    el?.scrollIntoView?.({ block: "nearest" });
  }, [activePatchSelection]);

  // Prune stale patch names from batchSelected after rename or mesh reload
  useEffect(() => {
    if (!app) {
      setBatchSelected((prev) => (prev.length === 0 ? prev : []));
      return;
    }
    const validKeys = new Set<string>();
    for (const z of app.zones) {
      for (const p of z.patches) {
        validKeys.add(`${z.zone_index}:${p.name}`);
      }
    }
    setBatchSelected((prev) => {
      const next = prev.filter((item) => validKeys.has(`${item.zoneIndex}:${item.name}`));
      return next.length === prev.length ? prev : next;
    });
  }, [app]);

  const toggleBatchPatch = (ref: SelectedPatchRef, checked: boolean) => {
    setBatchSelected((prev) => {
      const exists = prev.some((p) => p.zoneIndex === ref.zoneIndex && p.name === ref.name);
      if (checked) return exists ? prev : [...prev, ref];
      return prev.filter((p) => !(p.zoneIndex === ref.zoneIndex && p.name === ref.name));
    });
  };

  const query = search.trim().toLowerCase();
  const batchSameZone =
    batchSelected.length > 0 &&
    batchSelected.every((p) => p.zoneIndex === batchSelected[0].zoneIndex);

  return (
    <div className="editor-workspace">
      <div className="editor-viewport-col">
        <ViewportCommandBar
          toolMode={props.toolMode}
          renderMode={props.renderMode}
          showMeasureTool={false}
          onToolMode={props.onToolMode}
          onCycleRenderMode={props.onCycleRenderMode}
          onFitView={props.onFitView}
          rightSlot={
            <Button size="small" appearance="subtle" onClick={props.onShowAllSurfaces}>
              Show All
            </Button>
          }
        />

        <div className="editor-viewport-stage">
          <SceneView
            tabKey={props.tabId}
            theme={props.theme}
            surface={surface}
            liveCoords={props.liveCoords}
            obstacles={{}}
            refGeom={[]}
            ffd={null}
            cpCoords={[]}
            sliceData={null}
            sliceEnabled={false}
            renderMode={props.renderMode}
            cameraFitKey={props.cameraFitKey}
            ffdEditMode="deform"
            showFfd={false}
            showObstacles={false}
            globalSurfaceMode={props.globalSurfaceMode}
            surfaceModes={props.surfaceModes}
            hiddenKeys={props.hiddenKeys}
            selectedPatches={
              activePatchSelection
                ? [{ zoneIndex: activePatchSelection.zoneIndex, name: activePatchSelection.patchName }]
                : []
            }
            activePatchSelection={activePatchSelection}
            onSelectPatch={props.onSelectPatch}
            toolMode={props.toolMode}
            selection={
              activePatchSelection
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
            onCycleRenderMode={props.onCycleRenderMode}
            onViewportContextMenu={props.onViewportContextMenu}
            lastPick={null}
            evalMs={props.evalMs}
            toastInfo={props.toastInfo}
          />
        </div>
      </div>

      {/* Right Side STAR-CCM+ Patch Inspector */}
      <aside className="side-panel right-panel" style={{ width: 344, minWidth: 344 }}>
        <div className="panel-header">
          <span>Patch Rename &amp; Roles</span>
        </div>

        <div className="panel-scroll">
          {!app || app.zones.length === 0 ? (
            <div className="hint-text" style={{ padding: 8 }}>
              Import a mesh first to inspect and label boundary patches.
            </div>
          ) : (
            <>
              {activePatch && activeZone ? (
                <div className="insp-card highlighted">
                  <div className="insp-header">
                    <span>Selected Patch</span>
                    <span className="role-pill">
                      {(PATCH_ROLE_META[activePatch.role] ?? PATCH_ROLE_META.free).label}
                    </span>
                  </div>
                  <div className="kv-grid" style={{ marginBottom: 8 }}>
                    <span className="kv-k">Zone</span>
                    <span className="kv-v">{activeZone.name}</span>
                    <span className="kv-k">CGNS Source Name</span>
                    <span className="kv-v">{activePatch.cgns_patch || activePatch.name}</span>
                  </div>

                  <div className="field-stack">
                    <span className="field-label">Display Alias</span>
                    <div className="path-row">
                      <Input
                        size="small"
                        style={{ flex: 1 }}
                        value={aliasDraft}
                        onChange={(_, d) => setAliasDraft(d.value)}
                        onKeyDown={(e) => {
                          if (
                            e.key === "Enter" &&
                            aliasDraft.trim() &&
                            aliasDraft.trim() !== activePatch.name
                          ) {
                            props.onPatchAction({
                              zone_index: activeZone.zone_index,
                              action: "rename_alias",
                              patch_names: [activePatch.name],
                              new_name: aliasDraft.trim()
                            });
                          }
                        }}
                      />
                      <Button
                        size="small"
                        appearance="secondary"
                        disabled={busy || !aliasDraft.trim() || aliasDraft.trim() === activePatch.name}
                        onClick={() =>
                          props.onPatchAction({
                            zone_index: activeZone.zone_index,
                            action: "rename_alias",
                            patch_names: [activePatch.name],
                            new_name: aliasDraft.trim()
                          })
                        }
                      >
                        Rename
                      </Button>
                    </div>
                  </div>

                  <div className="insp-subtitle">Semantic Role</div>
                  <div className="role-card-list">
                    {Object.entries(PATCH_ROLE_META).map(([roleId, meta]) => {
                      const active = roleDraft === roleId;
                      return (
                        <button
                          key={roleId}
                          type="button"
                          className={`role-option-card ${active ? "selected" : ""}`}
                          onClick={() => setRoleDraft(roleId)}
                        >
                          <span className="role-swatch" style={{ background: meta.color, height: 18 }} />
                          <span className="role-option-text">
                            <span className="role-option-title">{meta.label}</span>
                            <span className="role-option-desc">{meta.description}</span>
                          </span>
                        </button>
                      );
                    })}
                  </div>

                  {roleDraft === "periodic" && (
                    <div className="field-row" style={{ marginTop: 6 }}>
                      <span className="field-label">Periodic Partner</span>
                      <Select
                        size="small"
                        style={{ width: 155 }}
                        value={partnerDraft}
                        onChange={(_, d) => setPartnerDraft(d.value)}
                      >
                        <option value="">(select partner)</option>
                        {activeZone.patches
                          .filter((other) => other.name !== activePatch.name)
                          .map((other) => (
                            <option key={other.name} value={other.name}>
                              {other.name}
                            </option>
                          ))}
                      </Select>
                    </div>
                  )}

                  <Button
                    size="small"
                    appearance="primary"
                    style={{ width: "100%", marginTop: 8 }}
                    disabled={busy}
                    onClick={() =>
                      props.onPatchAction({
                        zone_index: activeZone.zone_index,
                        action: "set_role",
                        patch_names: [activePatch.name],
                        role: roleDraft,
                        partner: roleDraft === "periodic" ? partnerDraft : ""
                      })
                    }
                  >
                    Apply Role ({(PATCH_ROLE_META[roleDraft] ?? PATCH_ROLE_META.free).label})
                  </Button>
                </div>
              ) : (
                <div className="insp-card">
                  <div className="hint-text">
                    Left-click any surface face in the 3D viewport or choose a patch below to edit its alias and deformation role.
                  </div>
                </div>
              )}

              {/* Batch operations */}
              {batchSelected.length > 0 && (
                <div className="insp-card">
                  <div className="insp-header">
                    <span>Batch Edit ({batchSelected.length} checked)</span>
                    <Button size="small" appearance="subtle" onClick={() => setBatchSelected([])}>
                      Clear
                    </Button>
                  </div>
                  {batchSameZone ? (
                    <>
                      <div className="field-row">
                        <span className="field-label">Batch Role</span>
                        <div style={{ display: "flex", gap: 4 }}>
                          <Select
                            size="small"
                            style={{ width: 130 }}
                            value={batchRole}
                            onChange={(_, d) => setBatchRole(d.value)}
                          >
                            {Object.entries(PATCH_ROLE_META).map(([id, meta]) => (
                              <option key={id} value={id}>
                                {meta.label}
                              </option>
                            ))}
                          </Select>
                          <Button
                            size="small"
                            appearance="primary"
                            disabled={busy}
                            onClick={async () => {
                              const ok = await props.onPatchAction({
                                zone_index: batchSelected[0].zoneIndex,
                                action: "set_role",
                                patch_names: batchSelected.map((p) => p.name),
                                role: batchRole
                              });
                              if (ok) setBatchSelected([]);
                            }}
                          >
                            Apply
                          </Button>
                        </div>
                      </div>
                      <div className="field-row" style={{ marginBottom: 0 }}>
                        <span className="field-label">Alias Prefix</span>
                        <div style={{ display: "flex", gap: 4 }}>
                          <Input
                            size="small"
                            style={{ width: 130 }}
                            value={batchPrefix}
                            onChange={(_, d) => setBatchPrefix(d.value)}
                          />
                          <Button
                            size="small"
                            appearance="secondary"
                            disabled={busy || !batchPrefix.trim()}
                            onClick={async () => {
                              const ok = await props.onPatchAction({
                                zone_index: batchSelected[0].zoneIndex,
                                action: "batch_alias_prefix",
                                patch_names: batchSelected.map((p) => p.name),
                                prefix: batchPrefix.trim()
                              });
                              if (ok) setBatchSelected([]);
                            }}
                          >
                            Rename
                          </Button>
                        </div>
                      </div>
                    </>
                  ) : (
                    <div className="hint-text">Select patches within a single zone for batch editing.</div>
                  )}
                </div>
              )}

              {/* Searchable Patch List */}
              <div className="insp-card">
                <div className="insp-header">
                  <span>All Boundary Patches</span>
                </div>
                <div style={{ marginBottom: 6 }}>
                  <Input
                    size="small"
                    style={{ width: "100%" }}
                    placeholder="Filter patches..."
                    contentBefore={<Search16Regular />}
                    value={search}
                    onChange={(_, d) => setSearch(d.value)}
                  />
                </div>
                {app.zones.map((z) => {
                  const filtered = z.patches.filter(
                    (p) =>
                      !query ||
                      p.name.toLowerCase().includes(query) ||
                      (p.cgns_patch ?? "").toLowerCase().includes(query) ||
                      (PATCH_ROLE_META[p.role]?.label ?? p.role).toLowerCase().includes(query)
                  );
                  if (filtered.length === 0) return null;
                  return (
                    <div key={z.zone_index} style={{ marginBottom: 6 }}>
                      <div className="insp-subtitle" style={{ marginTop: 4 }}>
                        {z.name}
                      </div>
                      {filtered.map((p) => {
                        const isSel =
                          activePatchSelection?.zoneIndex === z.zone_index &&
                          activePatchSelection?.patchName === p.name;
                        const isChecked = batchSelected.some(
                          (b) => b.zoneIndex === z.zone_index && b.name === p.name
                        );
                        const meta = PATCH_ROLE_META[p.role] ?? PATCH_ROLE_META.free;
                        const key = `patch:${z.zone_index}:${p.name}`;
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
                            className={`tree-row ${isSel ? "selected" : ""}`}
                            style={{ paddingLeft: 2 }}
                            onClick={() =>
                              props.onSelectPatch({ zoneIndex: z.zone_index, patchName: p.name })
                            }
                          >
                            <span className="tree-label">
                              <Checkbox
                                size="medium"
                                checked={isChecked}
                                onClick={(e) => e.stopPropagation()}
                                onChange={(_, d) =>
                                  toggleBatchPatch(
                                    { zoneIndex: z.zone_index, name: p.name },
                                    Boolean(d.checked)
                                  )
                                }
                              />
                              <span className="role-swatch" style={{ background: meta.color }} />
                              <span className="tree-label-text">{p.name}</span>
                            </span>
                            <span className="tree-actions">
                              <span className="role-pill">{meta.label}</span>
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
        </div>
      </aside>
    </div>
  );
}
