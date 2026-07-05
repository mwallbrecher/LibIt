// Signal collection + fusion (spec §8, §2.3).
//
// We gather EVERY available signal, label each by source, and hand the UNION to the model.
// The model reconciles using the precedence rule below — it never chooses a single source
// (that's the §17 anti-pattern). Cheap/structured signals are collected first; expensive
// ones (frames, pinned comment) are pulled only on demand by the router (§9).

import type { RawPost, ExpensiveSignals, TaggedAccount } from "./ig_fetcher.ts";

export interface SignalBundle {
  shortcode: string;
  caption: string | null;
  hashtags: string[];
  locationTag: string | null;
  pinnedComment: string | null;
  tagged: TaggedAccount[]; // bios of tagged @accounts — often hold the venue address
  thumbnailUrl: string | null; // single still — cheapest vision input
  frames: string[]; // image URLs / data URLs / base64 for vision tiers
  mediaType: "image" | "video" | "carousel" | null;
  hasLocationIntent: boolean; // did any signal hint at a place? (gate uses this, §9c)
}

// Conflict precedence given to the model (spec §8): more specific wins.
export const PRECEDENCE_RULE =
  "When signals conflict, prefer the more specific source in this order: " +
  "caption-pin > location-hashtag > location-tag > on-screen overlay > visual guess. " +
  "Reconcile across all signals; do NOT pick a single source and ignore the rest.";

const PLACE_HINT_RE = /📍|\b(?:at|@|location|address|spot|str(?:\.|aße)|ave|street)\b/i;

/** Build the cheap bundle from a Tier-A fetch (no paid calls yet). */
export function collectCheap(raw: RawPost): SignalBundle {
  const hasLocationIntent =
    !!raw.locationTag ||
    raw.hashtags.some(looksLikePlaceHashtag) ||
    (!!raw.caption && PLACE_HINT_RE.test(raw.caption));

  return {
    shortcode: raw.shortcode,
    caption: raw.caption,
    hashtags: raw.hashtags,
    locationTag: raw.locationTag,
    pinnedComment: null,
    tagged: raw.tagged ?? [],
    thumbnailUrl: raw.thumbnailUrl,
    frames: [],
    mediaType: raw.mediaType,
    hasLocationIntent: hasLocationIntent || (raw.tagged ?? []).some((t) => !!t.bio),
  };
}

/** Does the cheap text contain an explicit place pin (📍 / address / venue)? (§9a) */
export function hasExplicitPlace(b: SignalBundle): boolean {
  if (b.caption && PLACE_HINT_RE.test(b.caption)) return true;
  return b.hashtags.some(looksLikePlaceHashtag);
}

/** Is there no usable text anywhere → info must be purely visual? (§9a) */
export function hasNoText(b: SignalBundle): boolean {
  return !b.caption?.trim() && b.hashtags.length === 0 && !b.locationTag;
}

/** Merge expensive signals in (escalation +signal axis, §9d). */
export function addExpensive(bundle: SignalBundle, extra: ExpensiveSignals): SignalBundle {
  return {
    ...bundle,
    pinnedComment: extra.pinnedComment ?? bundle.pinnedComment,
    frames: extra.frames.length ? extra.frames : bundle.frames,
    hasLocationIntent: bundle.hasLocationIntent || !!extra.pinnedComment,
  };
}

/** Render the fused text context handed to the model (all sources, clearly labelled). */
export function renderContext(b: SignalBundle): string {
  const parts: string[] = [];
  if (b.caption) parts.push(`CAPTION:\n${b.caption}`);
  if (b.hashtags.length) parts.push(`HASHTAGS: ${b.hashtags.map((h) => "#" + h).join(" ")}`);
  if (b.locationTag) parts.push(`LOCATION_TAG (IG sticker, may be coarse): ${b.locationTag}`);
  if (b.pinnedComment) parts.push(`PINNED_CREATOR_COMMENT:\n${b.pinnedComment}`);
  const bios = (b.tagged ?? []).filter((t) => t.bio)
    .map((t) => `@${t.handle}${t.name ? ` (${t.name})` : ""}: ${t.bio}`);
  if (bios.length) {
    parts.push(
      "TAGGED_ACCOUNTS (bios of @-tagged venues — frequently contain the exact address/location):\n" +
        bios.join("\n"),
    );
  }
  return parts.join("\n\n") || "(no text signals available)";
}

// CamelCase place-y hashtags like #HuntersPointSouthPark name a place directly (§8 row 2).
function looksLikePlaceHashtag(tag: string): boolean {
  return /^[A-Z]/.test(tag) && /[a-z][A-Z]/.test(tag) && tag.length > 8;
}
