import { describe, expect, it } from "vitest";
import {
  commitNumericDraft,
  isCompleteNumericString,
  parseLiveNumericDraft
} from "../components/FluentInputs";

describe("FluentNumberInput helpers", () => {
  it("treats empty and partial numeric drafts as incomplete", () => {
    for (const draft of ["", " ", "-", "+", ".", "-.", "0.", "1e", "1E", "1e-", "1e+"]) {
      expect(isCompleteNumericString(draft)).toBe(false);
      expect(parseLiveNumericDraft(draft)).toBeNull();
    }
  });

  it("commits complete finite decimals and scientific notation live when in range", () => {
    expect(parseLiveNumericDraft("0.25")).toBe(0.25);
    expect(parseLiveNumericDraft("-3.5")).toBe(-3.5);
    expect(parseLiveNumericDraft("1e-8", { positive: true })).toBe(1e-8);
    expect(parseLiveNumericDraft("0.5", { min: 0, max: 1 })).toBe(0.5);
  });

  it("does not clamp mid-keystroke when outside bounds", () => {
    expect(parseLiveNumericDraft("1", { min: 10, max: 100 })).toBeNull();
    expect(parseLiveNumericDraft("200", { min: 10, max: 100 })).toBeNull();
    expect(commitNumericDraft("1", 25, { min: 10, max: 100 })).toBe(10);
    expect(commitNumericDraft("200", 25, { min: 10, max: 100 })).toBe(100);
  });

  it("reverts empty, invalid, or non-positive drafts on blur", () => {
    expect(commitNumericDraft("", 0.35)).toBe(0.35);
    expect(commitNumericDraft("1e-", 1e-6, { positive: true })).toBe(1e-6);
    expect(commitNumericDraft("abc", 42)).toBe(42);
    expect(commitNumericDraft("0", 1e-5, { positive: true })).toBe(1e-5);
    expect(commitNumericDraft("-2", 0.5, { positive: true })).toBe(0.5);
  });

  it("enforces integer constraint on live check and rounds on commit", () => {
    expect(parseLiveNumericDraft("3.5", { integer: true, min: 1 })).toBeNull();
    expect(parseLiveNumericDraft("16", { integer: true, min: 1 })).toBe(16);
    expect(commitNumericDraft("3.7", 1, { integer: true, min: 1 })).toBe(4);
    expect(commitNumericDraft("0", 1, { integer: true, min: 1 })).toBe(1);
  });
});
