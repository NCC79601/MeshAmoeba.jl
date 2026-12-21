import { useEffect, useRef, useState } from "react";
import type { WsStatus } from "../api/types";

export interface MenuBarProps {
  wsStatus: WsStatus;
  evalMs: number;
  anyViolated: boolean;
  hasConfig: boolean;
  hasFfd: boolean;
  onOpenConfig: () => void;
  onSaveConfig: () => void;
  onExport: () => void;
  onPickPoint: () => void;
  onPickFace: () => void;
  onCreateDefaultFfd: () => void;
  onResetCps: () => void;
  onToggleWireframe: () => void;
  onToggleFfd: () => void;
  onToggleObstacles: () => void;
  onToggleSlice: () => void;
  onRunVolume: () => void;
  onOpenStress: () => void;
  onResetAlpha: () => void;
}

type MenuKey = "file" | "geometry" | "ffd" | "view" | "diagnostics" | null;

export function MenuBar(props: MenuBarProps) {
  const [openMenu, setOpenMenu] = useState<MenuKey>(null);
  const barRef = useRef<HTMLDivElement | null>(null);

  useEffect(() => {
    const onDocClick = (ev: MouseEvent) => {
      if (barRef.current && !barRef.current.contains(ev.target as Node)) {
        setOpenMenu(null);
      }
    };
    window.addEventListener("mousedown", onDocClick);
    return () => window.removeEventListener("mousedown", onDocClick);
  }, []);

  const act = (fn: () => void) => {
    setOpenMenu(null);
    fn();
  };

  const wsClass =
    props.wsStatus === "connected" ? "ok" : props.wsStatus === "connecting" ? "warn" : "err";

  return (
    <header className="menubar" ref={barRef}>
      <div className="menu-left">
        <div className="brand-mark">
          <span className="brand-dot" />
          MeshAmoeba Studio
        </div>

        <div className="menu-item">
          <button
            className={`menu-trigger ${openMenu === "file" ? "open" : ""}`}
            onClick={() => setOpenMenu(openMenu === "file" ? null : "file")}
          >
            File
          </button>
          {openMenu === "file" && (
            <div className="menu-dropdown">
              <button className="menu-action" onClick={() => act(props.onOpenConfig)}>
                Load Config...
              </button>
              <button className="menu-action" disabled={!props.hasConfig} onClick={() => act(props.onSaveConfig)}>
                Save Config...
              </button>
              <div className="menu-sep" />
              <button className="menu-action" disabled={!props.hasConfig} onClick={() => act(props.onExport)}>
                Export CGNS / VTK...
              </button>
            </div>
          )}
        </div>

        <div className="menu-item">
          <button
            className={`menu-trigger ${openMenu === "geometry" ? "open" : ""}`}
            onClick={() => setOpenMenu(openMenu === "geometry" ? null : "geometry")}
          >
            Geometry
          </button>
          {openMenu === "geometry" && (
            <div className="menu-dropdown">
              <button className="menu-action" onClick={() => act(props.onPickPoint)}>
                Pick Point on Surface
              </button>
              <button className="menu-action" onClick={() => act(props.onPickFace)}>
                Pick Face on Surface
              </button>
            </div>
          )}
        </div>

        <div className="menu-item">
          <button
            className={`menu-trigger ${openMenu === "ffd" ? "open" : ""}`}
            onClick={() => setOpenMenu(openMenu === "ffd" ? null : "ffd")}
          >
            FFD
          </button>
          {openMenu === "ffd" && (
            <div className="menu-dropdown">
              <button className="menu-action" disabled={!props.hasConfig} onClick={() => act(props.onCreateDefaultFfd)}>
                Create Default Box FFD
              </button>
              <button className="menu-action" disabled={!props.hasFfd} onClick={() => act(props.onResetCps)}>
                Reset Control Points
              </button>
            </div>
          )}
        </div>

        <div className="menu-item">
          <button
            className={`menu-trigger ${openMenu === "view" ? "open" : ""}`}
            onClick={() => setOpenMenu(openMenu === "view" ? null : "view")}
          >
            View
          </button>
          {openMenu === "view" && (
            <div className="menu-dropdown">
              <button className="menu-action" onClick={() => act(props.onToggleWireframe)}>
                Toggle Wireframe
              </button>
              <button className="menu-action" onClick={() => act(props.onToggleFfd)}>
                Toggle FFD Lattice
              </button>
              <button className="menu-action" onClick={() => act(props.onToggleObstacles)}>
                Toggle Obstacles
              </button>
              <button className="menu-action" onClick={() => act(props.onToggleSlice)}>
                Toggle Volume Slice
              </button>
            </div>
          )}
        </div>

        <div className="menu-item">
          <button
            className={`menu-trigger ${openMenu === "diagnostics" ? "open" : ""}`}
            onClick={() => setOpenMenu(openMenu === "diagnostics" ? null : "diagnostics")}
          >
            Diagnostics
          </button>
          {openMenu === "diagnostics" && (
            <div className="menu-dropdown">
              <button className="menu-action" disabled={!props.hasConfig} onClick={() => act(props.onRunVolume)}>
                Run Volume IDWarp &amp; Quality
              </button>
              <button className="menu-action" disabled={!props.hasConfig} onClick={() => act(props.onOpenStress)}>
                Perturbation Stress Test...
              </button>
            </div>
          )}
        </div>
      </div>

      <div className="menu-right">
        <span className={`status-pill ${wsClass}`}>
          <span className="dot" />
          WS {props.wsStatus}
        </span>
        <span className="status-pill">{props.evalMs.toFixed(1)} ms</span>
        <span className={`status-pill ${props.anyViolated ? "err" : "ok"}`}>
          {props.anyViolated ? "VIOLATED" : "FEASIBLE"}
        </span>
        <button className="btn" disabled={!props.hasConfig} onClick={props.onResetAlpha}>
          Reset
        </button>
      </div>
    </header>
  );
}
