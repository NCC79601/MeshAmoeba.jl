import {
  createDarkTheme,
  createLightTheme,
  type BrandVariants,
  type Theme
} from "@fluentui/react-components";

/**
 * Restrained CAD steel-blue brand ramp for desktop CAE workbench styling.
 * Centered on #1a5fb4 (Light primary) and #4f8df0 (Dark primary).
 */
export const CAD_BRAND: BrandVariants = {
  10: "#050d1a",
  20: "#0b1c36",
  30: "#102a52",
  40: "#15386e",
  50: "#18478a",
  60: "#1a5fb4",
  70: "#246bc2",
  80: "#347ad0",
  90: "#4f8df0",
  100: "#6ca1f4",
  110: "#89b5f7",
  120: "#a6c8fa",
  130: "#c2dbfc",
  140: "#dbeafe",
  150: "#edf4ff",
  160: "#f6f9ff"
};

export const cadLightTheme: Theme = {
  ...createLightTheme(CAD_BRAND),
  colorNeutralBackground1: "#ffffff",
  colorNeutralBackground1Hover: "#f3f5f8",
  colorNeutralBackground1Pressed: "#e6eaf0",
  colorNeutralBackground1Selected: "#edf3fc",
  colorNeutralBackground2: "#f4f5f7",
  colorNeutralBackground2Hover: "#eaedf2",
  colorNeutralBackground2Pressed: "#dfe4ec",
  colorNeutralBackground3: "#eef0f4",
  colorNeutralBackground4: "#e5e8ef",
  colorNeutralBackground5: "#dce1ea",
  colorNeutralBackground6: "#eef1f6",
  colorNeutralForeground1: "#1c2026",
  colorNeutralForeground2: "#4b5563",
  colorNeutralForeground3: "#6b7280",
  colorNeutralForeground4: "#8792a2",
  colorNeutralStroke1: "#cbd2dc",
  colorNeutralStroke2: "#d8dde6",
  colorNeutralStroke3: "#e5e9f0",
  colorNeutralStrokeAccessible: "#647080",
  colorBrandBackground: "#1a5fb4",
  colorBrandBackgroundHover: "#15519c",
  colorBrandBackgroundPressed: "#114382",
  colorBrandBackgroundSelected: "#1a5fb4",
  colorBrandForeground1: "#1a5fb4",
  colorBrandForeground2: "#15519c",
  colorBrandStroke1: "#1a5fb4",
  colorStatusSuccessForeground1: "#107c10",
  colorStatusWarningForeground1: "#b86b00",
  colorStatusDangerForeground1: "#c50f1f",
  fontFamilyBase: '-apple-system, BlinkMacSystemFont, "Segoe UI", Inter, Roboto, sans-serif',
  fontFamilyMonospace: 'ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace',
  fontSizeBase200: "11px",
  fontSizeBase300: "12px",
  fontSizeBase400: "13px",
  lineHeightBase200: "15px",
  lineHeightBase300: "16px",
  lineHeightBase400: "18px",
  borderRadiusSmall: "3px",
  borderRadiusMedium: "4px",
  borderRadiusLarge: "6px"
};

export const cadDarkTheme: Theme = {
  ...createDarkTheme(CAD_BRAND),
  colorNeutralBackground1: "#252930",
  colorNeutralBackground1Hover: "#2d323b",
  colorNeutralBackground1Pressed: "#343a44",
  colorNeutralBackground1Selected: "#26364d",
  colorNeutralBackground2: "#1e2126",
  colorNeutralBackground2Hover: "#282c33",
  colorNeutralBackground2Pressed: "#30353e",
  colorNeutralBackground3: "#1a1d22",
  colorNeutralBackground4: "#16191d",
  colorNeutralBackground5: "#121519",
  colorNeutralBackground6: "#14171c",
  colorNeutralForeground1: "#e6eaf0",
  colorNeutralForeground2: "#b0b8c5",
  colorNeutralForeground3: "#8792a2",
  colorNeutralForeground4: "#667080",
  colorNeutralStroke1: "#454c58",
  colorNeutralStroke2: "#363c46",
  colorNeutralStroke3: "#2d323b",
  colorNeutralStrokeAccessible: "#8b94a4",
  colorBrandBackground: "#3b7de0",
  colorBrandBackgroundHover: "#4f8df0",
  colorBrandBackgroundPressed: "#2e6ac7",
  colorBrandBackgroundSelected: "#3b7de0",
  colorBrandForeground1: "#6ca1f4",
  colorBrandForeground2: "#89b5f7",
  colorBrandStroke1: "#4f8df0",
  colorStatusSuccessForeground1: "#3fb950",
  colorStatusWarningForeground1: "#d29922",
  colorStatusDangerForeground1: "#f85149",
  fontFamilyBase: '-apple-system, BlinkMacSystemFont, "Segoe UI", Inter, Roboto, sans-serif',
  fontFamilyMonospace: 'ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace',
  fontSizeBase200: "11px",
  fontSizeBase300: "12px",
  fontSizeBase400: "13px",
  lineHeightBase200: "15px",
  lineHeightBase300: "16px",
  lineHeightBase400: "18px",
  borderRadiusSmall: "3px",
  borderRadiusMedium: "4px",
  borderRadiusLarge: "6px"
};

export interface RoleVisualMeta {
  code: string;
  label: string;
  color: string;
}

export const PATCH_ROLE_META: Record<string, RoleVisualMeta> = {
  moving: { code: "M", label: "Moving", color: "#1a5fb4" },
  fixed: { code: "F", label: "Fixed", color: "#64748b" },
  free: { code: "FR", label: "Free", color: "#8792a2" },
  periodic: { code: "P", label: "Periodic", color: "#0f766e" },
  symmetry: { code: "S", label: "Symmetry", color: "#b86b00" }
};
