import { useState } from "react";
import {
  Badge,
  Button,
  Dialog,
  DialogActions,
  DialogBody,
  DialogContent,
  DialogSurface,
  DialogTitle,
  Input,
  Select
} from "@fluentui/react-components";
import { Add16Regular, FolderOpen16Regular } from "@fluentui/react-icons";
import { api } from "../../api/client";
import type { ZoneInfo } from "../../api/types";

export interface MeshAssemblyDialogProps {
  open: boolean;
  zones: ZoneInfo[];
  busy?: boolean;
  onClose: () => void;
  onAppendMesh: (params: { paths: string[]; unit: string; append: boolean }) => void;
}

export function MeshAssemblyDialog(props: MeshAssemblyDialogProps) {
  const { zones, busy } = props;
  const [appendPath, setAppendPath] = useState("");
  const [unit, setUnit] = useState("m");
  const [pickerNote, setPickerNote] = useState<string | null>(null);

  const handleBrowse = async () => {
    setPickerNote(null);
    try {
      const res = await api.pickPath({
        mode: "open_file",
        title: "Select CGNS Mesh File to Append",
        extensions: ["cgns"],
        multiple: true
      });
      if (res.available === false) {
        setPickerNote(res.error || "Native file picker unavailable; enter path manually.");
        return;
      }
      if (!res.cancelled && res.paths.length > 0) {
        if (res.paths.length === 1) {
          setAppendPath(res.paths[0]);
        } else {
          props.onAppendMesh({ paths: res.paths, unit, append: zones.length > 0 });
        }
      }
    } catch (err) {
      setPickerNote(err instanceof Error ? err.message : String(err));
    }
  };

  return (
    <Dialog
      open={props.open}
      onOpenChange={(_, data) => {
        if (!data.open) props.onClose();
      }}
    >
      <DialogSurface className="mica-dialog-surface" style={{ maxWidth: 580, width: "92vw" }}>
        <DialogBody>
          <DialogTitle>Mesh Assembly — Zones ({zones.length})</DialogTitle>
          <DialogContent>
            {zones.length === 0 ? (
              <div className="hint-text" style={{ marginBottom: 12 }}>
                No mesh zones loaded yet. Append a CGNS file below or use Import Mesh.
              </div>
            ) : (
              <div className="cad-table-wrap" style={{ marginBottom: 12 }}>
                <table className="cad-table">
                  <thead>
                    <tr>
                      <th>Zone</th>
                      <th>Nodes</th>
                      <th>Cells</th>
                      <th>Patches</th>
                      <th>State</th>
                    </tr>
                  </thead>
                  <tbody>
                    {zones.map((z) => (
                      <tr key={z.zone_index} title={z.source_path ?? ""}>
                        <td>{z.name}</td>
                        <td>{z.n_nodes.toLocaleString()}</td>
                        <td>{z.n_cells.toLocaleString()}</td>
                        <td>{z.patches.length}</td>
                        <td>
                          {z.transformed ? (
                            <Badge size="small" appearance="tint" color="warning">
                              Transformed
                            </Badge>
                          ) : (
                            <Badge size="small" appearance="tint" color="success">
                              Baseline
                            </Badge>
                          )}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}

            <div className="field-stack">
              <span className="field-label">Append CGNS Zone File</span>
              <div className="path-row">
                <Input
                  size="small"
                  style={{ flex: 1 }}
                  placeholder="path/to/additional_zone.cgns"
                  value={appendPath}
                  onChange={(_, d) => setAppendPath(d.value)}
                />
                <Button
                  size="small"
                  appearance="secondary"
                  icon={<FolderOpen16Regular />}
                  onClick={() => void handleBrowse()}
                >
                  Browse...
                </Button>
              </div>
            </div>

            <div className="field-row" style={{ marginTop: 8 }}>
              <span className="field-label">Length Unit</span>
              <Select
                size="small"
                style={{ width: 150 }}
                value={unit}
                onChange={(_, d) => setUnit(d.value)}
              >
                <option value="m">Meters (m)</option>
                <option value="cm">Centimeters (cm)</option>
                <option value="mm">Millimeters (mm)</option>
                <option value="in">Inches (in)</option>
              </Select>
            </div>

            {pickerNote && (
              <div className="hint-text" style={{ color: "var(--cad-warn)", marginTop: 4 }}>
                {pickerNote}
              </div>
            )}
          </DialogContent>
          <DialogActions>
            <Button size="small" appearance="secondary" onClick={props.onClose}>
              Close
            </Button>
            <Button
              size="small"
              appearance="primary"
              icon={<Add16Regular />}
              disabled={busy || !appendPath.trim()}
              onClick={() => {
                props.onAppendMesh({
                  paths: [appendPath.trim()],
                  unit,
                  append: zones.length > 0
                });
                setAppendPath("");
              }}
            >
              {zones.length > 0 ? "Append Zone" : "Import Zone"}
            </Button>
          </DialogActions>
        </DialogBody>
      </DialogSurface>
    </Dialog>
  );
}
