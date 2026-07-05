// Model tiers + tunables in ONE place so the provider/IDs are swappable via env (spec §3).
// VERIFY the exact model IDs and prices at build time — this market moves monthly.

export const MODELS = {
  FLASH_LITE: Deno.env.get("MODEL_FLASH_LITE") ?? "gemini-2.5-flash-lite",
  FLASH: Deno.env.get("MODEL_FLASH") ?? "gemini-2.5-flash",
  PRO: Deno.env.get("MODEL_PRO") ?? "gemini-2.5-pro",
  EMBED: Deno.env.get("MODEL_EMBED") ?? "gemini-embedding-001",
} as const;

export type Tier = "FLASH_LITE" | "FLASH" | "PRO";

export const EMBED_DIM = Number(Deno.env.get("EMBED_DIM") ?? "1536");
export const GEO_RADIUS_M = Number(Deno.env.get("GEO_RADIUS_METERS") ?? "2000");

export const GEMINI_KEY = Deno.env.get("GEMINI_API_KEY")!;
export const PLACES_KEY = Deno.env.get("GOOGLE_PLACES_KEY")!;

// Quality gate thresholds (spec §9c).
export const CONFIDENCE_THRESHOLD = 0.55;

// Hard cap: 2 paid model calls per item, ever (spec §2.5, §9d, §15.3).
export const MAX_PAID_CALLS = 2;
