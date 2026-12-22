import { createPresenceComponent, motionTokens } from "@fluentui/react-components";

/**
 * Fluent Design 2 smooth vertical collapse/expand presence for Mica cards.
 * Uses fill: "none" on enter so expanded cards never lock maxHeight or overflow
 * when child content grows dynamically after initial mount.
 */
export const CollapsePresence = createPresenceComponent(({ element }) => {
  const targetHeight = Math.max(element.scrollHeight || 0, 120);
  return {
    enter: {
      keyframes: [
        { opacity: 0, maxHeight: "0px", overflow: "hidden" },
        { opacity: 1, maxHeight: `${targetHeight}px`, overflow: "hidden" }
      ],
      duration: motionTokens.durationFast,
      easing: motionTokens.curveDecelerateMid,
      fill: "none"
    },
    exit: {
      keyframes: [
        { opacity: 1, maxHeight: `${targetHeight}px`, overflow: "hidden" },
        { opacity: 0, maxHeight: "0px", overflow: "hidden" }
      ],
      duration: motionTokens.durationFaster,
      easing: motionTokens.curveAccelerateMid,
      fill: "forwards"
    }
  };
});

/**
 * Crisp fade + subtle scale entrance/exit for floating popovers and quick-insert palettes.
 */
export const FadeScalePresence = createPresenceComponent({
  enter: {
    keyframes: [
      { opacity: 0, transform: "scale(0.96) translateY(-4px)" },
      { opacity: 1, transform: "scale(1) translateY(0px)" }
    ],
    duration: motionTokens.durationFaster,
    easing: motionTokens.curveDecelerateMax,
    fill: "none"
  },
  exit: {
    keyframes: [
      { opacity: 1, transform: "scale(1) translateY(0px)" },
      { opacity: 0, transform: "scale(0.97) translateY(-2px)" }
    ],
    duration: motionTokens.durationUltraFast,
    easing: motionTokens.curveAccelerateMid,
    fill: "forwards"
  }
});

/**
 * Subtle cross-fade for workbench tab transitions.
 */
export const TabFadePresence = createPresenceComponent({
  enter: {
    keyframes: [
      { opacity: 0, transform: "translateY(2px)" },
      { opacity: 1, transform: "translateY(0px)" }
    ],
    duration: motionTokens.durationFast,
    easing: motionTokens.curveEasyEase,
    fill: "none"
  },
  exit: {
    keyframes: [{ opacity: 1 }, { opacity: 0 }],
    duration: motionTokens.durationUltraFast,
    easing: motionTokens.curveEasyEase,
    fill: "forwards"
  }
});
