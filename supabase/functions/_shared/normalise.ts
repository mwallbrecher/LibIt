// URL → shortcode normalisation — the global cache key (spec §6).
//
//   instagram.com/reel/ABC123/?igsh=xyz  →  ABC123
//   instagram.com/p/ABC123/              →  ABC123
//
// Validate BEFORE doing any work (spec §14): reject anything that isn't a real IG
// post/reel/tv URL. We deliberately do NOT geocode, parse, or call any model here.

// IG shortcodes are base64url-ish: letters, digits, - and _.
const SHORTCODE_RE = /^[A-Za-z0-9_-]+$/;
const PATH_RE = /^\/(?:reel|reels|p|tv)\/([A-Za-z0-9_-]+)\/?$/;

export class InvalidInstagramUrl extends Error {
  constructor(url: string) {
    super(`Not a valid Instagram post/reel URL: ${url}`);
    this.name = "InvalidInstagramUrl";
  }
}

/** Returns the canonical shortcode, or throws InvalidInstagramUrl. */
export function normalise(rawUrl: string): string {
  let u: URL;
  try {
    u = new URL(rawUrl.trim());
  } catch {
    throw new InvalidInstagramUrl(rawUrl);
  }

  // host must be instagram.com (any subdomain like www. or m.)
  const host = u.hostname.toLowerCase().replace(/^www\./, "");
  if (host !== "instagram.com" && !host.endsWith(".instagram.com")) {
    throw new InvalidInstagramUrl(rawUrl);
  }

  // Query params (igsh, utm_*, hl, …) are noise — the path is all we need.
  const match = u.pathname.match(PATH_RE);
  if (!match) throw new InvalidInstagramUrl(rawUrl);

  const code = match[1];
  if (!SHORTCODE_RE.test(code)) throw new InvalidInstagramUrl(rawUrl);
  return code;
}

/** Non-throwing variant for boolean validation. */
export function tryNormalise(rawUrl: string): string | null {
  try {
    return normalise(rawUrl);
  } catch {
    return null;
  }
}

/** Canonical source URL we persist (stable, param-free). */
export function canonicalUrl(shortcode: string): string {
  return `https://www.instagram.com/p/${shortcode}/`;
}
