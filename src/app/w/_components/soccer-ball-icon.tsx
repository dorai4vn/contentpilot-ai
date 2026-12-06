import type { LucideIcon } from "lucide-react";

/**
 * Association-football (soccer) ball: monochrome outline SVG matching lucide's 24px / 2px-stroke grid.
 * Uses currentColor so it follows the theme accent; decorative by default (aria-hidden), the label lives in text.
 */
export const SoccerBall = (({ size = 24, strokeWidth = 2, className, ...rest }) => (
  <svg xmlns="http://www.w3.org/2000/svg" width={size} height={size} viewBox="0 0 24 24" fill="none" stroke="currentColor"
    strokeWidth={strokeWidth} strokeLinecap="round" strokeLinejoin="round" aria-hidden="true" className={className} {...rest}>
    <circle cx="12" cy="12" r="10" />
    <path d="m12 7.2 4.1 3-1.6 4.8H9.5l-1.6-4.8z" />
    <path d="M12 7.2V2.1M16.1 10.2l4.7-1.5M14.5 15l2.9 4M9.5 15l-2.9 4M7.9 10.2 3.2 8.7" />
  </svg>
)) as LucideIcon;
