import { useEffect, useMemo, useRef, useState } from "react";
import { Input } from "@fluentui/react-components";
import { Search16Regular } from "@fluentui/react-icons";
import type { WorkflowNodeKind } from "../api/types";
import { FadeScalePresence } from "../theme/fluentMotion";
import { NODE_CATALOG } from "./nodeCatalog";
import { renderNodeIcon } from "./WorkflowNode";

export interface QuickInsertPopoverProps {
  open: boolean;
  anchor: { x: number; y: number } | null;
  onClose: () => void;
  onReturnFocus?: () => void;
  onPick: (kind: WorkflowNodeKind) => void;
}

const POPOVER_WIDTH = 280;
const POPOVER_MAX_HEIGHT = 336;

/**
 * Simulink-style inline quick-insert popover anchored at canvas double-click coordinates.
 * Single-line Fluent rows with Files-style left vertical accent indicator and smooth scroll fade.
 */
export function QuickInsertPopover(props: QuickInsertPopoverProps) {
  const { open, anchor, onClose, onReturnFocus, onPick } = props;
  const [query, setQuery] = useState("");
  const [activeIdx, setActiveIdx] = useState(0);
  const [scrolledTop, setScrolledTop] = useState(false);
  const containerRef = useRef<HTMLDivElement | null>(null);
  const inputRef = useRef<HTMLInputElement | null>(null);
  const listRef = useRef<HTMLDivElement | null>(null);
  const lastAnchorRef = useRef<{ x: number; y: number } | null>(null);

  if (anchor) {
    lastAnchorRef.current = anchor;
  }
  const effectiveAnchor = anchor ?? lastAnchorRef.current;

  const matches = useMemo(() => {
    const raw = query.trim().toLowerCase();
    if (!raw) return NODE_CATALOG;
    const tokens = raw.split(/[\s_]+/).filter(Boolean);
    const scored = NODE_CATALOG.map((item) => {
      const title = item.title.toLowerCase();
      const cat = item.category.toLowerCase();
      const desc = item.description.toLowerCase();
      const kind = item.kind.toLowerCase().replace(/_/g, " ");
      const kw = item.keywords.join(" ").toLowerCase();
      const haystack = `${title} ${kind} ${cat} ${kw} ${desc}`;
      if (!tokens.every((tok) => haystack.includes(tok))) {
        return { item, score: 0 };
      }
      let score = 1;
      if (title.startsWith(raw)) score = 5;
      else if (title.includes(raw)) score = 4;
      else if (kw.includes(raw) || kind.includes(raw)) score = 3;
      else if (tokens.every((tok) => title.includes(tok) || kw.includes(tok))) score = 2;
      return { item, score };
    })
      .filter((entry) => entry.score > 0)
      .sort((a, b) => b.score - a.score);
    return scored.map((entry) => entry.item);
  }, [query]);

  const closeAndReturnFocus = () => {
    // Return focus synchronously before unmount so Tabster never falls back to the File menu trigger.
    onReturnFocus?.();
    onClose();
  };

  useEffect(() => {
    if (!open) return;
    setQuery("");
    setActiveIdx(0);
    setScrolledTop(false);
    if (listRef.current) listRef.current.scrollTop = 0;
    const id = window.requestAnimationFrame(() => {
      inputRef.current?.focus();
    });
    return () => window.cancelAnimationFrame(id);
  }, [open, anchor?.x, anchor?.y]);

  useEffect(() => {
    setActiveIdx((prev) => (matches.length === 0 ? 0 : Math.min(prev, matches.length - 1)));
    setScrolledTop(false);
    if (listRef.current) listRef.current.scrollTop = 0;
  }, [matches.length, query]);

  useEffect(() => {
    if (!open) return;
    const handlePointerDown = (e: MouseEvent) => {
      if (containerRef.current && !containerRef.current.contains(e.target as Node)) {
        closeAndReturnFocus();
      }
    };
    const handleKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") {
        e.preventDefault();
        closeAndReturnFocus();
      }
    };
    window.addEventListener("mousedown", handlePointerDown);
    window.addEventListener("keydown", handleKey);
    return () => {
      window.removeEventListener("mousedown", handlePointerDown);
      window.removeEventListener("keydown", handleKey);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [open]);

  const clampedPos = useMemo(() => {
    if (!effectiveAnchor) return { left: 24, top: 72 };
    const vw = typeof window !== "undefined" ? window.innerWidth : 1280;
    const vh = typeof window !== "undefined" ? window.innerHeight : 800;
    const left = Math.max(12, Math.min(effectiveAnchor.x, vw - POPOVER_WIDTH - 12));
    const top = Math.max(12, Math.min(effectiveAnchor.y, vh - POPOVER_MAX_HEIGHT - 12));
    return { left, top };
  }, [effectiveAnchor]);

  const commit = (kind: WorkflowNodeKind) => {
    onPick(kind);
    closeAndReturnFocus();
  };

  return (
    <FadeScalePresence visible={open && anchor !== null} unmountOnExit>
      <div
        ref={containerRef}
        className="quick-insert-popover mica-surface"
        style={{ left: clampedPos.left, top: clampedPos.top, width: POPOVER_WIDTH }}
        onDoubleClick={(e) => e.stopPropagation()}
      >
        <div className="quick-insert-input-wrap">
          <Input
            ref={inputRef}
            size="medium"
            className="quick-insert-input"
            placeholder="Insert component..."
            contentBefore={<Search16Regular className="quick-insert-search-icon" />}
            value={query}
            onChange={(_, d) => {
              setQuery(d.value);
              setActiveIdx(0);
            }}
            onKeyDown={(e) => {
              if (e.key === "ArrowDown") {
                e.preventDefault();
                if (matches.length > 0) setActiveIdx((prev) => (prev + 1) % matches.length);
              } else if (e.key === "ArrowUp") {
                e.preventDefault();
                if (matches.length > 0) {
                  setActiveIdx((prev) => (prev - 1 + matches.length) % matches.length);
                }
              } else if (e.key === "Enter") {
                e.preventDefault();
                const target = matches[activeIdx] ?? matches[0];
                if (target) commit(target.kind);
              } else if (e.key === "Escape") {
                e.preventDefault();
                closeAndReturnFocus();
              }
            }}
          />
        </div>

        <div
          ref={listRef}
          className="quick-insert-list"
          data-scrolled-top={scrolledTop ? "true" : "false"}
          role="listbox"
          aria-label="Matching Components"
          onScroll={(e) => setScrolledTop(e.currentTarget.scrollTop > 1)}
        >
          {matches.length === 0 ? (
            <div className="quick-insert-empty">No matching components</div>
          ) : (
            matches.map((spec, idx) => (
              <button
                key={spec.kind}
                type="button"
                role="option"
                aria-selected={idx === activeIdx}
                className={`quick-insert-item ${idx === activeIdx ? "active" : ""}`}
                onMouseEnter={() => setActiveIdx(idx)}
                onClick={() => commit(spec.kind)}
              >
                <span className="quick-insert-icon">{renderNodeIcon(spec.kind)}</span>
                <span className="quick-insert-title">{spec.title}</span>
              </button>
            ))
          )}
        </div>
      </div>
    </FadeScalePresence>
  );
}
