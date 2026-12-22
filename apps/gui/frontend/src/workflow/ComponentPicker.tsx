import { useEffect, useMemo, useState } from "react";
import {
  Badge,
  Button,
  Dialog,
  DialogBody,
  DialogContent,
  DialogSurface,
  DialogTitle,
  Input
} from "@fluentui/react-components";
import { Dismiss16Regular, Search16Regular } from "@fluentui/react-icons";
import type { WorkflowNodeKind } from "../api/types";
import { NODE_CATALOG, type NodeCatalogEntry } from "./nodeCatalog";
import { renderNodeIcon } from "./WorkflowNode";

export interface ComponentPickerProps {
  open: boolean;
  onClose: () => void;
  onPick: (kind: WorkflowNodeKind) => void;
}

const CATEGORIES: NodeCatalogEntry["category"][] = [
  "Mesh Setup",
  "Parameterization",
  "Deformation & Constraints"
];

export function ComponentPicker(props: ComponentPickerProps) {
  const [query, setQuery] = useState("");

  useEffect(() => {
    if (props.open) setQuery("");
  }, [props.open]);

  const filtered = useMemo(() => {
    const q = query.trim().toLowerCase();
    if (!q) return NODE_CATALOG;
    return NODE_CATALOG.filter(
      (item) =>
        item.title.toLowerCase().includes(q) ||
        item.description.toLowerCase().includes(q) ||
        item.category.toLowerCase().includes(q) ||
        item.kind.toLowerCase().includes(q)
    );
  }, [query]);

  return (
    <Dialog
      open={props.open}
      onOpenChange={(_, data) => {
        if (!data.open) props.onClose();
      }}
    >
      <DialogSurface className="mica-dialog-surface" style={{ maxWidth: 640, width: "92vw" }}>
        <DialogBody>
          <DialogTitle
            action={
              <Button
                appearance="subtle"
                size="small"
                aria-label="Close Component Picker"
                icon={<Dismiss16Regular />}
                onClick={props.onClose}
              />
            }
          >
            Add Workflow Component
          </DialogTitle>
          <DialogContent>
            <div style={{ marginBottom: 10 }}>
              <Input
                autoFocus
                size="medium"
                style={{ width: "100%" }}
                placeholder="Search components (e.g. Import Mesh, Patch Rename, FFD, Deform)..."
                contentBefore={<Search16Regular />}
                value={query}
                onChange={(_, d) => setQuery(d.value)}
              />
            </div>

            <div className="picker-scroll">
              {CATEGORIES.map((cat) => {
                const items = filtered.filter((i) => i.category === cat);
                if (items.length === 0) return null;
                return (
                  <div key={cat} className="picker-section">
                    <div className="picker-section-title">{cat}</div>
                    <div className="picker-grid">
                      {items.map((item) => (
                        <button
                          key={item.kind}
                          type="button"
                          className="picker-item-card"
                          onClick={() => {
                            props.onPick(item.kind);
                            props.onClose();
                          }}
                        >
                          <div className="picker-item-top">
                            <span className="picker-item-icon">{renderNodeIcon(item.kind)}</span>
                            <span className="picker-item-title">{item.title}</span>
                            {item.opensDialog && (
                              <Badge size="small" appearance="tint" color="informative">
                                Dialog
                              </Badge>
                            )}
                          </div>
                          <div className="picker-item-desc">{item.description}</div>
                        </button>
                      ))}
                    </div>
                  </div>
                );
              })}
              {filtered.length === 0 && (
                <div className="hint-text" style={{ textAlign: "center", padding: 20 }}>
                  No matching components.
                </div>
              )}
            </div>
          </DialogContent>
        </DialogBody>
      </DialogSurface>
    </Dialog>
  );
}
