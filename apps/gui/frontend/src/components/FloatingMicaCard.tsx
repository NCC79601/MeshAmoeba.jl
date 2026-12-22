import { useCallback, useEffect, useRef, useState, type CSSProperties, type ReactNode } from "react";
import { Dropdown, Option } from "@fluentui/react-components";
import { ChevronDown16Regular, ChevronRight16Regular } from "@fluentui/react-icons";
import { CollapsePresence } from "../theme/fluentMotion";

export interface FluentDropdownOption {
  value: string;
  label: string;
  disabled?: boolean;
}

export interface FluentDropdownProps {
  value: string;
  options: FluentDropdownOption[];
  placeholder?: string;
  ariaLabel?: string;
  disabled?: boolean;
  className?: string;
  style?: CSSProperties;
  onChange: (value: string) => void;
}

/**
 * True Fluent UI v9 Dropdown replacing native OS <select> everywhere.
 * Renders an Acrylic portal listbox with Files-style left vertical accent indicator.
 */
export function FluentDropdown(props: FluentDropdownProps) {
  const { value, options, placeholder = "Select...", ariaLabel, disabled, className = "", style } =
    props;
  const activeOption = options.find((o) => o.value === value);
  const displayValue = activeOption ? activeOption.label : "";

  return (
    <Dropdown
      size="small"
      aria-label={ariaLabel}
      placeholder={placeholder}
      disabled={disabled}
      value={displayValue}
      selectedOptions={value !== "" && activeOption ? [value] : []}
      className={`fluent-dd ${className}`.trim()}
      style={style}
      listbox={{ className: "acrylic-listbox" }}
      positioning={{
        position: "below",
        align: "start",
        fallbackPositions: ["above-start", "below-end", "above-end"]
      }}
      onOptionSelect={(_, data) => {
        if (typeof data.optionValue === "string") {
          props.onChange(data.optionValue);
        }
      }}
    >
      {options.map((opt) => (
        <Option
          key={opt.value}
          value={opt.value}
          text={opt.label}
          disabled={opt.disabled}
          className="fluent-dd-option"
        >
          {opt.label}
        </Option>
      ))}
    </Dropdown>
  );
}

export interface FloatingMicaRailProps {
  children: ReactNode;
  width?: number;
  railLabel?: string;
}

/**
 * Floating left Acrylic rail overlaid on a full-bleed viewport.
 * Renders a custom draggable overlay scrollbar (zero width shift), forwards wheel
 * scroll over inter-card gaps, and applies a top-only fade mask strictly when scrolled.
 */
export function FloatingMicaRail(props: FloatingMicaRailProps) {
  const { width = 320, railLabel = "Inspector Panels" } = props;
  const railRef = useRef<HTMLElement | null>(null);
  const stackRef = useRef<HTMLDivElement | null>(null);
  const [scrolledTop, setScrolledTop] = useState(false);
  const [thumb, setThumb] = useState<{ visible: boolean; top: number; height: number }>({
    visible: false,
    top: 0,
    height: 0
  });
  const dragRef = useRef<{ startY: number; startScrollTop: number } | null>(null);

  const syncScrollMetrics = useCallback(() => {
    const el = stackRef.current;
    if (!el) return;
    const { scrollTop, scrollHeight, clientHeight } = el;
    setScrolledTop(scrollTop > 1);
    const overflow = scrollHeight - clientHeight;
    if (overflow <= 2 || clientHeight <= 24) {
      setThumb((prev) => (prev.visible ? { visible: false, top: 0, height: 0 } : prev));
      return;
    }
    const trackH = Math.max(16, clientHeight - 16);
    const thumbH = Math.max(28, Math.round((clientHeight / scrollHeight) * trackH));
    const maxTop = Math.max(1, trackH - thumbH);
    const top = Math.round((scrollTop / overflow) * maxTop);
    setThumb((prev) =>
      prev.visible && Math.abs(prev.top - top) < 0.5 && Math.abs(prev.height - thumbH) < 0.5
        ? prev
        : { visible: true, top, height: thumbH }
    );
  }, []);

  useEffect(() => {
    const el = stackRef.current;
    if (!el) return;
    syncScrollMetrics();
    const ro = new ResizeObserver(() => syncScrollMetrics());
    ro.observe(el);
    const mo = new MutationObserver(() => syncScrollMetrics());
    mo.observe(el, { childList: true, subtree: true });
    return () => {
      ro.disconnect();
      mo.disconnect();
    };
  }, [syncScrollMetrics]);

  // Forward wheel events over empty gaps between cards to the rail stack so the 3D canvas does not zoom.
  useEffect(() => {
    const rail = railRef.current;
    const stack = stackRef.current;
    if (!rail || !stack) return;
    const onWheel = (e: WheelEvent) => {
      if (stack.scrollHeight <= stack.clientHeight + 2) return;
      const target = e.target as HTMLElement | null;
      if (target && target !== rail && target !== stack) {
        // Let nested scrollable lists inside cards handle their own wheel if they can scroll.
        let cur: HTMLElement | null = target;
        while (cur && cur !== stack) {
          const style = window.getComputedStyle(cur);
          const canScrollY =
            (style.overflowY === "auto" || style.overflowY === "scroll") &&
            cur.scrollHeight > cur.clientHeight + 2;
          if (canScrollY) {
            const atTop = cur.scrollTop <= 0 && e.deltaY < 0;
            const atBottom = cur.scrollTop + cur.clientHeight >= cur.scrollHeight - 1 && e.deltaY > 0;
            if (!atTop && !atBottom) return;
          }
          cur = cur.parentElement;
        }
      }
      e.preventDefault();
      e.stopPropagation();
      const delta = e.deltaMode === 1 ? e.deltaY * 16 : e.deltaY;
      stack.scrollTop += delta;
      syncScrollMetrics();
    };
    rail.addEventListener("wheel", onWheel, { passive: false });
    return () => rail.removeEventListener("wheel", onWheel);
  }, [syncScrollMetrics]);

  useEffect(() => {
    const onMove = (e: PointerEvent) => {
      const drag = dragRef.current;
      const el = stackRef.current;
      if (!drag || !el) return;
      const overflow = el.scrollHeight - el.clientHeight;
      const trackH = Math.max(16, el.clientHeight - 16);
      const thumbH = Math.max(28, Math.round((el.clientHeight / el.scrollHeight) * trackH));
      const maxTop = Math.max(1, trackH - thumbH);
      const dy = e.clientY - drag.startY;
      el.scrollTop = Math.max(0, Math.min(overflow, drag.startScrollTop + (dy / maxTop) * overflow));
      syncScrollMetrics();
    };
    const onUp = () => {
      dragRef.current = null;
    };
    window.addEventListener("pointermove", onMove);
    window.addEventListener("pointerup", onUp);
    return () => {
      window.removeEventListener("pointermove", onMove);
      window.removeEventListener("pointerup", onUp);
    };
  }, [syncScrollMetrics]);

  return (
    <aside ref={railRef} className="mica-rail" style={{ width }} aria-label={railLabel}>
      <div
        ref={stackRef}
        className="mica-rail-stack"
        data-scrolled-top={scrolledTop ? "true" : "false"}
        onScroll={syncScrollMetrics}
      >
        {props.children}
      </div>
      {thumb.visible && (
        <div className="mica-scrollbar-track" aria-hidden="true">
          <div
            className="mica-scrollbar-thumb"
            style={{ top: thumb.top, height: thumb.height }}
            onPointerDown={(e) => {
              e.preventDefault();
              e.stopPropagation();
              dragRef.current = {
                startY: e.clientY,
                startScrollTop: stackRef.current?.scrollTop ?? 0
              };
            }}
          />
        </div>
      )}
    </aside>
  );
}

export interface FloatingMicaCardProps {
  title: string;
  statusPill?: ReactNode;
  headerActions?: ReactNode;
  defaultOpen?: boolean;
  open?: boolean;
  onOpenChange?: (next: boolean) => void;
  highlighted?: boolean;
  className?: string;
  children: ReactNode;
}

/**
 * Independently collapsible Fluent Design 2 Acrylic card with native CollapsePresence motion.
 * Clean single-line headers — zero boxed count badges.
 */
export function FloatingMicaCard(props: FloatingMicaCardProps) {
  const {
    title,
    statusPill,
    headerActions,
    defaultOpen = true,
    open: controlledOpen,
    onOpenChange,
    highlighted = false,
    className = ""
  } = props;

  const [uncontrolledOpen, setUncontrolledOpen] = useState(defaultOpen);
  const isOpen = controlledOpen !== undefined ? controlledOpen : uncontrolledOpen;

  const toggle = () => {
    const next = !isOpen;
    if (controlledOpen === undefined) {
      setUncontrolledOpen(next);
    }
    onOpenChange?.(next);
  };

  return (
    <section
      className={`mica-card mica-surface ${highlighted ? "highlighted" : ""} ${className}`.trim()}
    >
      <div
        className={`mica-card-header ${isOpen ? "open" : "closed"}`}
        role="button"
        tabIndex={0}
        aria-expanded={isOpen}
        onClick={toggle}
        onKeyDown={(e) => {
          if (e.key === "Enter" || e.key === " ") {
            e.preventDefault();
            toggle();
          }
        }}
      >
        <span className="mica-card-title-group">
          <span className="mica-card-chevron">
            {isOpen ? <ChevronDown16Regular /> : <ChevronRight16Regular />}
          </span>
          <span className="mica-card-title">{title}</span>
          {statusPill}
        </span>
        {headerActions && (
          <div
            className="mica-card-actions"
            onClick={(e) => e.stopPropagation()}
            onKeyDown={(e) => e.stopPropagation()}
          >
            {headerActions}
          </div>
        )}
      </div>

      <CollapsePresence visible={isOpen} unmountOnExit>
        <div className="mica-card-body">{props.children}</div>
      </CollapsePresence>
    </section>
  );
}
