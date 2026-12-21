import { useEffect, useState } from "react";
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
  Label,
  Select
} from "@fluentui/react-components";
import {
  Add16Regular,
  Delete16Regular,
  FolderOpen16Regular
} from "@fluentui/react-icons";
import { api } from "../api/client";

export interface MeshImportDialogProps {
  open: boolean;
  hasExistingConfig: boolean;
  importing: boolean;
  onClose: () => void;
  onImport: (params: { paths: string[]; unit: string; append: boolean }) => void;
}

const SUPPORTED_UNITS = [
  { value: "m", label: "Meters (m)" },
  { value: "cm", label: "Centimeters (cm)" },
  { value: "mm", label: "Millimeters (mm)" },
  { value: "in", label: "Inches (in)" }
];

export function MeshImportDialog(props: MeshImportDialogProps) {
  const [paths, setPaths] = useState<string[]>([""]);
  const [unit, setUnit] = useState<string>("m");
  const [append, setAppend] = useState<boolean>(false);
  const [pickerNote, setPickerNote] = useState<string | null>(null);
  const [picking, setPicking] = useState<boolean>(false);

  useEffect(() => {
    if (props.open) {
      setPaths([""]);
      setPickerNote(null);
      setAppend(false);
    }
  }, [props.open]);

  const handleBrowse = async () => {
    setPicking(true);
    setPickerNote(null);
    try {
      const res = await api.pickPath({
        mode: "open_file",
        title: "Select CGNS Mesh File(s)",
        extensions: ["cgns"],
        multiple: true
      });
      if (res.available === false) {
        setPickerNote(res.error || "Native file picker unavailable; enter path(s) below.");
        return;
      }
      if (!res.cancelled && res.paths.length > 0) {
        setPaths((prev) => {
          const existing = prev.map((p) => p.trim()).filter(Boolean);
          const merged = [...existing];
          for (const p of res.paths) {
            if (!merged.includes(p)) merged.push(p);
          }
          return merged.length > 0 ? merged : [""];
        });
      }
    } catch (err) {
      setPickerNote(err instanceof Error ? err.message : String(err));
    } finally {
      setPicking(false);
    }
  };

  const validPaths = paths.map((p) => p.trim()).filter(Boolean);

  return (
    <Dialog
      open={props.open}
      onOpenChange={(_, data) => {
        if (!data.open) props.onClose();
      }}
    >
      <DialogSurface style={{ maxWidth: 540, width: "92vw" }}>
        <DialogBody>
          <DialogTitle>Import CGNS Mesh</DialogTitle>
          <DialogContent>
            <div className="field-stack" style={{ marginBottom: 10 }}>
              <div className="field-row" style={{ marginBottom: 2 }}>
                <Label size="small" weight="semibold">
                  Mesh File Path(s) (.cgns)
                </Label>
                <div style={{ display: "flex", gap: 6 }}>
                  <Button
                    size="small"
                    appearance="secondary"
                    icon={<FolderOpen16Regular />}
                    disabled={picking}
                    onClick={() => void handleBrowse()}
                  >
                    {picking ? "Browsing..." : "Browse..."}
                  </Button>
                  <Button
                    size="small"
                    appearance="subtle"
                    icon={<Add16Regular />}
                    onClick={() => setPaths((prev) => [...prev, ""])}
                  >
                    Add Row
                  </Button>
                </div>
              </div>

              {paths.map((p, idx) => (
                <div key={idx} className="path-row" style={{ marginBottom: 4 }}>
                  <Input
                    size="small"
                    style={{ flex: 1 }}
                    placeholder="path/to/mesh.cgns"
                    value={p}
                    onChange={(_, d) =>
                      setPaths((prev) => prev.map((item, i) => (i === idx ? d.value : item)))
                    }
                  />
                  {paths.length > 1 && (
                    <Button
                      size="small"
                      appearance="subtle"
                      icon={<Delete16Regular />}
                      aria-label="Remove path"
                      onClick={() => setPaths((prev) => prev.filter((_, i) => i !== idx))}
                    />
                  )}
                </div>
              ))}

              {pickerNote && (
                <div className="hint-text" style={{ color: "var(--cad-warn)" }}>
                  {pickerNote}
                </div>
              )}
              <div className="hint-text">
                Multi-zone CGNS files are discovered automatically. All patches default to Free (FR) role.
              </div>
            </div>

            <div className="field-row" style={{ marginTop: 10 }}>
              <Label size="small" htmlFor="mesh-import-unit">
                Length Unit
              </Label>
              <Select
                id="mesh-import-unit"
                size="small"
                style={{ width: 180 }}
                value={unit}
                onChange={(_, d) => setUnit(d.value)}
              >
                {SUPPORTED_UNITS.map((u) => (
                  <option key={u.value} value={u.value}>
                    {u.label}
                  </option>
                ))}
              </Select>
            </div>

            <div style={{ marginTop: 8 }}>
              <Checkbox
                size="medium"
                label="Append to existing zones"
                disabled={!props.hasExistingConfig}
                checked={props.hasExistingConfig && append}
                onChange={(_, d) => setAppend(Boolean(d.checked))}
              />
            </div>
          </DialogContent>
          <DialogActions>
            <Button size="small" appearance="secondary" onClick={props.onClose}>
              Cancel
            </Button>
            <Button
              size="small"
              appearance="primary"
              disabled={props.importing || validPaths.length === 0}
              onClick={() =>
                props.onImport({
                  paths: validPaths,
                  unit,
                  append: props.hasExistingConfig && append
                })
              }
            >
              {props.importing ? "Importing..." : `Import (${validPaths.length})`}
            </Button>
          </DialogActions>
        </DialogBody>
      </DialogSurface>
    </Dialog>
  );
}
