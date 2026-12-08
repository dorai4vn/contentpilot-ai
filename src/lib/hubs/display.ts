/**
 * Display copy of the legacy Football HUB. Presentation only: the stored name/description are never overwritten.
 * Server/client safe (no "use client", no I/O) so server pages can resolve the label too.
 */
export const FOOTBALL_HUB_TITLE = "Football HUB";
export const FOOTBALL_HUB_DESCRIPTION = "Quản lý và đăng tải tin tức bóng đá.";

/** The existing Football HUB is the non-inert one; every HUB created later (inert) shows its own name. */
export const hubDisplayName = (hub: { name: string; inert: boolean }) => (hub.inert ? hub.name : FOOTBALL_HUB_TITLE);
export const hubDisplayDescription = (hub: { description: string | null; inert: boolean }) => (hub.inert ? hub.description : FOOTBALL_HUB_DESCRIPTION);
