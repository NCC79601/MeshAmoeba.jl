import { Button, Spinner, ToggleButton, Tooltip } from "@fluentui/react-components";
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

const SPEEDS: ReplaySpeed[] = [0.5, 1, 2];

export function ReplayStepperBar(props: ReplayStepperBarProps) {
  const { state } = props;
  if (!state.active) return null;

  const atStart = state.currentStep <= 0;
  const atEnd = state.currentStep >= state.totalSteps;

  return (
    <div className="replay-stepper-bar" role="region" aria-label="Script Replay Controls">
      <Tooltip content="Restart script from step 0" relationship="label">
        <Button
          size="small"
          appearance="subtle"
          icon={<ArrowResetRegular fontSize={16} />}
          disabled={state.busy}
          onClick={props.onRestart}
        />
      </Tooltip>
      <Tooltip content="Step backward (replays cleanly to previous step)" relationship="label">
        <Button
          size="small"
          appearance="subtle"
          icon={<Previous16Regular />}
          disabled={state.busy || atStart}
          onClick={props.onStepBack}
        />
      </Tooltip>
      <Tooltip content={state.playing ? "Pause replay" : "Play replay"} relationship="label">
        <Button
          size="small"
          appearance="primary"
          className="fluent-cta-btn"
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
      </Tooltip>
      <Tooltip content="Execute next step" relationship="label">
        <Button
          size="small"
          appearance="subtle"
          icon={<Next16Regular />}
          disabled={state.busy || atEnd || state.playing}
          onClick={props.onStepForward}
        />
      </Tooltip>

      <div className="replay-stepper-meta">
        <span className="replay-step-counter tabular-num">
          Step {state.currentStep} / {state.totalSteps}
        </span>
        <span className="replay-step-label" title={state.error ?? state.currentLabel}>
          {state.error ? state.error : state.currentLabel}
        </span>
      </div>

      <div className="replay-speed-group">
        {SPEEDS.map((sp) => (
          <ToggleButton
            key={sp}
            size="small"
            appearance="subtle"
            checked={state.speed === sp}
            onClick={() => props.onSpeedChange(sp)}
          >
            {sp}x
          </ToggleButton>
        ))}
      </div>

      <Tooltip content="Exit replay mode" relationship="label">
        <Button
          size="small"
          appearance="subtle"
          icon={<Dismiss16Regular />}
          onClick={props.onExit}
        >
          Exit
        </Button>
      </Tooltip>
    </div>
  );
}
