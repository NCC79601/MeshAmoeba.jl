import { Button, Spinner, Tooltip } from "@fluentui/react-components";
import {
  ArrowResetRegular,
  Dismiss16Regular,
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
  onSpeedChange: (speed: ReplaySpeed) => void;
  onExit: () => void;
}

export function ReplayStepperBar(props: ReplayStepperBarProps) {
  const { state } = props;
  if (!state.active) return null;

  const atStart = state.currentStep <= 0;
  const atEnd = state.currentStep >= state.totalSteps;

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
      </div>

      <div className="replay-stepper-meta">
        <span className="replay-step-counter tabular-num">
          {state.currentStep} / {state.totalSteps}
        </span>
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
