import { useEffect, useState } from "react";
import { Button, Input, Popover, PopoverSurface, PopoverTrigger, Spinner, Tooltip } from "@fluentui/react-components";
import {
  ArrowResetRegular,
  Dismiss16Regular,
  FastForward16Regular,
  Next16Regular,
  Pause16Regular,
  Play16Regular,
  Previous16Regular
} from "@fluentui/react-icons";
import type { ReplaySpeed, ReplayState } from "../journal/journalTypes";

export interface ReplayStepperBarProps {
  state: ReplayState;
  onRestart: () => void;
  onStepBack: () => void;
  onTogglePlay: () => void;
  onStepForward: () => void;
  onJumpToStep?: (step: number) => void;
  onJumpToEnd?: () => void;
  onSpeedChange: (speed: ReplaySpeed) => void;
  onExit: () => void;
}

export function ReplayStepperBar(props: ReplayStepperBarProps) {
  const { state } = props;
  const [popoverOpen, setPopoverOpen] = useState(false);
  const [stepDraft, setStepDraft] = useState(String(state.currentStep));

  useEffect(() => {
    setStepDraft(String(state.currentStep));
  }, [state.currentStep, popoverOpen]);

  if (!state.active) return null;

  const atStart = state.currentStep <= 0;
  const atEnd = state.currentStep >= state.totalSteps;
  const commitJump = (raw: string | number) => {
    const n = typeof raw === "number" ? raw : parseInt(raw, 10);
    if (!Number.isFinite(n)) return;
    const clamped = Math.max(0, Math.min(state.totalSteps, Math.round(n)));
    props.onJumpToStep?.(clamped);
    setPopoverOpen(false);
  };

  return (
    <div
      className="replay-stepper-bar acrylic-popover"
      role="region"
      aria-label="Script Replay Controls"
    >
      <div className="replay-stepper-controls">
        <Tooltip content="Restart from step 0" relationship="label">
          <Button
            size="small"
            appearance="subtle"
            icon={<ArrowResetRegular fontSize={15} />}
            disabled={state.busy}
            onClick={props.onRestart}
            aria-label="Restart"
          />
        </Tooltip>
        <Button
          size="small"
          appearance="secondary"
          className="replay-nav-btn"
          icon={<Previous16Regular />}
          disabled={state.busy || atStart}
          onClick={props.onStepBack}
        >
          Prev
        </Button>
        <Button
          size="small"
          appearance="primary"
          className="fluent-cta-btn replay-play-btn"
          icon={
            state.busy && !state.playing ? (
              <Spinner size="tiny" />
            ) : state.playing ? (
              <Pause16Regular />
            ) : (
              <Play16Regular />
            )
          }
          disabled={atEnd && !state.playing}
          onClick={props.onTogglePlay}
        >
          {state.playing ? "Pause" : "Play"}
        </Button>
        <Button
          size="small"
          appearance="secondary"
          className="replay-nav-btn"
          icon={<Next16Regular />}
          iconPosition="after"
          disabled={state.busy || atEnd || state.playing}
          onClick={props.onStepForward}
        >
          Next
        </Button>
        <Tooltip content="Jump to final step" relationship="label">
          <Button
            size="small"
            appearance="subtle"
            icon={<FastForward16Regular />}
            disabled={state.busy || atEnd}
            onClick={() => props.onJumpToEnd?.()}
            aria-label="Jump to End"
          />
        </Tooltip>
      </div>

      <div className="replay-stepper-meta">
        <Popover
          open={popoverOpen}
          onOpenChange={(_, data) => {
            if (!state.busy) setPopoverOpen(data.open);
          }}
          positioning="above"
        >
          <PopoverTrigger disableButtonEnhancement>
            <button
              type="button"
              className="replay-step-counter tabular-num"
              title="Click to jump to a step"
              disabled={state.busy}
              style={{
                cursor: state.busy ? "default" : "pointer",
                border: "none",
                background: "transparent",
                padding: "2px 6px",
                borderRadius: 4
              }}
            >
              {state.currentStep} / {state.totalSteps}
            </button>
          </PopoverTrigger>
          <PopoverSurface className="acrylic-popover" style={{ width: 240, padding: 10 }}>
            <div style={{ display: "flex", flexDirection: "column", gap: 8 }}>
              <div style={{ fontSize: 12, fontWeight: 600 }}>Jump to step</div>
              <input
                type="range"
                min={0}
                max={state.totalSteps}
                value={Math.max(0, Math.min(state.totalSteps, parseInt(stepDraft, 10) || 0))}
                onChange={(e) => setStepDraft(e.target.value)}
                aria-label="Step slider"
              />
              <div style={{ display: "flex", alignItems: "center", gap: 6 }}>
                <Input
                  size="small"
                  type="number"
                  min={0}
                  max={state.totalSteps}
                  style={{ flex: 1 }}
                  value={stepDraft}
                  onChange={(_, d) => setStepDraft(d.value)}
                  onKeyDown={(e) => {
                    if (e.key === "Enter") commitJump(stepDraft);
                  }}
                />
                <Button
                  size="small"
                  appearance="primary"
                  disabled={state.busy}
                  onClick={() => commitJump(stepDraft)}
                >
                  Go
                </Button>
              </div>
            </div>
          </PopoverSurface>
        </Popover>
        <span
          className={`replay-step-label${state.error ? " error" : ""}`}
          title={state.error ?? state.currentLabel}
        >
          {state.error ? state.error : state.currentLabel || "Ready"}
        </span>
      </div>

      <div className="replay-stepper-right">
        <Tooltip content="Exit replay mode" relationship="label">
          <Button
            size="small"
            appearance="subtle"
            icon={<Dismiss16Regular />}
            onClick={props.onExit}
            aria-label="Exit replay"
          >
            Exit
          </Button>
        </Tooltip>
      </div>
    </div>
  );
}
