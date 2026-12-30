// @qseries/quikit — Layer 0 Pure Theme Palette & Design Tokens (ZERO @kit.* imports, ZERO $r('app.*')).
// Works identically across ArkUI V1 and V2 business apps without host resource coupling.

export const SETTINGS_CARD_RADIUS: number = 22;
export const SETTINGS_MAX_WIDTH: number = 560;
export const DEFAULT_ACCENT_HEX: string = '#0A84FF';

export interface QThemePalette {
  isDark: boolean;
  accent: string;
  accentForeground: string;
  accentTint: string;
  pageBackground: string;
  cardBackground: string;
  raisedBackground: string;
  textPrimary: string;
  textSecondary: string;
  textMuted: string;
  ruleColor: string;
  chevronColor: string;
  danger: string;
  success: string;
  glassFallback: string;
  glassBorder: string;
  glassInk: string;
  overlayGlassFallback: string;
  overlayGlassBorder: string;
  shadowColor: string;
}

const HEX_6_RE: RegExp = /^[0-9a-fA-F]{6}$/;
const HEX_8_RE: RegExp = /^[0-9a-fA-F]{8}$/;
const HEX_2_RE: RegExp = /^[0-9a-fA-F]{2}$/;

/**
 * Normalizes a hex color string (#RRGGBB or #AARRGGBB) to uppercase with leading '#'.
 */
export function normalizeHexColor(hex: string, fallback: string = DEFAULT_ACCENT_HEX): string {
  const clean = (hex || '').trim().replace(/^#/, '');
  if (HEX_6_RE.test(clean) || HEX_8_RE.test(clean)) {
    return `#${clean.toUpperCase()}`;
  }
  const fbClean = (fallback || '').trim().replace(/^#/, '');
  if (HEX_6_RE.test(fbClean) || HEX_8_RE.test(fbClean)) {
    return `#${fbClean.toUpperCase()}`;
  }
  return DEFAULT_ACCENT_HEX;
}

/**
 * Combines a 6-digit (or trailing 6-digit of 8-digit) accent hex with a 2-digit alpha hex
 * in ArkUI `#AARRGGBB` format (e.g. accentTintHex('#FA2D48', '1A') -> '#1AFA2D48').
 */
export function accentTintHex(hex: string, alphaHex: string = '1A'): string {
  const rawAlpha = (alphaHex || '').trim().replace(/^#/, '');
  const safeAlpha = HEX_2_RE.test(rawAlpha) ? rawAlpha.toUpperCase() : '1A';
  const rawColor = (hex || '').trim().replace(/^#/, '');
  let rgb = '';
  if (HEX_6_RE.test(rawColor)) {
    rgb = rawColor.toUpperCase();
  } else if (HEX_8_RE.test(rawColor)) {
    rgb = rawColor.slice(2).toUpperCase();
  } else {
    rgb = DEFAULT_ACCENT_HEX.slice(1).toUpperCase();
  }
  return `#${safeAlpha}${rgb}`;
}

/**
 * Picks a readable white or near-black foreground hex for a solid accent/button background.
 */
export function contrastingForegroundHex(bgHex: string): string {
  const normalized = normalizeHexColor(bgHex, DEFAULT_ACCENT_HEX);
  const rgb = normalized.length === 9 ? normalized.slice(3) : normalized.slice(1);
  const r = parseInt(rgb.slice(0, 2), 16);
  const g = parseInt(rgb.slice(2, 4), 16);
  const b = parseInt(rgb.slice(4, 6), 16);
  // Relative perceptual brightness (Rec. 601 luma)
  const luma = (0.299 * r + 0.587 * g + 0.114 * b) / 255;
  return luma >= 0.62 ? '#111317' : '#FFFFFF';
}

export function createDefaultLightPalette(accent: string = DEFAULT_ACCENT_HEX): QThemePalette {
  const safeAccent = normalizeHexColor(accent, DEFAULT_ACCENT_HEX);
  return {
    isDark: false,
    accent: safeAccent,
    accentForeground: contrastingForegroundHex(safeAccent),
    accentTint: accentTintHex(safeAccent, '1A'),
    pageBackground: '#F4F5F7',
    cardBackground: '#FFFFFF',
    raisedBackground: '#EBEEF2',
    textPrimary: '#111317',
    textSecondary: '#636B78',
    textMuted: '#8E95A2',
    ruleColor: '#1A000000',
    chevronColor: '#A0A7B4',
    danger: '#DC2626',
    success: '#10B981',
    glassFallback: '#E6F5F7FA',
    glassBorder: '#24000000',
    glassInk: '#111317',
    overlayGlassFallback: '#8014171A',
    overlayGlassBorder: '#2EFFFFFF',
    shadowColor: '#1A000000'
  };
}

export function createDefaultDarkPalette(accent: string = DEFAULT_ACCENT_HEX): QThemePalette {
  const safeAccent = normalizeHexColor(accent, DEFAULT_ACCENT_HEX);
  return {
    isDark: true,
    accent: safeAccent,
    accentForeground: contrastingForegroundHex(safeAccent),
    accentTint: accentTintHex(safeAccent, '26'),
    pageBackground: '#0D0F13',
    cardBackground: '#171A21',
    raisedBackground: '#222630',
    textPrimary: '#F3F5F8',
    textSecondary: '#9AA3B2',
    textMuted: '#6E7787',
    ruleColor: '#24FFFFFF',
    chevronColor: '#667082',
    danger: '#F87171',
    success: '#34D399',
    glassFallback: '#D91C1F26',
    glassBorder: '#2EFFFFFF',
    glassInk: '#F3F5F8',
    overlayGlassFallback: '#8C14171A',
    overlayGlassBorder: '#33FFFFFF',
    shadowColor: '#48000000'
  };
}

export function resolveThemePalette(
  darkMode: boolean,
  accent: string = DEFAULT_ACCENT_HEX
): QThemePalette {
  return darkMode ? createDefaultDarkPalette(accent) : createDefaultLightPalette(accent);
}
