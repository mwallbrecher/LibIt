// Instagram content fetcher — TWO TIERS behind one interface (see the plan's IG-fetch note).
//
//   Tier A (cheap, NO login):  caption + hashtags + thumbnail via the public
//     /embed/captioned/ page. Resolves most posts (spec §16.3). Built here.
//
//   Tier B (expensive, on-demand): comments + video frames. These need an authenticated
//     IG session (cookies) + ffmpeg, or a managed provider. STUBBED here — only the router's
//     +signal escalation calls it (spec §9d), which is rare thanks to the cache + cheap path.
//
// Keep all of this server-side (spec §14): no scraper credentials ever touch the client.

export interface TaggedAccount {
  handle: string;
  name?: string | null;
  bio?: string | null;
}

export interface RawPost {
  shortcode: string;
  caption: string | null;
  hashtags: string[];
  locationTag: string | null; // IG sticker/tag — often only city-level
  mediaType: "image" | "video" | "carousel" | null;
  thumbnailUrl: string | null;
  tagged: TaggedAccount[]; // bios of tagged @accounts (client-fetched)
}

export interface ExpensiveSignals {
  pinnedComment: string | null; // the "comment SUNSET for the spot" pattern (§8 row 5)
  frames: string[]; // data: URLs or https URLs of sampled video frames (§8 row 4)
}

export interface IGFetcher {
  /** Tier A — cheap, no login. */
  fetchCheap(shortcode: string): Promise<RawPost>;
  /** Tier B — expensive, on demand only. */
  fetchExpensive(shortcode: string, frameCount: number): Promise<ExpensiveSignals>;
}

// ---------------------------------------------------------------------------
// Tier A: EmbedFetcher — parses instagram.com/p/{code}/embed/captioned/
// ---------------------------------------------------------------------------

const HASHTAG_RE = /#([\p{L}\p{N}_]+)/gu;

export class EmbedFetcher implements IGFetcher {
  async fetchCheap(shortcode: string): Promise<RawPost> {
    // Instagram gutted the /embed/captioned/ HTML (caption now loads client-side via
    // GraphQL). The durable cheap source is the Open Graph meta on the POST page, served
    // richly to the link-preview crawler UA (facebookexternalhit). og:title carries the
    // full caption incl. 📍 venues + hashtags; og:image the thumbnail.
    const url = `https://www.instagram.com/p/${shortcode}/`;
    const res = await fetch(url, {
      headers: {
        "User-Agent": "facebookexternalhit/1.1 (+http://www.facebook.com/externalhit_uatext.php)",
        "Accept-Language": "en,de;q=0.9",
      },
    });
    if (!res.ok) {
      // Don't fail the whole job — return an empty shell; the router can still try vision.
      console.warn(`og fetch ${shortcode} -> ${res.status}`);
      return empty(shortcode);
    }
    const html = await res.text();
    const caption = extractCaption(html);
    return {
      shortcode,
      caption,
      hashtags: caption ? [...caption.matchAll(HASHTAG_RE)].map((m) => m[1]) : [],
      locationTag: null, // not exposed in og meta; Tier-B/location-tag handled on escalation
      mediaType: ogMeta(html, "video") ? "video" : "image",
      thumbnailUrl: ogMeta(html, "image"),
      tagged: [], // datacenter fetch can't get profiles; the client supplies these
    };
  }

  // Tier B — expensive, on demand only (rare, thanks to the cache + cheap path).
  //
  // Comments + video frames need an authenticated IG session (cookies) and ffmpeg, which
  // the Edge runtime can't do (no subprocess). So we DELEGATE to a pluggable provider set
  // via TIER_B_FETCH_URL — your own authed-session container, or a managed scraper. It must
  // return { pinnedComment: string|null, frames: string[] } where frames are base64 JPEGs.
  // If unset, Tier B is a no-op and the router falls back to bestEffort (spec §9d).
  async fetchExpensive(shortcode: string, frameCount: number): Promise<ExpensiveSignals> {
    const url = Deno.env.get("TIER_B_FETCH_URL");
    if (!url) return { pinnedComment: null, frames: [] };
    try {
      const res = await fetch(url, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "Authorization": `Bearer ${Deno.env.get("TIER_B_FETCH_TOKEN") ?? ""}`,
        },
        body: JSON.stringify({ shortcode, frames: frameCount }),
      });
      if (!res.ok) {
        console.warn(`tier-b ${shortcode} -> ${res.status}`);
        return { pinnedComment: null, frames: [] };
      }
      const data = await res.json();
      return {
        pinnedComment: data.pinnedComment ?? null,
        frames: Array.isArray(data.frames) ? data.frames : [],
      };
    } catch (e) {
      console.warn("tier-b fetch failed", shortcode, e);
      return { pinnedComment: null, frames: [] };
    }
  }
}

function empty(shortcode: string): RawPost {
  return {
    shortcode, caption: null, hashtags: [], locationTag: null,
    mediaType: null, thumbnailUrl: null, tagged: [],
  };
}

// --- Open Graph extraction (the post page serves these to crawler UAs). ---

/** Raw og:<prop> content attribute, or null. */
function ogMeta(html: string, prop: string): string | null {
  const m = html.match(new RegExp(`<meta property="og:${prop}" content="([^"]*)"`));
  return m ? m[1] : null;
}

function extractCaption(html: string): string | null {
  // og:title = `<author> on Instagram: "<caption>"`. og:description is a stats-prefixed
  // fallback (`13K likes … - <user> on <date>: "<caption>"`). Match the entity-encoded
  // quotes greedily to the last one, then decode.
  for (const raw of [ogMeta(html, "title"), ogMeta(html, "description")]) {
    if (!raw) continue;
    const m = raw.match(/ on Instagram: ?&quot;([\s\S]*)&quot;/) ??
              raw.match(/: ?&quot;([\s\S]*)&quot;/);
    const text = decodeEntities((m ? m[1] : raw)).trim();
    if (text.length) return text;
  }
  return null;
}

function decodeEntities(s: string): string {
  return s
    .replace(/&amp;/g, "&")
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"')
    .replace(/&#x27;/g, "'")
    .replace(/&#39;/g, "'")
    .replace(/&#(\d+);/g, (_, d) => String.fromCodePoint(Number(d)))
    .replace(/\\u([0-9a-fA-F]{4})/g, (_, h) => String.fromCodePoint(parseInt(h, 16)));
}
