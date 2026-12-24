import { useMemo, useRef, useState } from "react";
import { Button, Tooltip } from "@fluentui/react-components";
import {
  ChevronDown12Regular,
  ChevronRight12Regular,
  Organization16Regular
} from "@fluentui/react-icons";
import type { FFDBlockInfo } from "../api/types";

export interface FfdHierarchyTreeProps {
  blocks: FFDBlockInfo[];
  activeBlockIndex: number;
  soloActiveFfd?: boolean;
  onSelectBlock: (index: number) => void;
  onToggleSolo?: (solo: boolean) => void;
}

interface TreeNode {
  block: FFDBlockInfo;
  children: TreeNode[];
}

function buildTree(blocks: FFDBlockInfo[]): TreeNode[] {
  const map = new Map<string, TreeNode>();
  for (const b of blocks) {
    map.set(b.name, { block: b, children: [] });
  }
  const roots: TreeNode[] = [];
  for (const b of blocks) {
    const node = map.get(b.name)!;
    const p = b.parent ? map.get(b.parent) : undefined;
    if (p && p !== node) {
      p.children.push(node);
    } else {
      roots.push(node);
    }
  }
  return roots;
}

function targetSummary(b: FFDBlockInfo): string {
  if (b.container_only) return "Container Only";
  const parts: string[] = [];
  if (b.target_zones && b.target_zones.length > 0) {
    parts.push(b.target_zones.join(", "));
  }
  if (b.target_patches && b.target_patches.length > 0) {
    parts.push(b.target_patches.join(", "));
  }
  return parts.length > 0 ? parts.join(" · ") : "Auto (AABB)";
}

export function FfdHierarchyTree(props: FfdHierarchyTreeProps) {
  const [open, setOpen] = useState(false);
  const [align, setAlign] = useState<"left" | "right">("left");
  const wrapRef = useRef<HTMLDivElement | null>(null);
  const roots = useMemo(() => buildTree(props.blocks), [props.blocks]);
  if (props.blocks.length === 0) return null;

  const handleToggle = () => {
    if (!open && wrapRef.current) {
      const rect = wrapRef.current.getBoundingClientRect();
      setAlign(rect.left + 320 <= window.innerWidth - 12 ? "left" : "right");
    }
    setOpen((v) => !v);
  };

  const renderNode = (node: TreeNode, depth: number) => {
    const b = node.block;
    const isAct = b.index === props.activeBlockIndex;
    const tSum = targetSummary(b);
    return (
      <div key={b.name}>
        <button
          type="button"
          className={`ffd-htree-row ${isAct ? "active" : ""}`}
          style={{ paddingLeft: 8 + depth * 14 }}
          onClick={() => props.onSelectBlock(b.index)}
          title={`${b.name} (${b.dim}D, ${b.n_cp.join("×")}) — ${tSum}`}
        >
          <span className={`ffd-htree-dim dim-${b.dim}`}>{b.dim}D</span>
          <span className="ffd-htree-name">{b.name}</span>
          <span className="ffd-htree-target">{tSum}</span>
        </button>
        {node.children.map((ch) => renderNode(ch, depth + 1))}
      </div>
    );
  };

  const triggerBtn = (
    <Button
      size="small"
      appearance="subtle"
      icon={<Organization16Regular />}
      onClick={handleToggle}
      aria-expanded={open}
      aria-label="FFD Hierarchy"
    >
      {open ? <ChevronDown12Regular /> : <ChevronRight12Regular />}
      <span style={{ marginLeft: 2 }}>Tree</span>
    </Button>
  );

  return (
    <div ref={wrapRef} className="ffd-htree-wrap">
      {open ? (
        triggerBtn
      ) : (
        <Tooltip
          content="Toggle compact FFD hierarchy tree"
          relationship="label"
          positioning="below"
        >
          {triggerBtn}
        </Tooltip>
      )}
      {open && (
        <div
          className={`ffd-htree-popover acrylic-popover align-${align}`}
          role="tree"
          aria-label="FFD Hierarchy Tree"
        >
          <div className="ffd-htree-hdr">
            <span>FFD Hierarchy ({props.blocks.length})</span>
            {props.onToggleSolo && props.blocks.length > 1 && (
              <Button
                size="small"
                appearance="subtle"
                onClick={() => props.onToggleSolo?.(!props.soloActiveFfd)}
              >
                {props.soloActiveFfd ? "Show All" : "Solo Active"}
              </Button>
            )}
          </div>
          <div className="ffd-htree-list">{roots.map((r) => renderNode(r, 0))}</div>
        </div>
      )}
    </div>
  );
}
