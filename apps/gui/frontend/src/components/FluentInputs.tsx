import {
  useEffect,
  useRef,
  useState,
  type CSSProperties,
  type FocusEventHandler,
  type KeyboardEventHandler,
  type MouseEventHandler
} from "react";
import { Input } from "@fluentui/react-components";

export interface NumericConstraints {
  min?: number;
  max?: number;
  integer?: boolean;
  positive?: boolean;
}

/**
 * Parse a numeric string returning `fallback` only when empty or non-finite.
 * Preserves valid `0` values (unlike `parseFloat(raw) || fallback`).
 */
export function finiteOr(raw: string, fallback: number): number {
  const n = Number(raw.trim());
  return raw.trim() !== "" && Number.isFinite(n) ? n : fallback;
}

/**
 * Return true iff `raw` is a syntactically complete finite numeric string that
 * should not snap back while the user is still typing (e.g. "", "-", ".", "0.", "1e-").
 */
export function isCompleteNumericString(raw: string): boolean {
  const s = raw.trim();
  if (s === "") return false;
  if (/[eE.+-]$/.test(s)) return false;
  const n = Number(s);
  return Number.isFinite(n);
}

/**
 * Parse a live keystroke without clamping or snapping back.
 * Returns the numeric value only when the draft is complete, valid, and already
 * satisfies all constraints; otherwise returns `null`.
 */
export function parseLiveNumericDraft(
  raw: string,
  constraints: NumericConstraints = {}
): number | null {
  if (!isCompleteNumericString(raw)) return null;
  const n = Number(raw.trim());
  if (!Number.isFinite(n)) return null;
  if (constraints.integer && !Number.isInteger(n)) return null;
  if (constraints.positive && !(n > 0)) return null;
  if (constraints.min !== undefined && n < constraints.min) return null;
  if (constraints.max !== undefined && n > constraints.max) return null;
  return n;
}

/**
 * Finalize a draft string on blur or Enter. Rounds integers, clamps to `[min, max]`,
 * and reverts to `fallback` if empty, non-finite, or violating `positive`.
 */
export function commitNumericDraft(
  raw: string,
  fallback: number,
  constraints: NumericConstraints = {}
): number {
  const s = raw.trim();
  if (s === "") return fallback;
  let n = Number(s);
  if (!Number.isFinite(n)) return fallback;
  if (constraints.integer) n = Math.round(n);
  if (constraints.min !== undefined && n < constraints.min) n = constraints.min;
  if (constraints.max !== undefined && n > constraints.max) n = constraints.max;
  if (constraints.positive && !(n > 0)) return fallback;
  return n;
}

export interface FluentNumberInputProps extends NumericConstraints {
  value: number;
  onChange: (value: number) => void;
  disabled?: boolean;
  readOnly?: boolean;
  ariaLabel?: string;
  placeholder?: string;
  title?: string;
  className?: string;
  style?: CSSProperties;
  format?: (value: number) => string;
  onFocus?: FocusEventHandler<HTMLInputElement>;
  onBlur?: FocusEventHandler<HTMLInputElement>;
  onMouseEnter?: MouseEventHandler<HTMLSpanElement>;
  onMouseLeave?: MouseEventHandler<HTMLSpanElement>;
  onKeyDown?: KeyboardEventHandler<HTMLInputElement>;
}

/**
 * Fluent UI v9 compact numeric input with free decimal / scientific-notation typing.
 * Uses `type="text"` + `inputMode="decimal" | "numeric"` so intermediate drafts like
 * `""`, `"-"`, `"0."`, and `"1e-"` never snap back while editing.
 * Dual-commit: emits live valid in-range values immediately (so clicking Apply without
 * blurring works), and clamps/reverts cleanly on blur or Enter.
 */
export function FluentNumberInput(props: FluentNumberInputProps) {
  const {
    value,
    onChange,
    min,
    max,
    integer,
    positive,
    disabled,
    readOnly,
    ariaLabel,
    placeholder,
    title,
    className = "",
    style,
    format,
    onFocus,
    onBlur,
    onMouseEnter,
    onMouseLeave,
    onKeyDown
  } = props;

  const formatVal = (v: number): string => {
    if (format) return format(v);
    return Number.isFinite(v) ? String(v) : "";
  };

  const [draft, setDraft] = useState<string>(() => formatVal(value));
  const focusedRef = useRef(false);
  const skipBlurCommitRef = useRef(false);
  const inputRef = useRef<HTMLInputElement | null>(null);

  useEffect(() => {
    if (!focusedRef.current) {
      setDraft(formatVal(value));
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [value]);

  const constraints: NumericConstraints = { min, max, integer, positive };

  const finalize = () => {
    const committed = commitNumericDraft(draft, value, constraints);
    if (committed !== value) {
      onChange(committed);
    }
    setDraft(formatVal(committed));
  };

  return (
    <Input
      ref={inputRef}
      size="small"
      appearance="outline"
      type="text"
      inputMode={integer ? "numeric" : "decimal"}
      disabled={disabled}
      readOnly={readOnly}
      aria-label={ariaLabel}
      placeholder={placeholder}
      title={title}
      className={`fluent-compact-input ${className}`.trim()}
      style={{ width: "100%", minWidth: 0, ...style }}
      input={{
        style: { minWidth: 0, fontVariantNumeric: "tabular-nums" }
      }}
      value={draft}
      onMouseEnter={onMouseEnter}
      onMouseLeave={onMouseLeave}
      onFocus={(e) => {
        focusedRef.current = true;
        onFocus?.(e);
      }}
      onChange={(_, data) => {
        const raw = data.value;
        setDraft(raw);
        const live = parseLiveNumericDraft(raw, constraints);
        if (live !== null && live !== value) {
          onChange(live);
        }
      }}
      onBlur={(e) => {
        focusedRef.current = false;
        if (skipBlurCommitRef.current) {
          skipBlurCommitRef.current = false;
        } else {
          finalize();
        }
        onBlur?.(e);
      }}
      onKeyDown={(e) => {
        if (e.key === "Enter") {
          finalize();
          skipBlurCommitRef.current = true;
          inputRef.current?.blur();
        } else if (e.key === "Escape") {
          focusedRef.current = false;
          setDraft(formatVal(value));
          skipBlurCommitRef.current = true;
          inputRef.current?.blur();
        }
        onKeyDown?.(e);
      }}
    />
  );
}

export interface FluentTextInputProps {
  value: string;
  onChange: (value: string) => void;
  type?: "text" | "search";
  disabled?: boolean;
  readOnly?: boolean;
  ariaLabel?: string;
  placeholder?: string;
  title?: string;
  className?: string;
  style?: CSSProperties;
  autoFocus?: boolean;
  onFocus?: FocusEventHandler<HTMLInputElement>;
  onBlur?: FocusEventHandler<HTMLInputElement>;
  onKeyDown?: KeyboardEventHandler<HTMLInputElement>;
}

/**
 * Fluent UI v9 compact text input sized cleanly for narrow Mica inspector cards.
 */
export function FluentTextInput(props: FluentTextInputProps) {
  const {
    value,
    onChange,
    type = "text",
    disabled,
    readOnly,
    ariaLabel,
    placeholder,
    title,
    className = "",
    style,
    autoFocus,
    onFocus,
    onBlur,
    onKeyDown
  } = props;

  return (
    <Input
      size="small"
      appearance="outline"
      type={type}
      disabled={disabled}
      readOnly={readOnly}
      aria-label={ariaLabel}
      placeholder={placeholder}
      title={title}
      autoFocus={autoFocus}
      className={`fluent-compact-input ${className}`.trim()}
      style={{ width: "100%", minWidth: 0, ...style }}
      input={{ style: { minWidth: 0 } }}
      value={value}
      onFocus={onFocus}
      onBlur={onBlur}
      onKeyDown={onKeyDown}
      onChange={(_, data) => onChange(data.value)}
    />
  );
}
